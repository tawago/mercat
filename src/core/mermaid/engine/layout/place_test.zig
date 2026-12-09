const std = @import("std");
const kit = @import("../../kit_test.zig");
const lk = @import("kit_test.zig");
const sg = @import("../sem_graph.zig");
const sk = @import("../sketch.zig");
const coords = @import("../layout.zig");
const sugiyama = @import("sugiyama.zig");
const crossing = @import("crossing.zig");
const x_assign = @import("x_assign.zig");
const pressure = @import("pressure.zig");
const decascade = @import("decascade.zig");
const rank_grid = @import("rank_grid.zig");
const components = @import("components.zig");
const sizing = @import("sizing.zig");
const bbox = @import("bbox.zig");
const mirror = @import("mirror.zig");
const lanes = @import("lanes.zig");
const back_edges = @import("back_edges.zig");

const eq = lk.eq;
const expect = lk.expect;
const none = kit.mkGraph(.TD, &.{}, &.{});

fn layers(source: []const u8) !sugiyama.LayeredGraph {
    return sugiyama.assignLayers(lk.arena(), try kit.graph(source));
}

test "layering: a diamond has three layers, a cycle loses one edge, a self-loop none, and an empty graph is an error" {
    defer @import("../../kit_test.zig").reset();
    const diamond = try layers("graph TD\nA-->B\nA-->C\nB-->D\nC-->D");
    try eq(.{ 3, 1, 2, 1, 0 }, .{ diamond.layers.len, diamond.layers[0].len, diamond.layers[1].len, diamond.layers[2].len, diamond.reversed_edges.len });
    const cycle = try layers("graph TD\nA-->B\nB-->C\nC-->A");
    try eq(.{ 3, 1 }, .{ cycle.layers.len, cycle.reversed_edges.len });
    try expect(cycle.isReversed(cycle.reversed_edges[0]));
    try eq(1, (try layers("graph TD\nA-->A\nA-->B")).edges.len);
    try std.testing.expectError(error.EmptyGraph, sugiyama.assignLayers(lk.arena(), none));
}

test "a long edge inserts one virtual per skipped layer, so every layered edge spans one layer" {
    defer @import("../../kit_test.zig").reset();
    const lg = try layers("graph TD\nA-->B\nB-->C\nC-->D\nA-->D");
    const layer_of = lk.layerOf(lg);
    var virtuals: usize = 0;
    for (lg.nodes) |n| virtuals += @intFromBool(n == .virtual);
    try eq(2, virtuals);
    for (lg.edges) |e| try eq(layer_of[e.from] + 1, layer_of[e.to]);
    try eq(2, (try lg.virtualsOf(lk.arena(), 3)).len);
}

test "iterative cycle-removal DFS handles a very deep chain without stack overflow; the earlier-layer fact decides which end is laid out first" {
    defer @import("../../kit_test.zig").reset();
    const n = 20000;
    const nodes = try lk.arena().alloc(sg.Node, n);
    const edges = try lk.arena().alloc(sg.Edge, n - 1);
    for (nodes, 0..) |*node, i| node.* = kit.mkNode(@intCast(i), "n");
    for (edges, 0..) |*e, i| e.* = kit.mkEdge(@intCast(i), @intCast(i), @intCast(i + 1));
    try eq(n, (try sugiyama.assignLayers(lk.arena(), kit.mkGraph(.TD, nodes, edges))).layers.len);
    var g = try kit.graph("graph TD\nA-->B");
    const flipped = try lk.arena().dupe(sg.Edge, g.edges);
    flipped[0].earlier = flipped[0].to;
    g.edges = flipped;
    const lg = try sugiyama.assignLayers(lk.arena(), g);
    try eq(.{ sugiyama.LayerNode{ .real = 1 }, 0 }, .{ lg.nodes[lg.layers[0][0]], lg.reversed_edges.len });
}

