const std = @import("std");
const kit = @import("../kit_test.zig");
const ledger = @import("base/ledger.zig");
const sem_graph = @import("sem_graph.zig");
const sketch_mod = @import("sketch.zig");
const ladder = @import("budget.zig");
const select = @import("select.zig");
const permits_mod = @import("ledger/permits.zig");
const raster = @import("raster.zig");
const score_mod = @import("score.zig");
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const Point = sketch_mod.Point;
const no_permits: ledger.BundlePermits = .{ .policy = .joined };

fn counts(s: sketch_mod.Sketch, mode: @import("prim").SubgraphEdges) !score_mod.RasterCounts {
    return (try select.evaluate(kit.arena(), s, .TD, 0, mode)).counts;
}

test "truncate cannot win while natural fits cleanly" {
    defer @import("../kit_test.zig").reset();
    const a = kit.arena();
    const g = try kit.graph("flowchart TD\n  A --> B\n  B --> C\n");
    const candidates = try ladder.enumerate(a, g, &no_permits, 80);
    const ns = (try select.evaluate(a, candidates[@backingInt(ladder.Rung.natural)].sketch, g.direction, 0, .bridge)).score;
    const ts = (try select.evaluate(a, candidates[@backingInt(ladder.Rung.truncate)].sketch, g.direction, 4, .bridge)).score;
    try expectEqual(@as(u32, 0), ns.t0_fit);
    try expectEqual(@as(u32, 0), ns.t1_integrity);
    try expect(ts.lessThan(ns));
    try expect(candidates[try select.argmin(a, candidates, g.direction, .bridge)].rung != .truncate);
}

test "packed candidates: a TD parallel graph yields clustered motif_pack candidates; LR yields none" {
    defer @import("../kit_test.zig").reset();
    const a = kit.arena();
    const packed_cands = try select.packedCandidates(a, try kit.graph("flowchart TD\n  A --> B1 --> C1\n  A --> B2 --> C2\n"), &no_permits, 80);
    try expect(packed_cands.len != 0);
    for (packed_cands) |cand| try expect(cand.transform.pack and cand.sketch.clusters.len != 0);
    try expectEqual(@as(usize, 0), (try select.packedCandidates(a, try kit.graph("flowchart LR\n  A --> B1 --> C1\n  A --> B2 --> C2\n"), &no_permits, 80)).len);
}

test "a clustered render's rail bundles come from its piece plan and survive the stitch" {
    defer @import("../kit_test.zig").reset();
    const a = kit.arena();
    const g = try kit.graph("flowchart TD\n  subgraph S\n    A --> B\n    A --> C\n    A --> D\n  end\n  B --> Z\n");
    const permits = (try permits_mod.build(a, g, .joined)).plan;
    const sharing = (try select.choose(a, g, &permits, 120, .bridge)).cand.sketch.sharing;
    try expectEqual(@as(usize, 1), sharing.realized.selected_bundles.len);
    const rail = sharing.realized.selected_bundles[0];
    try expectEqual(@as(usize, 3), rail.members.len);
    var plan_sets: usize = 0;
    for (sharing.bundles) |set| {
        try expect((set.origin == .selected_bundle or set.origin == .port_share) and set.members.len >= 2);
        if (set.origin != .selected_bundle) continue;
        plan_sets += 1;
        try std.testing.expectEqualSlices(ledger.EdgeId, rail.members, set.members);
    }
    try expectEqual(@as(usize, 1), plan_sets);
}

fn permitsFor(g: sem_graph.SemGraph) !ledger.BundlePermits {
    var plan = (try permits_mod.build(kit.arena(), g, .joined)).plan;
    plan.scope = .skipped_clustered;
    return plan;
}

test "the audit prices the raster that ships: the subgraph-edge mode changes the counts" {
    defer @import("../kit_test.zig").reset();
    const a = kit.arena();
    const g = try kit.graph("flowchart TD\n  subgraph S1\n    A --> B\n  end\n  subgraph S2\n    C --> D\n  end\n  A --> D\n  C --> B\n");
    const permits = try permitsFor(g);
    const winner = try select.choose(a, g, &permits, 90, .cross);
    const shipped = winner.report;
    const priced = try counts(winner.cand.sketch, .cross);
    try std.testing.expectEqualDeep((try raster.rasterize(a, winner.cand.sketch, .cross)).lattice.cells, shipped.lattice.cells);
    try expectEqual(shipped.arrow_base.violations, priced.arrow_base);
    try expectEqual(shipped.crossings.foreign_junction_violation, priced.foreign_junction);
    try expectEqual(shipped.crossings.arrowhead_transit_violation, priced.arrowhead_transit);
    try expectEqual(shipped.edge_cells_lost, priced.edge_cells_lost);
    try expect((try counts(winner.cand.sketch, .bridge)).arrow_base != priced.arrow_base);
}

