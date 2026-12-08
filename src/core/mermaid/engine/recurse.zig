const std = @import("std");
const prim = @import("prim");
const sketch = @import("sketch.zig");
const sem_graph = @import("sem_graph.zig");
const coords = @import("layout.zig");
const cluster_split = @import("cluster/split.zig");
const cluster_stitch = @import("cluster/stitch.zig");
const molecules = @import("cluster/molecules.zig");
const bundle_commit = @import("layout/bundle_commit.zig");
const ledger = @import("base/ledger.zig");

pub const RecurseError = coords.CoordsError || cluster_stitch.StitchError;

pub const hasLabelledCrossing = cluster_split.hasLabelledCrossing;

pub fn layoutPieces(
    arena: std.mem.Allocator,
    graph: sem_graph.SemGraph,
    opts: coords.LayoutOptions,
) RecurseError!sketch.Sketch {
    return (try layoutClustered(arena, try sem_graph.stampMolecules(arena, graph), opts, .{})).sketch;
}

pub fn layoutClustered(
    arena: std.mem.Allocator,
    graph: sem_graph.SemGraph,
    opts: coords.LayoutOptions,
    inherited: cluster_split.Inherited,
) RecurseError!cluster_stitch.Clustered {
    var sr = try cluster_split.split(arena, graph, inherited);
    if (opts.crossing_room and !sr.isFlat()) sr = try cluster_split.giveRoom(arena, graph, sr, inherited, try coords.flowRanks(arena, sr.pieces[0].graph));

    if (sr.isFlat()) {
        var flat_opts = opts;
        flat_opts.departures = try departingNodes(arena, inherited.departures, null);
        flat_opts.crossing_ends = try crossingEnds(arena, inherited, null);
        return .{ .sketch = try layoutPart(arena, sr.pieces[0].graph, flat_opts) };
    }
    var outer_opts = opts;
    outer_opts.part_of_flat_plan = flatPlan(opts);
    outer_opts.departures = try departingNodes(arena, inherited.departures, sr.pieces[0].index);
    outer_opts.crossing_ends = try crossingEnds(arena, inherited, sr.pieces[0].index);

    const choices = try arena.alloc(ChildChoice, sr.pieces.len);
    var any_flip = false;
    for (sr.pieces[1..], 1..) |piece, i| {
        var child_opts = opts;
        child_opts.part_of_flat_plan = flatPlan(opts);
        child_opts.max_width = opts.max_width -| pieceFrameOverheadX(sr, i, opts.spacing_scale);
        choices[i] = try layoutChild(arena, piece.graph, child_opts, try sr.childInherited(arena, i));
        if (choices[i].flipped != null) any_flip = true;
    }

    const declared_out = try stitchChoices(arena, sr, outer_opts, choices, false);
    if (!any_flip) return declared_out;

    const greedy_out = try stitchChoices(arena, sr, outer_opts, choices, true);
    if (greedy_out.sketch.bbox.w < declared_out.sketch.bbox.w) return greedy_out;
    return declared_out;
}

fn stitchChoices(
    arena: std.mem.Allocator,
    sr: cluster_split.SplitResult,
    opts: coords.LayoutOptions,
    choices: []const ChildChoice,
    flipped: bool,
) RecurseError!cluster_stitch.Clustered {
    const children = try arena.alloc(cluster_stitch.Clustered, sr.pieces.len);
    for (choices[1..], 1..) |c, i| children[i] = if (flipped) c.flipped orelse c.declared else c.declared;
    return stitchOuter(arena, sr, opts, children);
}

pub fn stitchOuter(
    arena: std.mem.Allocator,
    sr: cluster_split.SplitResult,
    opts: coords.LayoutOptions,
    children: []cluster_stitch.Clustered,
) RecurseError!cluster_stitch.Clustered {
    const fixed = try arena.alloc(coords.FixedSize, sr.supers.len);
    for (sr.supers, 0..) |super, i| {
        const sz = cluster_stitch.superSize(children[super.child_piece].sketch.bbox, opts.spacing_scale, super.synthetic);
        const ei = cluster_stitch.entryInsetFor(sr, children, super, opts.spacing_scale);
        fixed[i] = .{ .node = super.outer_node, .w = sz.w + ei.wExtra(), .h = sz.h + ei.hExtra(), .synthetic = super.synthetic };
    }
    var outer_opts = opts;
    outer_opts.fixed_sizes = fixed;
    const outer = try layoutPart(arena, sr.pieces[0].graph, outer_opts);
    children[0] = .{ .sketch = outer };
    const authored_cluster_run = if (opts.bundle_permits) |p| !p.isFlat() else false;
    var out = try cluster_stitch.stitch(arena, sr, outer, children, opts.spacing_scale, authored_cluster_run, opts.bridge_build);
    const m = out.sketch;
    out.sketch.slots = try coords.standingSlots(arena, m.slots, m.edges, m.rails, m.nodes, m.clusters);
    out.sketch.slots_omitted += @intCast(m.slots.len - out.sketch.slots.len);
    return out;
}