test "Key.less orders by exact barycenter fraction, then back-edge bias, then original position" {
    defer @import("../../kit_test.zig").reset();
    const K = crossing.Key;
    const back_1: K = .{ .v = 20, .sum = 1, .count = 1, .back = true, .prev = 0 };
    const key = struct {
        fn f(v: u32, sum: u64, count: u64, prev: u32) K {
            return .{ .v = v, .sum = sum, .count = count, .back = false, .prev = prev };
        }
    }.f;
    for ([_]struct { K, K, bool }{
        .{ key(3, 4, 3, 0), key(2, 6, 4, 3), true },
        .{ key(2, 6, 4, 3), key(1, 3, 2, 7), true },
        .{ key(1, 3, 2, 7), key(2, 6, 4, 3), false },
        .{ key(21, 1, 1, 1), back_1, true },
        .{ back_1, key(21, 1, 1, 1), false },
        .{ back_1, key(30, 2, 1, 0), true },
        .{ key(11, 1, 1, 0), key(12, 1, 1, 1), true },
        .{ key(12, 1, 1, 1), key(11, 1, 1, 0), false },
    }) |r| try eq(r[2], K.less({}, r[0], r[1]));
}

test "two-layer X pattern reduces from 1 to 0; best-of rollback never increases crossings" {
    defer @import("../../kit_test.zig").reset();
    for ([_][]const u8{ "graph TD\nA\nB\nC\nD\nA-->D\nB-->C", "graph TD\nA-->E\nA-->F\nB-->D\nB-->F\nC-->D\nC-->E" }, [_]?u64{ 0, null }) |source, want| {
        var lg = try layers(source);
        const before = (try crossing.Order.init(lk.arena(), lg)).crossings(lg.layers);
        try crossing.reduceCrossings(lk.arena(), &lg);
        const after = (try crossing.Order.init(lk.arena(), lg)).crossings(lg.layers);
        try expect(after <= before);
        if (want) |w| try eq(.{ 1, w }, .{ before, after });
    }
}

test "spread centres a parent over its two children and leaves the leftmost node at x=0" {
    defer @import("../../kit_test.zig").reset();
    const lg = lk.layered(3, &.{ &.{0}, &.{ 1, 2 } }, &.{ .{ 0, 1 }, .{ 0, 2 } });
    const g = lk.geoms(&.{ .{ 0, 0, 5, 3 }, .{ 0, 0, 5, 3 }, .{ 0, 0, 5, 3 } }, &.{ 0, 1, 1 });
    try x_assign.spread(lk.arena(), none, g, lg, 2, true);
    try eq(.{ 0, 7, @divTrunc(g[1].centerX() + g[2].centerX(), 2) }, .{ @min(g[0].x, g[1].x, g[2].x), g[2].x - g[1].x, g[0].centerX() });
}

test "centerRunOnDesired's width clamp keeps a recentered row from crossing x=0" {
    defer @import("../../kit_test.zig").reset();
    var lg = lk.layered(3, &.{ &.{0}, &.{ 1, 2 } }, &.{ .{ 0, 1 }, .{ 0, 2 } });
    lg.nodes[1] = .{ .virtual = .{ .edge = 0, .index = 0 } };
    const boxes = [_][4]i32{ .{ 0, 0, 6, 3 }, .{ 0, 5, 0, 0 }, .{ 0, 5, 10, 3 } };
    const packed_only = lk.geoms(&boxes, &.{ 0, 1, 1 });
    try x_assign.sweep(lk.arena(), none, packed_only, lg, .{ .base = 2 }, .down, false);
    try expect(@min(packed_only[1].x, packed_only[2].x) + packed_only[0].centerX() - packed_only[2].centerX() < 0);
    const real = lk.geoms(&boxes, &.{ 0, 1, 1 });
    try x_assign.sweep(lk.arena(), none, real, lg, .{ .base = 2 }, .down, true);
    try expect(real[1].x >= 0 and real[2].x >= 0);
}