fn bridgePin(cross_x: i32) !sketch_mod.Sketch {
    const a = kit.arena();
    var s = kit.emptySketch(13, 6, .TD);
    s.nodes = try a.dupe(sketch_mod.NodePlacement, &.{ kit.mkPlacement(1, .{ .x = 0, .y = 0, .w = 5, .h = 3 }), kit.mkPlacement(2, .{ .x = 8, .y = 0, .w = 5, .h = 3 }) });
    s.edges = try a.dupe(sketch_mod.EdgePath, &.{
        kit.makeEdge(0, try a.dupe(Point, &.{ .{ .x = 4, .y = 1 }, .{ .x = 8, .y = 1 } }), .{ .from = 1, .to = 2, .offsets = .{ 1, 1 } }),
        kit.makeEdge(1, try a.dupe(Point, &.{ .{ .x = cross_x, .y = 5 }, .{ .x = cross_x, .y = 0 } }), .{ .from = 3, .to = 4, .sides = .{ .north, .south }, .arrow_to = .none }),
    });
    return s;
}

fn winnerOf(raw: sketch_mod.Sketch, dodged: sketch_mod.Sketch) !usize {
    return select.argmin(kit.arena(), &.{ .{ .rung = .natural, .sketch = raw, .transform = .raw }, .{ .rung = .natural, .sketch = dodged, .transform = .{ .bridge = .dodged } } }, .TD, .bridge);
}

test "bridge variants: the real-raster score decides, and flips when the counts flip" {
    defer @import("../kit_test.zig").reset();
    const clean = try bridgePin(5);
    const bad = try bridgePin(7);
    try expectEqual(@as(u32, 0), (try counts(clean, .bridge)).arrowhead_transit);
    try expect((try counts(bad, .bridge)).arrowhead_transit > 0);
    try expectEqual(@as(usize, 0), try winnerOf(clean, bad));
    try expectEqual(@as(usize, 1), try winnerOf(bad, clean));
}

test "a crossing on the cell behind an arrowhead is priced; one cell further back is not" {
    defer @import("../kit_test.zig").reset();
    const far = try bridgePin(5);
    const base = try bridgePin(6);
    try expectEqual(@as(u32, 0), (try counts(far, .bridge)).crossed_base);
    try expectEqual(@as(u32, 1), (try counts(base, .bridge)).crossed_base);
    try expectEqual(@as(usize, 1), try winnerOf(base, far));
}

fn sameInk(x: sketch_mod.Sketch, y: sketch_mod.Sketch) bool {
    if (x.edges.len != y.edges.len) return false;
    for (x.edges, y.edges) |ex, ey| {
        if (ex.polyline.len != ey.polyline.len) return false;
        for (ex.polyline, ey.polyline) |px, py| if (!px.eql(py)) return false;
    }
    return true;
}

test "bridge variants: a clustered graph enumerates dodged/railed twins behind the raw set" {
    defer @import("../kit_test.zig").reset();
    const a = kit.arena();
    const flat = try kit.graph("flowchart TD\n  A --> B\n  A --> C\n");
    const flat_permits = try permitsFor(flat);
    for (try select.enumerateAll(a, flat, &flat_permits, 120)) |c| try expect(c.transform.bridge == .plain);
    const clustered = try kit.graph("flowchart TD\n  subgraph S1\n    A --> B\n  end\n  subgraph S2\n    C --> D\n  end\n  A --> C\n  A --> D\n  B --> D");
    const permits = try permitsFor(clustered);
    const set = try select.enumerateAll(a, clustered, &permits, 120);
    var last_raw: usize = 0;
    var first_bridge: usize = set.len;
    for (set, 0..) |c, i| {
        if (c.transform.isRaw()) last_raw = i;
        if (c.transform.bridge == .plain) continue;
        first_bridge = @min(first_bridge, i);
        for (set) |base| try expect(!base.transform.isRaw() or base.rung != c.rung or !sameInk(base.sketch, c.sketch));
    }
    try expect(first_bridge > last_raw);
}

