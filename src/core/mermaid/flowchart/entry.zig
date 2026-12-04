const std = @import("std");
const prim = @import("prim");
const select = @import("select.zig");
const raster = @import("raster.zig");
const sketch = @import("sketch.zig");
const paint = @import("paint.zig");
const BundlePermits = @import("base/ledger.zig").BundlePermits;

pub const parse = @import("parse.zig").parse;

pub const sem_graph = @import("sem_graph.zig");
pub const labelBreaks = @import("parse/scanner.zig").breaks;

pub const NodeId = sem_graph.NodeId;
pub const EdgeId = sem_graph.EdgeId;
pub const ClusterId = sem_graph.ClusterId;

pub const layoutFlowchart = @import("layout.zig").layout;
pub const validateSketch = @import("layout/validate.zig").validate;

pub const RenderResult = struct {
    output: []const u8,
    /// Colour ranges over `output`, allocated with the caller's allocator like it.
    runs: []const prim.ColourRun = &.{},
    width: u32,
    height: u32,
    is_fallback: bool,
    fallback_reason: ?[]const u8 = null,
    /// The drawing is wider than the budget and cut at it; the render logs this.
    clipped: bool = false,
};

pub const RenderOptions = struct {
    max_width: u32 = 120,
    subgraph_edges: prim.SubgraphEdges = .bridge,
};

pub fn render(allocator: std.mem.Allocator, source: []const u8, options: RenderOptions) !RenderResult {
    return renderFlowchart(allocator, source, options);
}

pub fn renderFlowchart(allocator: std.mem.Allocator, source: []const u8, options: RenderOptions) !RenderResult {
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();

    const graph = parse(arena.allocator(), source) catch |err| {
        std.log.warn("mermaid parse failed: {s}", .{@errorName(err)});
        return fallback(source, "v2 pipeline error: parse");
    };
    if (graph.skipped_lines > 0) {
        std.log.warn("mermaid parse: skipped {d} unparseable non-edge line(s); rendering the rest", .{graph.skipped_lines});
    }

    var result = try renderGraph(allocator, graph, options);
    if (result.is_fallback) result.output = source;
    return result;
}

fn axisName(d: sem_graph.Direction) []const u8 {
    return if (d == .TD) "TB" else @tagName(d);
}

fn turnedAxis(declared: sem_graph.Direction, drawn: sem_graph.Direction) bool {
    return (declared == .LR or declared == .RL) != (drawn == .LR or drawn == .RL);
}

pub fn renderGraph(allocator: std.mem.Allocator, graph: sem_graph.SemGraph, options: RenderOptions) !RenderResult {
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const aa = arena.allocator();

    const branch_result = select.resolvePermits(aa, graph) catch |err| {
        std.log.warn("mermaid branch plan failed: {s}", .{@errorName(err)});
        return fallback("", "v2 pipeline error: branch plan");
    };
    const bundle_permits = branch_result.plan;

    const chosen = chooseFor(aa, graph, &bundle_permits, options) catch |err| {
        std.log.warn("mermaid/entry: ladder failed: {s}", .{@errorName(err)});
        return fallback("", "v2 ladder error");
    };
    const sketch_val = chosen.cand.sketch;
    const raster_report = chosen.report;

    var warnings: std.Io.Writer.Allocating = .init(aa);
    writeOmissions(&warnings.writer, graph, sketch_val, raster_report.label_plan) catch {};
    if (graph.degradation.omit_cluster_boundaries and graph.clusters.len != 0 and sketch_val.clusters.len == 0)
        warnings.writer.print("mermaid: no frame is drawn: a relation would cross a frame in ink that does not read back\n", .{}) catch {};
    if (graph.degradation.walk == .in_order and turnedAxis(graph.direction, sketch_val.direction))
        warnings.writer.print("mermaid: direction {s} is drawn as {s}: the declared direction does not draw cleanly at this width\n", .{ axisName(graph.direction), axisName(sketch_val.direction) }) catch {};
    var lines = std.mem.tokenizeScalar(u8, warnings.written(), '\n');
    while (lines.next()) |line| std.log.warn("{s}", .{line});

    const budget = sketch_val.budget.max_width;
    const true_width = raster_report.lattice.width;
    const painted = paint.paintColoured(allocator, raster_report.lattice, budget) catch |err| {
        std.log.warn("mermaid paint failed: {s}", .{@errorName(err)});
        return fallback("", "v2 paint error");
    };

    const clipped = true_width > budget;
    if (clipped) std.log.warn("mermaid: diagram clipped: true width {d} > budget {d}", .{ true_width, budget });

    return .{
        .output = painted.text,
        .runs = painted.runs,
        .width = @min(true_width, budget),
        .height = raster_report.lattice.height,
        .is_fallback = false,
        .fallback_reason = null,
        .clipped = clipped,
    };
}

fn chooseFor(aa: std.mem.Allocator, graph: sem_graph.SemGraph, bundle_permits: *const BundlePermits, options: RenderOptions) !select.Chosen {
    if (graph.degradation.unshare_strays) return (try select.settle(aa, graph, options.max_width, options.subgraph_edges)).chosen;
    return select.choose(aa, graph, bundle_permits, options.max_width, options.subgraph_edges);
}

