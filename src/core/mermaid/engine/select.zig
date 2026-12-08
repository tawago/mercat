const std = @import("std");
const prim = @import("prim");
const ledger = @import("base/ledger.zig");
const permits_mod = @import("ledger/permits.zig");
const sem_graph = @import("sem_graph.zig");
const sketch_mod = @import("sketch.zig");
const ladder = @import("budget.zig");
const score_mod = @import("score.zig");
const raster = @import("raster.zig");
const motif_mod = @import("motif.zig");
const ink_faults = @import("raster/ink_faults.zig");

const Candidate = ladder.Candidate;

/// The graph's bundle permits, checked unless the graph is clustered.
pub fn resolvePermits(aa: std.mem.Allocator, graph: sem_graph.SemGraph) !permits_mod.BuildResult {
    const result = try permits_mod.build(aa, graph, .joined);
    if (result.report.bundle_permits_skipped_clustered) return result;
    const validation = try permits_mod.validate(aa, graph, result.plan);
    if (!validation.valid()) return error.InvalidBundlePermits;
    return result;
}

/// The lowest-scored candidate and the raster it was scored on.
pub const Chosen = struct {
    cand: Candidate,
    report: raster.RasterReport,
};

/// The lowest-scored candidate, shipped with the raster its score audited.
pub fn choose(
    aa: std.mem.Allocator,
    graph: sem_graph.SemGraph,
    bundle_permits: *const ledger.BundlePermits,
    max_width: u32,
    subgraph_edges: prim.SubgraphEdges,
) !Chosen {
    const candidates = try enumerateAll(aa, graph, bundle_permits, max_width);
    const evals = try evaluateAll(aa, candidates, graph.direction, subgraph_edges);
    const i = if (graph.degradation.walk == .in_order) try pickInOrder(aa, graph, candidates, evals) else pick(candidates, evals);
    return .{ .cand = candidates[i], .report = evals[i].report };
}

pub const Settled = struct {
    graph: sem_graph.SemGraph,
    chosen: Chosen,
};

/// A keyed graph once no shared edge crosses a member of its own bundle, bends at its head's base,
/// meets another rail or closes a loop of ink: each such edge in turn loses its key and keeps its
/// own line. When the shared drawing still holds more faulty ink than the unshared one, or turns
/// an axis the unshared one keeps within the width, nothing shares. When its relations cannot
/// cross its frames in ink a reader can trace and they can without them, the frames are left out.
pub fn settle(
    aa: std.mem.Allocator,
    graph: sem_graph.SemGraph,
    max_width: u32,
    subgraph_edges: prim.SubgraphEdges,
) !Settled {
    const framed = try settleKeys(aa, graph, max_width, subgraph_edges);
    if (graph.clusters.len == 0 or !graph.degradation.omit_cluster_boundaries) return framed;
    const bad = try untraceableChosen(aa, framed);
    if (bad == 0) return framed;
    var flat = framed.graph;
    const nodes = try aa.dupe(sem_graph.Node, flat.nodes);
    for (nodes) |*n| n.cluster = null;
    flat.nodes = nodes;
    flat.clusters = &.{};
    const unframed = try settleKeys(aa, flat, max_width, subgraph_edges);
    return if (try untraceableChosen(aa, unframed) < bad) unframed else framed;
}

/// Ink that loses a relation's path: strokes or heads lost, junctions with foreign ink, a head
/// run through, a loop, a head pointing at no box, or two relations meeting.
fn untraceableChosen(aa: std.mem.Allocator, s: Settled) !u32 {
    const r = s.chosen.report;
    const looped: u32 = @intFromBool((try ink_faults.loopEdges(aa, r.lattice)).len != 0);
    return r.edge_cells_lost + r.heads_lost + r.crossings.foreign_junction_violation + r.crossings.arrowhead_transit_violation +
        looped + ink_faults.strayHeads(r.lattice) + try ink_faults.meets(aa, s.chosen.cand.sketch, try shareKeys(aa, s.graph));
}

fn settleKeys(
    aa: std.mem.Allocator,
    graph: sem_graph.SemGraph,
    max_width: u32,
    subgraph_edges: prim.SubgraphEdges,
) !Settled {
    const shared = try settleShared(aa, graph, max_width, subgraph_edges);
    const edges = try aa.dupe(sem_graph.Edge, shared.graph.edges);
    var keyed = false;
    for (edges) |*e| {
        keyed = keyed or e.share_key != null;
        e.share_key = null;
    }
    if (!keyed) return shared;
    var g = shared.graph;
    g.edges = edges;
    const permits = (try resolvePermits(aa, g)).plan;
    const plain = try choose(aa, g, &permits, max_width, subgraph_edges);
    if (try faults(aa, shared.chosen) > try faults(aa, plain) or axisTurned(graph, shared.chosen) and !axisTurned(graph, plain) and plain.cand.sketch.bbox.w <= max_width)
        return .{ .graph = g, .chosen = plain };
    return shared;
}