test "a clipped candidate that routes everything beats a fitting one with an unrouted edge" {
    defer @import("../kit_test.zig").reset();
    const a = kit.arena();
    const g = try kit.graph("flowchart TD\n  A --> B\n  B --> C\n");
    const natural = (try select.enumerateAll(a, g, &no_permits, 120))[@backingInt(ladder.Rung.natural)].sketch;
    var clipped = natural;
    clipped.budget.max_width = natural.bbox.w - 1;
    var unrouted = natural;
    const edges = try a.dupe(sketch_mod.EdgePath, natural.edges);
    edges[0].polyline = &.{};
    unrouted.edges = edges;
    const cands = [_]ladder.Candidate{ .{ .rung = .natural, .sketch = clipped, .transform = .raw }, .{ .rung = .tight, .sketch = unrouted, .transform = .raw } };
    try expect((try select.evaluate(a, clipped, .TD, 0, .bridge)).score.t0_fit > 0);
    try expectEqual(@as(u32, 1), (try select.evaluate(a, unrouted, .TD, 1, .bridge)).score.t_omit.relations);
    try expectEqual(@as(usize, 0), try select.chooseIndex(a, g, &cands, .bridge));
}

test "fewer omitted labels beat a lower composite, and an unrouted relation outranks labels" {
    defer @import("../kit_test.zig").reset();
    const keeping: score_mod.Score = .{ .t0_fit = 0, .t1_integrity = 0, .t2_legibility = 0, .t3_height = 0, .t4_index = 1, .t12_composite = 1_000_000 };
    var dropping = keeping;
    dropping.t4_index = 0;
    dropping.t12_composite = 0;
    dropping.t_omit.labels = 1;
    try expect(keeping.lessThan(dropping));
    try expect(score_mod.displacesNatural(keeping, dropping));
    var unrouting = keeping;
    unrouting.t_omit.relations = 1;
    var labelless = keeping;
    labelless.t_omit.labels = 5;
    try expect(labelless.lessThan(unrouting));
    var clipped = keeping;
    clipped.t0_fit = 1;
    try expect(clipped.lessThan(unrouting));
    try expect(labelless.lessThan(clipped));
}

test "the natural margin never keeps natural over a candidate with fewer omissions" {
    defer @import("../kit_test.zig").reset();
    const natural: score_mod.Score = .{ .t0_fit = 0, .t_omit = .{ .labels = 1 }, .t1_integrity = 0, .t2_legibility = 0, .t3_height = 0, .t4_index = 0, .t12_composite = 1000 };
    var close = natural;
    close.t4_index = 1;
    close.t_omit = .{};
    close.t12_composite = natural.t12_composite + score_mod.NATURAL_PREFERENCE_MARGIN * 4;
    try expect(score_mod.displacesNatural(close, natural));
    close.t12_composite = natural.t12_composite - 1;
    try expect(score_mod.displacesNatural(close, natural));
}

test "a stray is named by the edge its ink bears, never by the number it was drawn under" {
    defer @import("../kit_test.zig").reset();
    const poly = [_]Point{ .{ .x = 0, .y = 0 }, .{ .x = 0, .y = 4 } };
    var s = kit.emptySketch(3, 5, .TD);
    s.edges = &.{ kit.makeEdge(9, &poly, .{ .origin = 3 }), kit.makeEdge(5, &poly, .{}) };
    const taps = [_]sketch_mod.Tap{.{ .edge = 8, .node = 2, .at = .{ .x = 2, .y = 2 }, .landing = .{ .x = 2, .y = 4 }, .origin = 4 }};
    s.rails = &.{.{ .pivot = 0, .stem = poly[0..1] ++ [_]Point{.{ .x = 0, .y = 2 }}, .crossbar = .{ .{ .x = 0, .y = 2 }, .{ .x = 2, .y = 2 } }, .taps = &taps, .kind = .solid }};
    try std.testing.expectEqualSlices(ledger.EdgeId, &.{ 3, 4, 5 }, try select.namesOf(kit.arena(), s, &.{ 9, 8, 5, 9 }));
}
