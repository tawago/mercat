const std = @import("std");
const bundle_plan = @import("base/bundle_plan.zig");
const sg = @import("sem_graph.zig");
const sketch = @import("sketch.zig");
const sketch_ports = @import("sketch_ports.zig");
const sugiyama = @import("layout/sugiyama.zig");
const crossing = @import("layout/crossing.zig");
const back_edges = @import("layout/back_edges.zig");
const routing = @import("layout/routing.zig");
const node_geom = @import("layout/node_geom.zig");
const bounds = @import("layout/bbox.zig");
const fan_mod = @import("layout/fan.zig");
const fan_lanes = @import("layout/fan_lanes.zig");
const gap_rows = @import("layout/gap_rows.zig");
const mirror = @import("layout/mirror.zig");
const x_assign = @import("layout/x_assign.zig");
const sizing = @import("layout/sizing.zig");
const pressure = @import("layout/pressure.zig");
const bundle_decision = @import("layout/bundle_decision.zig");
const port_plan = @import("layout/port_plan.zig");
const options = @import("layout/options.zig");
const slots_mod = @import("layout/slots.zig");
const slots_settle = @import("layout/slots_settle.zig");
const self_loops = @import("layout/routing_self_loops.zig");

pub const FixedSize = options.FixedSize;
pub const LayoutOptions = options.LayoutOptions;
pub const CrossingEnd = options.CrossingEnd;
pub const Justify = options.Justify;
pub const standingSlots = slots_settle.standing;

pub const CoordsError = error{
    OutOfMemory,
    EmptyGraph,
};

const NodeGeom = node_geom.NodeGeom;

pub fn layout(
    allocator: std.mem.Allocator,
    graph: sg.SemGraph,
    opts: LayoutOptions,
) CoordsError!sketch.Sketch {
    if (graph.nodes.len == 0) return error.EmptyGraph;

    const source_direction = graph.direction;
    var layout_graph = graph;
    const use_bt_mirror = source_direction == .BT;
    if (use_bt_mirror) layout_graph.direction = .TD;

    var lg = sugiyama.assignLayers(allocator, layout_graph) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.EmptyGraph => return error.EmptyGraph,
        error.InconsistentEdge => return error.EmptyGraph,
    };
    defer lg.deinit(allocator);

    if (opts.back_edge_tracks != .lower) lg.upper_back_edges = try back_edges.splitTracks(lg.arena.?.allocator(), layout_graph, lg, opts.back_edge_tracks == .zigzag);
    try crossing.reduceCrossings(allocator, &lg);

    const arena = try allocator.create(std.heap.ArenaAllocator);
    arena.* = std.heap.ArenaAllocator.init(allocator);
    errdefer {
        arena.deinit();
        allocator.destroy(arena);
    }
    const a = arena.allocator();

    var result = try buildSketch(a, layout_graph, lg, opts, use_bt_mirror);
    if (layout_graph.degradation.unshare_strays and layout_graph.direction == .TD) {
        var keyed = layout_graph;
        for (0..4) |_| {
            const stray = try railless(a, keyed, result);
            if (stray.len == 0) break;
            const edges = try a.dupe(sg.Edge, keyed.edges);
            for (edges) |*e| if (std.mem.indexOfScalar(sg.EdgeId, stray, e.id) != null) {
                e.share_key = null;
            };
            keyed.edges = edges;
            result = try buildSketch(a, keyed, lg, opts, use_bt_mirror);
        }
    }
    if (use_bt_mirror) result = try mirror.vertical(a, result, .BT);
    return result;
}

/// Each node's layer, by the node's place in `graph.nodes`.
pub fn flowRanks(allocator: std.mem.Allocator, graph: sg.SemGraph) CoordsError![]u32 {
    var flow = graph;
    flow.direction = .TD;
    var lg = sugiyama.assignLayers(allocator, flow) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.EmptyGraph, error.InconsistentEdge => return error.EmptyGraph,
    };
    defer lg.deinit(allocator);
    const ranks = try allocator.alloc(u32, graph.nodes.len);
    @memset(ranks, 0);
    for (lg.layers, 0..) |layer, li| for (layer) |v| switch (lg.nodes[v]) {
        .real => |id| for (graph.nodes, ranks) |n, *r| if (n.id == id) {
            r.* = @intCast(li);
        },
        .virtual => {},
    };
    return ranks;
}