fn axisTurned(graph: sem_graph.SemGraph, c: Chosen) bool {
    const d = c.cand.sketch.direction;
    return (graph.direction == .LR or graph.direction == .RL) != (d == .LR or d == .RL);
}

fn faults(aa: std.mem.Allocator, c: Chosen) !u64 {
    var unrouted: u64 = 0;
    for (c.cand.sketch.edges) |e| unrouted += @intFromBool(!e.routed());
    const r = c.report;
    const loops: u64 = @intFromBool((try ink_faults.loopEdges(aa, r.lattice)).len > 0);
    return loops + unrouted + r.edge_cells_lost + r.heads_lost + r.crossings.foreign_junction_violation +
        r.crossings.arrowhead_transit_violation + r.arrow_base.violations + r.arrow_base.lateral_arms + r.arrow_base.crossed_base;
}

fn settleShared(
    aa: std.mem.Allocator,
    graph: sem_graph.SemGraph,
    max_width: u32,
    subgraph_edges: prim.SubgraphEdges,
) !Settled {
    var g = graph;
    var rounds: usize = 0;
    while (true) : (rounds += 1) {
        const permits = (try resolvePermits(aa, g)).plan;
        const chosen = try choose(aa, g, &permits, max_width, subgraph_edges);
        const done: Settled = .{ .graph = g, .chosen = chosen };
        const one = chosen.report.crossings.crossing_edge orelse chosen.report.arrow_base.bent_edge;
        const drawn: []const ledger.EdgeId = if (one) |e| &.{e} else if (try metRail(aa, chosen.cand.sketch)) |m| m else blk: {
            const loops = try ink_faults.loopEdges(aa, chosen.report.lattice);
            if (loops.len == 0) return done;
            break :blk loops;
        };
        const strays = try namesOf(aa, chosen.cand.sketch, drawn);
        if (rounds >= g.edges.len) return done;
        const edges = try aa.dupe(sem_graph.Edge, g.edges);
        var changed = false;
        for (edges) |*e| if (ledger.containsEdge(strays, e.id) and e.share_key != null) {
            e.share_key = null;
            changed = true;
        };
        if (!changed) return done;
        g.edges = edges;
    }
}

/// The Graph names borne by the ink drawn under `drawn`: each path's and tap's origin.
pub fn namesOf(aa: std.mem.Allocator, s: sketch_mod.Sketch, drawn: []const ledger.EdgeId) ![]const ledger.EdgeId {
    var out: std.ArrayListUnmanaged(ledger.EdgeId) = .empty;
    for (drawn) |id| {
        var found = false;
        for (s.edges) |p| if (p.id == id) {
            found = true;
            try addName(aa, &out, p.origin, id);
        };
        for (s.rails) |rail| for (rail.taps) |t| if (t.edge == id) {
            found = true;
            try addName(aa, &out, t.origin, id);
        };
        if (!found) try addName(aa, &out, id, id);
    }
    return out.items;
}

fn addName(aa: std.mem.Allocator, out: *std.ArrayListUnmanaged(ledger.EdgeId), origin: ledger.EdgeId, id: ledger.EdgeId) !void {
    const name = if (origin == std.math.maxInt(ledger.EdgeId)) id else origin;
    if (!ledger.containsEdge(out.items, name)) try out.append(aa, name);
}

/// The members of the first rail whose ink meets an earlier rail's.
fn metRail(aa: std.mem.Allocator, s: sketch_mod.Sketch) !?[]const ledger.EdgeId {
    var owner: std.AutoHashMapUnmanaged(sketch_mod.Point, usize) = .empty;
    for (s.rails, 0..) |rail, ri| {
        var runs: std.ArrayListUnmanaged([2]sketch_mod.Point) = .empty;
        for (rail.stem[0 .. rail.stem.len - 1], rail.stem[1..]) |a, b| try runs.append(aa, .{ a, b });
        try runs.append(aa, rail.crossbar);
        for (rail.taps) |t| try runs.append(aa, .{ t.at, t.landing });
        for (runs.items) |run| {
            const dx = std.math.sign(run[1].x - run[0].x);
            const dy = std.math.sign(run[1].y - run[0].y);
            var p = run[0];
            while (true) : (p = .{ .x = p.x + dx, .y = p.y + dy }) {
                const got = try owner.getOrPut(aa, p);
                if (!got.found_existing) got.value_ptr.* = ri else if (got.value_ptr.* != ri) {
                    const ids = try aa.alloc(ledger.EdgeId, rail.taps.len);
                    for (rail.taps, ids) |t, *id| id.* = t.edge;
                    return ids;
                }
                if (p.x == run[1].x and p.y == run[1].y) break;
            }
        }
    }
    return null;
}