test "flushLeftRows' connector-stretch floor stops short of the margin instead of stretching a connector" {
    defer @import("../../kit_test.zig").reset();
    const lg = lk.layered(4, &.{ &.{0}, &.{ 1, 2 }, &.{3} }, &.{ .{ 0, 1 }, .{ 2, 3 } });
    const g = lk.geoms(&.{ .{ 0, 0, 10, 3 }, .{ 30, 5, 10, 3 }, .{ 50, 5, 10, 3 }, .{ 20, 10, 10, 3 } }, &.{ 0, 1, 1, 2 });
    pressure.flushLeftRows(none, g, lg);
    try eq(.{ 5, 25 }, .{ g[1].x, g[2].x });
}

fn cascaded(lg: sugiyama.LayeredGraph, xy: []const [2]i32) ![]@import("node_geom.zig").NodeGeom {
    const g = try lk.arena().alloc(@import("node_geom.zig").NodeGeom, xy.len);
    const layer_of = lk.layerOf(lg);
    for (g, xy, layer_of) |*o, p, l| o.* = .{ .x = p[0], .y = p[1], .w = 2, .h = 1, .layer = l };
    _ = try decascade.deCascade(lk.arena(), g, lg);
    return g;
}

test "deCascade anchors on the most-drifted rail, its head climb stops exactly at a multi-node fork layer, and its rail walk stops at a branch" {
    defer @import("../../kit_test.zig").reset();
    const most = try cascaded(lk.layered(8, &.{ &.{ 0, 1 }, &.{2}, &.{3}, &.{ 4, 5 }, &.{6}, &.{7} }, &.{ .{ 0, 2 }, .{ 2, 3 }, .{ 4, 6 }, .{ 6, 7 } }), &.{ .{ 0, 0 }, .{ 6, 0 }, .{ 6, 2 }, .{ 6, 4 }, .{ 0, 6 }, .{ 30, 6 }, .{ 30, 8 }, .{ 30, 10 } });
    try eq(.{ 0, 0, 6, 6 }, .{ most[6].x, most[7].x, most[2].x, most[3].x });
    const fork = try cascaded(lk.layered(5, &.{ &.{0}, &.{ 1, 2 }, &.{3}, &.{4} }, &.{ .{ 0, 1 }, .{ 1, 3 }, .{ 3, 4 } }), &.{ .{ 0, 0 }, .{ 6, 2 }, .{ 20, 2 }, .{ 6, 4 }, .{ 6, 6 } });
    try eq(.{ 0, 0, 6, 20, 0 }, .{ fork[3].x, fork[4].x, fork[1].x, fork[2].x, fork[0].x });
    const branch = try cascaded(lk.layered(6, &.{ &.{ 0, 1 }, &.{2}, &.{ 3, 4 }, &.{5} }, &.{ .{ 0, 2 }, .{ 2, 3 }, .{ 3, 5 } }), &.{ .{ 0, 0 }, .{ 20, 0 }, .{ 6, 2 }, .{ 6, 4 }, .{ 15, 4 }, .{ 6, 6 } });
    try eq(.{ 6, 6, 6 }, .{ branch[2].x, branch[3].x, branch[5].x });
}

test "reflowWideRanks: a row exactly at the compact_floor boundary compacts to one row; one unit past it stacks into a grid" {
    defer @import("../../kit_test.zig").reset();
    const lg = lk.layered(6, &.{ &.{ 0, 1, 2 }, &.{ 3, 4, 5 } }, &.{ .{ 0, 3 }, .{ 1, 4 }, .{ 2, 5 } });
    for ([_]i32{ 22, 23 }) |w| {
        const g = lk.geoms(&.{ .{ 0, 0, 22, 3 }, .{ 300, 0, 22, 3 }, .{ 600, 0, w, 3 }, .{ 0, 100, 6, 3 }, .{ 30, 100, 6, 3 }, .{ 60, 100, 6, 3 } }, &.{ 0, 0, 0, 1, 1, 1 });
        rank_grid.reflowWideRanks(lg, g, 80, 2, 1);
        try eq(w == 22, g[0].y == g[1].y and g[0].y == g[2].y);
    }
}