pub fn writeOmissions(w: *std.Io.Writer, graph: sem_graph.SemGraph, s: sketch.Sketch, plan: raster.LabelPlan) std.Io.Writer.Error!void {
    for (s.edges) |e| if (!e.routed()) {
        const ends = declaredEnds(graph, e.origin);
        try w.print("mermaid: edge {d} ({s} -> {s}) could not be routed without illegal ink and is not drawn\n", .{ e.origin, ends[0], ends[1] });
    };
    for (plan.edges) |el| {
        const o = el.omitted orelse continue;
        if (o == .unrouted_host) continue;
        const why = omissionWhy(o);
        const ends = declaredEnds(graph, el.origin);
        const text = if (graph.edgeById(el.origin)) |d| d.label orelse "" else "";
        try w.print("mermaid: label \"{s}\" on edge {d} ({s} -> {s}) {s} and is not drawn\n", .{ text, el.origin, ends[0], ends[1], why });
    }
    for (plan.ends) |ep| {
        const el = graph.end_labels[ep.origin][ep.end].?;
        const ends = declaredEnds(graph, ep.origin);
        if (ep.omitted) |o|
            try w.print("mermaid: end label \"{s}\" at {s} on edge {d} ({s} -> {s}) {s} and is not drawn\n", .{ el.text, nodeRawId(graph, el.node), ep.origin, ends[0], ends[1], omissionWhy(o) });
        if (ep.defect) |d|
            try w.print("mermaid: defect: end label \"{s}\" at {s} on edge {d} ({s} -> {s}) is drawn in a slot that fails its check: {s}\n", .{ el.text, nodeRawId(graph, el.node), ep.origin, ends[0], ends[1], defectWhy(d) });
        if (ep.clipped and ep.defect != .clipped)
            try w.print("mermaid: defect: end label \"{s}\" at {s} on edge {d} ({s} -> {s}) is drawn in a slot that fails its check: {s}\n", .{ el.text, nodeRawId(graph, el.node), ep.origin, ends[0], ends[1], defectWhy(.clipped) });
    }
}

fn defectWhy(d: raster.EndDefect) []const u8 {
    return switch (d) {
        .off_run => "its end run does not begin there",
        .far_half => "it stands past the half of the edge nearer its end",
        .crowded => "another edge touches it",
        .own_ink => "its own edge touches it past its end run",
        .taken => "its cells hold other ink",
        .beside_label => "another label touches it",
        .clipped => "it runs past the width and is cut",
        .unfaithful => "it reads at another end or stands by another box",
        .off_box => "it covers more than its box's outline",
        .unlawful => "layout found no lawful place for it",
    };
}

fn omissionWhy(o: raster.LabelOmission) []const u8 {
    return switch (o) {
        .unrouted_host => "has no drawn edge",
        .no_room => "has no room",
        .no_faithful_place => "has no faithful place",
    };
}

fn declaredEnds(graph: sem_graph.SemGraph, origin: EdgeId) [2][]const u8 {
    const d = graph.edgeById(origin) orelse return .{ "?", "?" };
    return .{ nodeRawId(graph, d.from), nodeRawId(graph, d.to) };
}

fn nodeRawId(graph: sem_graph.SemGraph, id: sem_graph.NodeId) []const u8 {
    for (graph.nodes) |n| if (n.id == id) return n.raw_id;
    return "?";
}

fn fallback(source: []const u8, reason: []const u8) RenderResult {
    return .{
        .output = source,
        .width = 0,
        .height = 0,
        .is_fallback = true,
        .fallback_reason = reason,
    };
}

test {
    _ = @import("layout/sugiyama.zig");
    _ = @import("layout/crossing.zig");
    _ = @import("layout/validate.zig");
    _ = @import("layout/mirror.zig");
    _ = @import("layout.zig");
    _ = @import("raster.zig");
    _ = @import("paint.zig");
    _ = @import("budget.zig");
    _ = @import("score.zig");
    _ = @import("select.zig");
    _ = @import("motif.zig");
    _ = @import("recurse.zig");
    _ = @import("cluster/split.zig");
    _ = @import("cluster/split_test.zig");
    _ = @import("cluster/stitch_test.zig");
    _ = @import("cluster/bridges.zig");
    _ = @import("cluster/bridge_plan_test.zig");
    _ = @import("cluster/bridge_rails_test.zig");
    _ = @import("cluster/entry_inset_test.zig");
    _ = @import("cluster/bridge_bundle_sets.zig");
    _ = @import("base/ledger.zig");
    _ = @import("base/ledger_test.zig");
    _ = @import("base/bundle.zig");
    _ = @import("base/sharing_test.zig");
    _ = @import("base/rail_closure.zig");
    _ = @import("base/rail_closure_test.zig");
    _ = @import("layout/fan_rail_licence.zig");
    _ = @import("ledger/permits.zig");
    _ = @import("ledger/permits_test.zig");
    _ = @import("realized_production_test.zig");
    _ = @import("render_evidence_test.zig");
    _ = @import("layout/ports.zig");
    _ = @import("layout/ports_test.zig");
    _ = @import("layout/port_plan_test.zig");
    _ = @import("layout/bundle_commit_test.zig");
    _ = @import("layout/route_clearance_test.zig");
    _ = @import("select_test.zig");
    _ = @import("sketch_ports_test.zig");
    _ = @import("sketch_clearance_test.zig");
    _ = @import("junction_licence_test.zig");
    _ = @import("grapheme_width_test.zig");
    _ = @import("candidates.zig");
    _ = @import("candidates_test.zig");
    _ = @import("unshared_test.zig");
    _ = @import("graph_facts_test.zig");
    _ = @import("entry_test.zig");
    _ = @import("layout/sketch_props_test.zig");
}