/// Where `choose` finds its candidate in the list.
pub fn chooseIndex(
    aa: std.mem.Allocator,
    graph: sem_graph.SemGraph,
    candidates: []const Candidate,
    subgraph_edges: prim.SubgraphEdges,
) !usize {
    if (graph.degradation.walk == .scored) return argmin(aa, candidates, graph.direction, subgraph_edges);
    return pickInOrder(aa, graph, candidates, try evaluateAll(aa, candidates, graph.direction, subgraph_edges));
}

/// What the sketch's raster shows of it: the counts the score prices.
pub fn audit(aa: std.mem.Allocator, s: sketch_mod.Sketch, subgraph_edges: prim.SubgraphEdges) !score_mod.RasterCounts {
    return countsOf(aa, try raster.rasterize(aa, s, subgraph_edges));
}

fn countsOf(aa: std.mem.Allocator, report: raster.RasterReport) !score_mod.RasterCounts {
    return .{
        .labels_dropped = report.labels_dropped,
        .labels_displaced = report.labels_displaced,
        .labels_omitted = report.label_plan.omittedRouted() + report.label_plan.node_dropped + report.label_plan.cluster_dropped,
        .edge_cells_lost = report.edge_cells_lost,
        .heads_lost = report.heads_lost,
        .foreign_junction = report.crossings.foreign_junction_violation,
        .arrowhead_transit = report.crossings.arrowhead_transit_violation,
        .arrow_base = report.arrow_base.violations,
        .arm_into_head = report.arrow_base.lateral_arms,
        .crossed_base = report.arrow_base.crossed_base,
        .label_cells = try labelCells(aa, report.lattice),
    };
}

fn labelCells(aa: std.mem.Allocator, lat: @FieldType(raster.RasterReport, "lattice")) ![]const sketch_mod.Point {
    var out: std.ArrayListUnmanaged(sketch_mod.Point) = .empty;
    for (lat.cells, 0..) |c, i| switch (c.occupant) {
        .label_char, .label_cont => try out.append(aa, .{ .x = @intCast(i % lat.width), .y = @intCast(i / lat.width) }),
        else => {},
    };
    return out.items;
}

pub const Evaluation = struct {
    counts: score_mod.RasterCounts,
    score: score_mod.Score,
    report: raster.RasterReport,
};

/// The raster, its audit counts and the score of a sketch; `index` is its tie-break place.
pub fn evaluate(
    aa: std.mem.Allocator,
    s: sketch_mod.Sketch,
    source_direction: sem_graph.Direction,
    index: u32,
    subgraph_edges: prim.SubgraphEdges,
) !Evaluation {
    const report = try raster.rasterize(aa, s, subgraph_edges);
    const counts = try countsOf(aa, report);
    return .{ .counts = counts, .score = try score_mod.eval(aa, s, source_direction, index, counts), .report = report };
}

fn evaluateAll(
    aa: std.mem.Allocator,
    candidates: []const Candidate,
    source_direction: sem_graph.Direction,
    subgraph_edges: prim.SubgraphEdges,
) ![]const Evaluation {
    const evals = try aa.alloc(Evaluation, candidates.len);
    for (candidates, evals, 0..) |cand, *e, i| e.* = try evaluate(aa, cand.sketch, source_direction, @intCast(i), subgraph_edges);
    return evals;
}

/// Raw rungs in rung order, then motif-packed rungs, then bridge variants.
pub fn enumerateAll(
    aa: std.mem.Allocator,
    graph: sem_graph.SemGraph,
    bundle_permits: *const ledger.BundlePermits,
    max_width: u32,
) ![]const Candidate {
    var list: std.ArrayListUnmanaged(Candidate) = .empty;
    try list.appendSlice(aa, try ladder.enumerate(aa, graph, bundle_permits, max_width));
    try list.appendSlice(aa, try packedCandidates(aa, graph, bundle_permits, max_width));
    try appendBridgeVariants(aa, &list, graph, bundle_permits, max_width);
    try appendBackEdgeVariants(aa, &list, graph, bundle_permits, max_width);
    return list.toOwnedSlice(aa);
}