test "packComponents: packed components sit COMPONENT_GAP apart, tie on ascending root, ignore virtual geometry, and leave one component alone" {
    defer @import("../../kit_test.zig").reset();
    const a = lk.arena();
    var lg = lk.layered(5, &.{}, &.{});
    lg.nodes[2] = .{ .virtual = .{ .edge = 0, .index = 0 } };
    const wide = lk.geoms(&.{ .{ 0, 0, 10, 1 }, .{ 5, 0, 5, 1 }, .{ 1000, 0, 900, 1 }, .{ 20, 0, 5, 1 }, .{ 25, 0, 5, 1 } }, &.{});
    try components.packComponents(a, kit.mkGraph(.TD, &.{}, &.{kit.mkEdge(0, 0, 1)}), wide, lg);
    try eq(.{ 0, 14, 1000 }, .{ wide[0].x, wide[3].x, wide[2].x });
    lg = lk.layered(5, &.{}, &.{});
    lg.nodes[0] = .{ .virtual = .{ .edge = 1, .index = 0 } };
    const tie = lk.geoms(&.{ .{ 0, 0, 1, 1 }, .{ 0, 0, 6, 1 }, .{ 3, 0, 3, 1 }, .{ 0, 0, 4, 1 }, .{ 2, 0, 2, 1 } }, &.{});
    try components.packComponents(a, kit.mkGraph(.TD, &.{}, &.{ kit.mkEdge(0, 1, 2), kit.mkEdge(1, 3, 4) }), tie, lg);
    try eq(.{ 0, 8 }, .{ tie[3].x, tie[1].x });
    const apart = lk.geoms(&.{ .{ 0, 0, 6, 1 }, .{ 50, 0, 8, 1 }, .{ 200, 0, 4, 1 } }, &.{});
    try components.packComponents(a, none, apart, lk.layered(3, &.{}, &.{}));
    try eq(.{ apart[0].right() + components.COMPONENT_GAP, apart[1].right() + components.COMPONENT_GAP }, .{ apart[1].x, apart[2].x });
    const chain = lk.geoms(&.{ .{ 3, 1, 6, 3 }, .{ 13, 6, 6, 3 }, .{ 23, 11, 6, 3 } }, &.{});
    try components.packComponents(a, try kit.graph("graph TD\nA-->B\nB-->C"), chain, lk.layered(3, &.{}, &.{}));
    try eq(.{ 3, 13, 23 }, .{ chain[0].x, chain[1].x, chain[2].x });
}

test "a box is as wide as its widest line plus padding and outline, never under its shape's minimum" {
    defer @import("../../kit_test.zig").reset();
    try eq(sizing.Dims{ .w = 7, .h = 3 }, sizing.dimsFromLines(&.{"abc"}, .rect, 1));
    try eq(sizing.Dims{ .w = 9, .h = 4 }, sizing.dimsFromLines(&.{ "abcde", "x" }, .rect, 1));
    try eq(sizing.Dims{ .w = 5, .h = 3 }, sizing.dimsFromLines(&.{}, .circle, 1));
    try eq(sizing.Dims{ .w = 3, .h = 3 }, sizing.dimsFromLines(&.{}, .rect, 0));
    try eq(2, (try sizing.labelLines(lk.arena(), "a\nb", null)).len);
    try eq(sizing.Dims{ .w = 13, .h = 8 }, sizing.fixedSize(&.{.{ .node = 3, .w = 13, .h = 8 }}, 3).?);
}

test "computeBbox: a detour point at the diagram's extreme corner extends the exclusive bbox by exactly +1 and the drawing moves to the origin" {
    defer @import("../../kit_test.zig").reset();
    const b = lk.boxes(&.{.{ 0, 0, 5, 3 }});
    var edges = [_]sk.EdgePath{kit.makeEdge(0, lk.pts(&.{ .{ 4, 1 }, .{ 8, 1 }, .{ 8, -3 }, .{ 2, -3 }, .{ 2, 0 } }), .{ .to = 0 })};
    var polys = [_][]sk.Point{@constCast(edges[0].polyline)};
    try eq(lk.rect(.{ 0, 0, 9, 6 }), bbox.computeBbox(b, &edges, &.{}, &polys, &.{}, &.{}, false, 80));
    try eq(.{ 3, lk.pt(8, 0) }, .{ b[0].rect.y, polys[0][2] });
}