fn buildSketch(
    a: std.mem.Allocator,
    graph: sg.SemGraph,
    lg: sugiyama.LayeredGraph,
    opts: LayoutOptions,
    flip_rules: bool,
) error{OutOfMemory}!sketch.Sketch {
    const total = lg.nodes.len;
    const geom = try a.alloc(NodeGeom, total);
    const node_lines = try a.alloc([]const []const u8, total);

    const decision = try bundle_decision.decide(a, graph, lg, opts.bundle_permits, opts.part_of_flat_plan);
    const fans = try ownFans(a, decision.fans);
    try sizing.sizeNodes(a, graph, lg, geom, opts.node_padding, opts.fixed_sizes, opts.max_label_width, node_lines);
    sizing.applyPortDemand(graph, lg, geom, decision.attachments, opts.crossing_ends);
    try back_edges.applyEndDemand(a, graph, lg, geom);
    port_plan.applyEndLabelDemand(graph, lg, geom, decision.attachments);
    const layer_h = try heights(a, lg, geom);
    const v_sp_per_gap = try gaps(a, graph.direction, lg, opts.v_spacing);

    const compact_x = (graph.direction == .TD) and !opts.is_direction_rotated;

    const column_gap = if (graph.direction == .LR or graph.direction == .RL) opts.column_gap orelse opts.h_spacing else opts.h_spacing;
    try x_assign.spread(a, graph, geom, lg, column_gap, compact_x);

    if (fans.len > 0) fan_mod.gateFanInSharedLabels(NodeGeom, fans, geom);
    if (fans.len > 0) try fan_lanes.assignLanes(NodeGeom, a, graph, lg, geom, fans, decision.bundles);

    if (fans.len > 0) fan_mod.refreshLabelWidths(graph, fans);

    assignY(geom, lg.layers, layer_h, v_sp_per_gap);

    try pressure.run(a, graph, lg, geom, fans, v_sp_per_gap, opts, compact_x);

    if (fans.len > 0) fan_mod.assignRoles(fans, try x_assign.centersX(a, geom));
    foldLayerOffsets(lg, geom, layer_h);

    const predicted_ports = try port_plan.predict(a, graph, lg, geom, decision.attachments, decision.bundles, decision.port_active, node_lines, flip_rules);
    const supers = try a.alloc(gap_rows.Super, opts.fixed_sizes.len);
    for (opts.fixed_sizes, supers) |fixed, *sup| sup.* = .{ .node = fixed.node, .drawn = !fixed.synthetic };
    const rows = try gap_rows.buildPiece(a, graph, lg, geom, fans, decision.bundles, predicted_ports, v_sp_per_gap, supers, opts.departures, opts.label_room, opts.room_denied);
    restack(lg, geom, layer_h, v_sp_per_gap, rows);

    mirror.applyDirection(geom, graph.direction);

    const placements = try sizing.buildPlacements(a, graph, lg, geom, node_lines, flip_rules);
    const allocated_ports = try port_plan.allocate(a, graph, placements, decision.attachments, decision.bundles);
    const route_ports = if (decision.port_active) allocated_ports else try port_plan.midpoint(a, graph, placements);
    const claimed = try a.dupe(sketch.Slot, try slots_mod.claim(a, graph, placements, route_ports, flip_rules));
    const cut_width: ?u32 = if (graph.degradation.omit_cut_loops) opts.max_width else null;
    const edges_result = if (decision.port_active)
        try routing.buildEdgesWithPlan(a, graph, lg, geom, placements, fans, decision.bundles, allocated_ports, rows, claimed, cut_width)
    else
        try routing.buildEdges(a, graph, lg, geom, placements, fans, rows, route_ports, claimed, cut_width);
    const edges_out = edges_result.edges;

    const rails_drawn = try a.alloc(sketch.Rail, edges_result.rails.len);
    for (edges_result.rails, rails_drawn) |b, *out| out.* = b.rail;
    var slots = if (claimed.len == 0) claimed else try slots_settle.settle(a, claimed, edges_out, rails_drawn, placements, flip_rules);

    const rail_lever = (opts.spacing_scale > 0) and
        (graph.direction == .TD) and !opts.is_direction_rotated;
    var bbox = bounds.computeBbox(placements, edges_out, graph.end_labels, edges_result.polylines, edges_result.rails, slots, rail_lever, opts.max_width);
    if (graph.degradation.omit_cut_loops and dropCutLoops(edges_out, placements, bbox, opts.max_width)) {
        slots = slots_settle.drawnOnly(slots, edges_out);
        bbox = bounds.computeBbox(placements, edges_out, graph.end_labels, edges_result.polylines, edges_result.rails, slots, rail_lever, opts.max_width);
    }
    var diagnostics: std.ArrayListUnmanaged(sketch.Diagnostic) = .empty;
    if (bbox.w > opts.max_width) {
        try diagnostics.append(a, .width_overflow);
    }
    if (opts.max_label_width != null) {
        try diagnostics.appendSlice(a, try sizing.forcedWraps(a, graph, lg, node_lines));
    }

    const rails_out = try a.alloc(sketch.Rail, edges_result.rails.len);
    for (edges_result.rails, rails_out) |b, *out| out.* = b.rail;

    const base_sets = if (decision.plan_realized)
        bundle_plan.bundlesFromPlan(a, decision.bundles) catch edges_result.bundles
    else
        edges_result.bundles;
    return .{
        .bbox = bbox,
        .direction = graph.direction,
        .nodes = placements,
        .clusters = &.{},
        .edges = edges_out,
        .rails = rails_out,
        .sharing = .{
            .realized = decision.bundles,
            .bundles = sketch_ports.appendPortShares(a, base_sets, edges_out) catch base_sets,
            .claims = edges_result.claims,
        },
        .edge_colours = graph.edge_colours,
        .end_labels = graph.end_labels,
        .slots = slots,
        .diagnostics = try diagnostics.toOwnedSlice(a),
        .budget = .{ .max_width = opts.max_width, .rung = opts.rung },
    };
}