fn appendBridgeVariants(
    aa: std.mem.Allocator,
    list: *std.ArrayListUnmanaged(Candidate),
    graph: sem_graph.SemGraph,
    bundle_permits: *const ledger.BundlePermits,
    max_width: u32,
) !void {
    if (graph.clusters.len == 0) return;
    const fit = ladder.firstFit(list.items).rung;
    const rungs: []const ladder.Rung = if (fit == .natural) &.{.natural} else &.{ .natural, fit };
    for (rungs) |rung| {
        const base = rawAt(list.items, rung);
        for ([2]ladder.Transform{ .bridge_dodged, .bridge_railed }) |transform| {
            if (transform == .bridge_railed and !graph.sharing_by_place) continue;
            const variant = try ladder.run(aa, graph, bundle_permits, max_width, rung, transform);
            if (sameEdgeGeometry(base, variant.sketch)) continue;
            try list.append(aa, variant);
        }
    }
}

fn appendBackEdgeVariants(
    aa: std.mem.Allocator,
    list: *std.ArrayListUnmanaged(Candidate),
    graph: sem_graph.SemGraph,
    bundle_permits: *const ledger.BundlePermits,
    max_width: u32,
) !void {
    const fit = ladder.firstFit(list.items).rung;
    const rungs: []const ladder.Rung = if (fit == .natural) &.{.natural} else &.{ .natural, fit };
    for (rungs) |rung| {
        for ([5]ladder.Transform{ .back_edge_split, .tight_column, .back_edge_split_tight_column, .back_edge_zigzag, .back_edge_zigzag_tight_column }) |transform| {
            if (!transform.appliesTo(graph.direction)) continue;
            const variant = try ladder.run(aa, graph, bundle_permits, max_width, rung, transform);
            if (sameEdgeGeometry(rawAt(list.items, rung), variant.sketch)) continue;
            try list.append(aa, variant);
        }
    }
}

fn rawAt(candidates: []const Candidate, rung: ladder.Rung) sketch_mod.Sketch {
    for (candidates) |c| if (c.transform == .raw and c.rung == rung) return c.sketch;
    unreachable;
}

fn sameEdgeGeometry(a: sketch_mod.Sketch, b: sketch_mod.Sketch) bool {
    if (a.edges.len != b.edges.len) return false;
    for (a.edges, b.edges) |ea, eb| {
        if (ea.id != eb.id or ea.polyline.len != eb.polyline.len) return false;
        for (ea.polyline, eb.polyline) |pa, pb| {
            if (pa.x != pb.x or pa.y != pb.y) return false;
        }
    }
    return true;
}

/// The graph's motif-packed layouts at the packing rungs; empty when the graph has nothing to pack.
pub fn packedCandidates(
    aa: std.mem.Allocator,
    graph: sem_graph.SemGraph,
    bundle_permits: *const ledger.BundlePermits,
    max_width: u32,
) ![]const Candidate {
    if (!graph.sharing_by_place or !ladder.Transform.motif_pack.appliesTo(graph.direction)) return &.{};
    const tree = try motif_mod.decompose(aa, graph);
    const packed_graph = (try motif_mod.pack.transform(aa, graph, tree)) orelse return &.{};

    const rungs = ladder.Transform.motif_pack.rungs();
    const out = try aa.alloc(Candidate, rungs.len);
    for (rungs, out) |rung, *c| c.* = try ladder.run(aa, packed_graph, bundle_permits, max_width, rung, .motif_pack);
    return out;
}

/// Index of the lowest score, the earlier candidate winning a tie. Truncate may win only
/// when raw natural overflows, leaves an edge unrouted, or breaks integrity, and a challenger must beat raw
/// natural by the natural-preference margin.
pub fn argmin(
    aa: std.mem.Allocator,
    candidates: []const Candidate,
    source_direction: sem_graph.Direction,
    subgraph_edges: prim.SubgraphEdges,
) !usize {
    return pick(candidates, try evaluateAll(aa, candidates, source_direction, subgraph_edges));
}

fn pick(candidates: []const Candidate, evals: []const Evaluation) usize {
    const natural: ?usize = for (candidates, 0..) |c, i| {
        if (c.rung == .natural and c.transform == .raw) break i;
    } else null;
    const truncate_allowed = if (natural) |n| evals[n].score.t_omit.relations > 0 or evals[n].score.t0_fit > 0 or evals[n].score.t1_integrity > 0 else true;

    var best: ?usize = null;
    for (candidates, evals, 0..) |c, e, i| {
        if (c.rung == .truncate and !truncate_allowed) continue;
        if (best == null or e.score.lessThan(evals[best.?].score)) best = i;
    }
    const n = natural orelse return best.?;
    return if (score_mod.displacesNatural(evals[best.?].score, evals[n].score)) best.? else n;
}