test "inter-layer gap is 2 rows for TD but 4 columns for LR; BT mirrors canonical TD layout" {
    defer @import("../../kit_test.zig").reset();
    for ([_]sg.Direction{ .TD, .LR, .BT }) |dir| {
        var g = try kit.graph("graph TD\nA-->B");
        g.direction = dir;
        const s = try coords.layout(lk.arena(), g, .{});
        const a = lk.placed(s, g, "A").rect;
        const b = lk.placed(s, g, "B").rect;
        try eq(dir, s.direction);
        switch (dir) {
            .TD => try eq(2, b.y - a.bottom()),
            .LR => try eq(.{ 4, a.y }, .{ b.x - a.right(), b.y }),
            else => try expect(a.y > b.y),
        }
    }
}

test "drift compaction fires on natural TD but is suppressed by is_direction_rotated" {
    defer @import("../../kit_test.zig").reset();
    const g = try kit.graph("graph TD\nA-->B[BBBBBBBBBBBBBBBBBBBB]\nA-->C\nB-->D\nC-->D");
    for ([_]bool{ false, true }) |rotated| {
        const s = try coords.layout(lk.arena(), g, .{ .is_direction_rotated = rotated });
        const mean = @divTrunc(lk.placed(s, g, "B").rect.center().x + lk.placed(s, g, "C").rect.center().x, 2);
        try eq(!rotated, mean == lk.placed(s, g, "A").rect.center().x);
    }
}

test "heights: a layer is as tall as its tallest node, virtual nodes included; assignY adds to the y a node already has" {
    defer @import("../../kit_test.zig").reset();
    const lg = lk.layered(3, &.{ &.{ 0, 1 }, &.{2} }, &.{});
    const g = lk.geoms(&.{ .{ 0, 1, 1, 3 }, .{ 0, 1, 1, 5 }, .{ 0, 1, 1, 2 } }, &.{ 0, 0, 1 });
    const h = try coords.heights(lk.arena(), lg, g);
    try std.testing.expectEqualSlices(u32, &.{ 5, 2 }, h);
    coords.assignY(g, lg.layers, h, &.{2});
    try eq(.{ 1, 1, 8 }, .{ g[0].y, g[1].y, g[2].y });
    coords.assignY(g, lg.layers, h, &.{2});
    try eq(.{ 1, 15 }, .{ g[0].y, g[2].y });
}

test "vertical mirror flips y geometry and ports; a rotated layout swaps the axes of every box" {
    defer @import("../../kit_test.zig").reset();
    var s = kit.emptySketch(10, 10, .TD);
    s.nodes = lk.boxes(&.{.{ 0, 0, 5, 3 }});
    s.edges = &.{kit.makeEdge(0, lk.pts(&.{ .{ 2, 2 }, .{ 2, 6 } }), .{ .to = 0, .sides = .{ .south, .north } })};
    const m = try mirror.vertical(lk.arena(), s, .BT);
    try eq(.{ sk.Direction.BT, 7, lk.pt(2, 7), sk.Dir4.north, sk.Dir4.south }, .{ m.direction, m.nodes[0].rect.y, m.edges[0].polyline[0], m.edges[0].port_from.side, m.edges[0].port_to.side });
    const g = lk.geoms(&.{.{ 1, 2, 3, 4 }}, &.{});
    mirror.applyDirection(g, .LR);
    try eq(.{ 2, 1, 4, 3 }, .{ g[0].x, g[0].y, g[0].w, g[0].h });
}