/// For each selected bundle that no drawn rail carries, the keyed edges of its key at its pivot
/// that it leaves out, so the rest may form the rail; when it leaves none out, its members, which
/// are drawn again as strokes of their own.
fn railless(a: std.mem.Allocator, graph: sg.SemGraph, s: sketch.Sketch) error{OutOfMemory}![]const sg.EdgeId {
    var out: std.ArrayListUnmanaged(sg.EdgeId) = .empty;
    for (s.sharing.realized.selected_bundles) |sel| {
        var carried = true;
        for (sel.members) |m| {
            if (std.mem.indexOfScalar(sg.EdgeId, s.sharing.realized.discharged, m) != null) continue;
            var on_rail = false;
            for (s.rails) |rail| for (rail.taps) |t| {
                on_rail = on_rail or t.edge == m;
            };
            carried = carried and on_rail;
        }
        if (carried) continue;
        const left_out = try outsiders(a, graph, sel.members, s.sharing.realized.discharged);
        try out.appendSlice(a, if (left_out.len != 0) left_out else sel.members);
    }
    return out.toOwnedSlice(a);
}

fn outsiders(a: std.mem.Allocator, graph: sg.SemGraph, members: []const sg.EdgeId, discharged: []const sg.EdgeId) error{OutOfMemory}![]const sg.EdgeId {
    if (members.len < 2) return &.{};
    const first = graph.edgeById(members[0]) orelse return &.{};
    const second = graph.edgeById(members[1]) orelse return &.{};
    const out_pivot = first.from == second.from;
    const pivot = if (out_pivot) first.from else first.to;
    var out: std.ArrayListUnmanaged(sg.EdgeId) = .empty;
    for (graph.edges) |e| {
        if (e.share_key == null or e.share_key != first.share_key or (if (out_pivot) e.from else e.to) != pivot) continue;
        if (std.mem.indexOfScalar(sg.EdgeId, members, e.id) != null or std.mem.indexOfScalar(sg.EdgeId, discharged, e.id) != null) continue;
        try out.append(a, e.id);
    }
    return out.items;
}