/// The ladder walked step by step: the first step with a sound candidate (no illegal ink, it fits, routes
/// every relation, keeps every label and head, and runs through no box), the lowest score within it. When
/// none is sound, the one with the least illegal ink, then the one that leaves out or cuts the fewest
/// relations and boxes, then the least width over.
pub fn pickInOrder(aa: std.mem.Allocator, graph: sem_graph.SemGraph, candidates: []const Candidate, evals: []const Evaluation) !usize {
    const keys = try shareKeys(aa, graph);
    var best: usize = 0;
    var best_key = try shortfall(aa, keys, candidates[0], evals[0]);
    for (candidates[1..], evals[1..], 1..) |c, e, i| {
        const key = try shortfall(aa, keys, c, e);
        const order = std.mem.order(u32, &key, &best_key);
        if (order == .lt or (order == .eq and inOrderBefore(c, e, candidates[best], evals[best], graph.direction))) {
            best = i;
            best_key = key;
        }
    }
    return best;
}

fn shareKeys(aa: std.mem.Allocator, graph: sem_graph.SemGraph) ![]const ?u8 {
    var n: usize = 0;
    for (graph.edges) |e| n = @max(n, @as(usize, e.id) + 1);
    const keys = try aa.alloc(?u8, n);
    @memset(keys, null);
    for (graph.edges) |e| keys[e.id] = e.share_key;
    return keys;
}

/// Ink a reader cannot trace: what the raster refuses, ink closing on itself, a head pointing at
/// no box and two relations meeting other than by a straight crossing.
fn untraceable(aa: std.mem.Allocator, keys: []const ?u8, c: Candidate, e: Evaluation) !u32 {
    const looped: u32 = @intFromBool((try ink_faults.loopEdges(aa, e.report.lattice)).len != 0);
    return illegalInk(e.counts) + looped + ink_faults.strayHeads(e.report.lattice) + try ink_faults.meets(aa, c.sketch, keys);
}

fn shortfall(aa: std.mem.Allocator, keys: []const ?u8, c: Candidate, e: Evaluation) ![5]u32 {
    const s = e.score;
    return .{ try untraceable(aa, keys, c, e), s.t_omit.relations + cutBoxes(c.sketch), s.t0_fit, s.t_omit.silenced(), s.t1_integrity };
}

fn illegalInk(k: score_mod.RasterCounts) u32 {
    return k.edge_cells_lost + k.foreign_junction + k.arrowhead_transit + k.arrow_base + k.crossed_base + k.arm_into_head;
}

/// The step that leaves out the fewest end labels, whatever its direction; then among the steps
/// that keep the declared direction and the padding, the one that draws the fewest in a slot that
/// fails its check, then the earliest; after them the later steps in their order.
fn inOrderBefore(a: Candidate, ea: Evaluation, b: Candidate, eb: Evaluation, declared: sem_graph.Direction) bool {
    const sa = step(a, declared);
    const sb = step(b, declared);
    const oa = endsOmitted(ea);
    const ob = endsOmitted(eb);
    if (oa != ob) return oa < ob;
    const last_kept = @intFromEnum(ladder.Rung.wrap_labels);
    if (sa <= last_kept and sb <= last_kept) {
        const ra = endsReported(ea);
        const rb = endsReported(eb);
        if (ra != rb) return ra < rb;
    }
    if (sa != sb) return sa < sb;
    return ea.score.lessThan(eb.score);
}

fn endsOmitted(e: Evaluation) u32 {
    var n: u32 = 0;
    for (e.report.label_plan.ends) |end| n += @intFromBool(end.omitted != null);
    return n;
}

fn endsReported(e: Evaluation) u32 {
    var n: u32 = 0;
    for (e.report.label_plan.ends) |end| n += @intFromBool(end.omitted == null and end.defect != null);
    return n;
}

fn step(c: Candidate, declared: sem_graph.Direction) u8 {
    const turned = c.sketch.direction != declared;
    return @backingInt(c.rung) + @intFromBool(c.rung == .truncate and turned);
}

/// Boxes the width cuts: any column of theirs at or past the width.
pub fn cutBoxes(s: sketch_mod.Sketch) u32 {
    var n: u32 = 0;
    for (s.nodes) |p| {
        if (p.rect.right() - s.bbox.x > @as(i32, @intCast(s.budget.max_width))) n += 1;
    }
    return n;
}