test "assign colours spans greedily: disjoint spans share a lane at the max base, overlapping ones stack outward" {
    defer @import("../../kit_test.zig").reset();
    const Row = struct { claims: []const lanes.LaneClaim, lane_of: []const u32, pos: []const i32 };
    for ([_]Row{
        .{ .claims = &.{ .{ .lo = 0, .hi = 1, .base = 5 }, .{ .lo = 2, .hi = 3, .base = 6 }, .{ .lo = 4, .hi = 5, .base = 4 } }, .lane_of = &.{ 0, 0, 0 }, .pos = &.{ 6, 6, 6 } },
        .{ .claims = &.{ .{ .lo = 0, .hi = 4, .base = 5 }, .{ .lo = 1, .hi = 3, .base = 5 }, .{ .lo = 2, .hi = 2, .base = 5 } }, .lane_of = &.{ 0, 1, 2 }, .pos = &.{ 5, 6, 7 } },
        .{ .claims = &.{ .{ .lo = 0, .hi = 1, .base = 5 }, .{ .lo = 2, .hi = 3, .base = 7 }, .{ .lo = 1, .hi = 2, .base = 6 }, .{ .lo = 4, .hi = 5, .base = 7 } }, .lane_of = &.{ 0, 0, 1, 0 }, .pos = &.{ 7, 7, 8, 7 } },
    }) |row| {
        const asg = try lanes.assign(lk.arena(), row.claims, 1);
        try std.testing.expectEqualSlices(u32, row.lane_of, asg.lane_of);
        for (row.pos, 0..) |want, i| try eq(want, asg.posOf(i));
    }
}

test "clearRunBase parks a run just past its endpoints, or past a blocking rect, on either axis" {
    defer @import("../../kit_test.zig").reset();
    try eq(6, lanes.clearRunBase(false, lk.boxes(&.{ .{ 0, 0, 5, 3 }, .{ 0, 10, 5, 3 } }), 0, 1, 1).?);
    try eq(12, lanes.clearRunBase(false, lk.boxes(&.{ .{ 0, 0, 5, 3 }, .{ 0, 10, 5, 3 }, .{ 6, 5, 5, 3 } }), 0, 1, 1).?);
    try eq(12, lanes.clearRunBase(true, lk.boxes(&.{ .{ 0, 0, 3, 5 }, .{ 10, 0, 3, 5 }, .{ 5, 6, 3, 5 } }), 0, 1, 1).?);
}

test "allocateBackEdgeRails: span-ascending sort shares the innermost rail between disjoint short loops" {
    defer @import("../../kit_test.zig").reset();
    const g = try kit.graph("graph TD\nn0-->n1\nn1-->n2\nn2-->n3\nn3-->n4\nn4-->n5\nn5-->n6\nn6-->n7\nn7-->n0\nn2-->n1\nn6-->n5");
    const lg = try sugiyama.assignLayers(lk.arena(), g);
    try eq(8, lg.layers.len);
    var boxes: [8][4]i32 = undefined;
    for (&boxes, 0..) |*b, i| b.* = .{ 0, @intCast(i * 4), 3, 3 };
    const rails = try back_edges.allocateBackEdgeRails(lk.arena(), g, lg, lk.geoms(&boxes, &.{ 0, 1, 2, 3, 4, 5, 6, 7 }), lk.boxes(&boxes));
    try eq(back_edges.findRail(rails, 8), back_edges.findRail(rails, 9));
    try expect(back_edges.findRail(rails, 7) > back_edges.findRail(rails, 8));
}

test "an unshared back edge that hops past a box beside its end still enters its end across the face" {
    defer @import("../../kit_test.zig").reset();
    const b = lk.boxes(&.{ .{ 0, 13, 14, 3 }, .{ 5, 19, 5, 3 }, .{ 16, 13, 5, 3 } });
    const poly = try back_edges.backEdgePolylineAt(lk.arena(), .TD, b[1], b[0], lk.port(1, .east, 1), lk.port(0, .east, 1), 22, b, false, .plain);
    const last = poly[poly.len - 1];
    const before = poly[poly.len - 2];
    try eq(.{ 14, before.y }, .{ last.x, last.y });
    try expect(before.x > last.x);
}