/// A part laid out. With no edge to its own boundary, each molecule nodes is laid out alone and
/// they are put together side by side across the flow, in their order, the spacing in a layer
/// apart and never less than one blank cell; else the part is laid out as one.
pub fn layoutPart(arena: std.mem.Allocator, graph: sem_graph.SemGraph, opts: coords.LayoutOptions) RecurseError!sketch.Sketch {
    const n = molecules.count(graph);
    if (n < 2 or opts.crossing_ends.len != 0 or opts.departures.len != 0) return coords.layout(arena, graph, opts);
    const flat_plan: ?ledger.BundlePermits = if (opts.bundle_permits) |p| (if (!p.isFlat()) null else if (opts.part_of_flat_plan) try bundle_commit.byPlace(arena, graph, p.*) else p.*) else null;
    const parts = try arena.alloc(molecules.Part, n);
    for (parts, 0..) |*part, m| {
        const alone = try molecules.cut(arena, graph, @intCast(m));
        var own = opts;
        own.fixed_sizes = try ownSizes(arena, opts.fixed_sizes, alone);
        if (flat_plan) |plan| {
            const cut_plan = try arena.create(ledger.BundlePermits);
            cut_plan.* = try molecules.cutPlan(arena, plan, alone);
            own.bundle_permits = cut_plan;
            own.part_of_flat_plan = false;
        }
        const s = try coords.layout(arena, alone, own);
        part.* = .{ .sketch = s, .first = molecules.firstLine(s, try earliestLayer(arena, alone)) };
    }
    return molecules.join(arena, parts, @max(coords.layerSpacing(graph.direction, opts), 1));
}

fn ownSizes(arena: std.mem.Allocator, sizes: []const coords.FixedSize, part: sem_graph.SemGraph) RecurseError![]const coords.FixedSize {
    var out: std.ArrayListUnmanaged(coords.FixedSize) = .empty;
    for (sizes) |f| if (molecules.holds(part.nodes, f.node)) try out.append(arena, f);
    return out.toOwnedSlice(arena);
}

fn earliestLayer(arena: std.mem.Allocator, graph: sem_graph.SemGraph) RecurseError![]const sem_graph.NodeId {
    const ranks = try coords.flowRanks(arena, graph);
    var out: std.ArrayListUnmanaged(sem_graph.NodeId) = .empty;
    for (graph.nodes, ranks) |node, r| if (r == 0) try out.append(arena, node.id);
    return out.toOwnedSlice(arena);
}

pub fn pieceFrameOverheadX(sr: cluster_split.SplitResult, piece_idx: usize, scale: u32) u32 {
    for (sr.supers) |s| {
        if (s.child_piece == piece_idx) {
            return if (s.synthetic) 0 else prim.frameOverheadX(scale);
        }
    }
    return prim.frameOverheadX(scale);
}

const ChildChoice = struct {
    declared: cluster_stitch.Clustered,
    flipped: ?cluster_stitch.Clustered,
};

pub fn layoutChild(
    arena: std.mem.Allocator,
    graph: sem_graph.SemGraph,
    child_opts: coords.LayoutOptions,
    inherited: cluster_split.Inherited,
) RecurseError!ChildChoice {
    const declared = try layoutClustered(arena, graph, child_opts, inherited);
    if (declared.sketch.bbox.w <= child_opts.max_width) {
        return .{ .declared = declared, .flipped = null };
    }

    var rotated_graph = graph;
    rotated_graph.direction = prim.rotatedDirection(graph.direction);
    const rotated = try layoutClustered(arena, rotated_graph, child_opts, inherited);

    if (rotated.sketch.bbox.w < declared.sketch.bbox.w and
        rotated.sketch.bbox.w <= child_opts.max_width)
    {
        return .{ .declared = declared, .flipped = rotated };
    }
    return .{ .declared = declared, .flipped = null };
}

fn flatPlan(opts: coords.LayoutOptions) bool {
    return if (opts.bundle_permits) |p| p.isFlat() else false;
}

fn departingNodes(arena: std.mem.Allocator, departures: []const cluster_split.Departure, part: ?cluster_split.PartIndex) RecurseError![]const sem_graph.NodeId {
    var out: std.ArrayListUnmanaged(sem_graph.NodeId) = .empty;
    for (departures) |d| {
        if (part == null or part.?.holds(d.from)) try out.append(arena, d.from);
    }
    return out.toOwnedSlice(arena);
}

/// The inherited ends the part holds: all of them when `part` is null.
fn crossingEnds(arena: std.mem.Allocator, inherited: cluster_split.Inherited, part: ?cluster_split.PartIndex) RecurseError![]const coords.CrossingEnd {
    var out: std.ArrayListUnmanaged(coords.CrossingEnd) = .empty;
    for (inherited.arrivals) |a| try appendEnd(arena, &out, .{ .node = a.to, .side = a.side, .edge = a.edge, .end = .target }, a.end_w, part);
    for (inherited.departures) |d| try appendEnd(arena, &out, .{ .node = d.from, .side = d.side, .edge = d.edge, .end = .source }, d.end_w, part);
    return out.toOwnedSlice(arena);
}

fn appendEnd(arena: std.mem.Allocator, out: *std.ArrayListUnmanaged(coords.CrossingEnd), at: coords.CrossingEnd, end_w: u32, part: ?cluster_split.PartIndex) RecurseError!void {
    const upright = at.side == .north or at.side == .south;
    var end = at;
    end.extra = if (end_w == 0) 0 else if (upright) end_w + 2 else 1;
    if (part == null or part.?.holds(at.node)) try out.append(arena, end);
}

test {
    _ = @import("recurse_test.zig");
}