/// Leaves undrawn every self loop that rises above the top row where the width would cut it; true when one was.
pub fn dropCutLoops(edges: []sketch.EdgePath, placements: []const sketch.NodePlacement, bbox: sketch.Rect, max_width: u32) bool {
    if (bbox.w <= max_width or placements.len == 0) return false;
    const top = self_loops.topRow(placements);
    var dropped = false;
    for (edges) |*e| {
        if (e.role != .self_loop) continue;
        if (!self_loops.cutByWidth(e.polyline, top, max_width)) continue;
        e.polyline = &.{};
        dropped = true;
    }
    return dropped;
}

fn ownFans(a: std.mem.Allocator, fans: []const fan_mod.Fan) error{OutOfMemory}![]fan_mod.Fan {
    const out = try a.dupe(fan_mod.Fan, fans);
    for (out) |*f| f.peers = try a.dupe(fan_mod.FanEdge, f.peers);
    return out;
}

pub fn heights(a: std.mem.Allocator, lg: sugiyama.LayeredGraph, geom: []const NodeGeom) error{OutOfMemory}![]u32 {
    const layer_h = try a.alloc(u32, lg.layers.len);
    @memset(layer_h, 0);
    for (lg.layers, layer_h) |row, *tallest| {
        for (row) |idx| tallest.* = @max(tallest.*, geom[idx].h);
    }
    return layer_h;
}

pub fn gaps(a: std.mem.Allocator, direction: sg.Direction, lg: sugiyama.LayeredGraph, v_spacing: u32) error{OutOfMemory}![]u32 {
    const base: u32 = switch (direction) {
        .TD => v_spacing,
        .BT => unreachable,
        .LR, .RL => 4,
    };
    if (lg.layers.len == 0) return try a.alloc(u32, 0);
    const out = try a.alloc(u32, lg.layers.len - 1);
    @memset(out, base);
    return out;
}

pub fn assignY(geom: []NodeGeom, layers: [][]u32, layer_h: []const u32, v_sp_per_gap: []const u32) void {
    var cursor: i32 = 0;
    for (layers, 0..) |row, li| {
        for (row) |idx| geom[idx].y += cursor;
        const gap: u32 = if (li < v_sp_per_gap.len) v_sp_per_gap[li] else 0;
        cursor += @as(i32, @intCast(layer_h[li])) + @as(i32, @intCast(gap));
    }
}

pub fn foldLayerOffsets(lg: sugiyama.LayeredGraph, geom: []NodeGeom, layer_h: []u32) void {
    for (lg.layers, 0..) |row, li| {
        var top: i32 = std.math.maxInt(i32);
        for (row) |idx| if (lg.nodes[idx] == .real) {
            top = @min(top, geom[idx].y);
        };
        if (top == std.math.maxInt(i32)) for (row) |idx| {
            top = @min(top, geom[idx].y);
        };
        var block: u32 = 0;
        for (row) |idx| {
            geom[idx].y = if (lg.nodes[idx] == .real) geom[idx].y - top else 0;
            block = @max(block, @as(u32, @intCast(geom[idx].y)) + geom[idx].h);
        }
        layer_h[li] = block;
    }
}

fn growSubGaps(lg: sugiyama.LayeredGraph, geom: []NodeGeom, layer_h: []u32, rows: gap_rows.Ledger) void {
    var i: usize = 0;
    while (i < rows.sub_gaps.len) : (i += 1) {
        const sgp = &rows.sub_gaps[i];
        const extra = rows.extraRows(sgp.gap);
        if (extra == 0) continue;
        const shift: i32 = @intCast(extra);
        for (lg.layers[sgp.layer]) |idx| if (lg.nodes[idx] == .real and geom[idx].y >= sgp.top) {
            geom[idx].y += shift;
        };
        for (rows.sub_gaps[i..]) |*later| if (later.layer == sgp.layer) {
            later.top += shift;
            if (later.far >= sgp.top) later.far += shift;
        };
        layer_h[sgp.layer] += extra;
    }
}

pub fn restack(lg: sugiyama.LayeredGraph, geom: []NodeGeom, layer_h: []u32, v_sp_per_gap: []u32, rows: gap_rows.Ledger) void {
    for (v_sp_per_gap, 0..) |*gap, i| gap.* += rows.extraRows(i);
    growSubGaps(lg, geom, layer_h, rows);
    assignY(geom, lg.layers, layer_h, v_sp_per_gap);
}

test {
    _ = @import("layout/layout_test.zig");
    _ = @import("layout/layer_axis_test.zig");
}
