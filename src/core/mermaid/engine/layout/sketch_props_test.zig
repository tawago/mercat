const std = @import("std");
const kit = @import("../../kit_test.zig");
const lk = @import("kit_test.zig");
const coords = @import("../layout.zig");
const validate = @import("validate.zig");
const sg = @import("../sem_graph.zig");

fn genGraph(a: std.mem.Allocator, rng: std.Random, diamond: bool) !sg.SemGraph {
    var edges: std.ArrayList(sg.Edge) = .empty;
    const n: u32 = if (diamond) 2 + rng.intRangeAtMost(u32, 2, 4) else rng.intRangeAtMost(u32, 2, 10);
    if (diamond) {
        for (1..n - 1) |i| {
            try edges.append(a, kit.mkEdge(@intCast(edges.items.len), 0, @intCast(i)));
            try edges.append(a, kit.mkEdge(@intCast(edges.items.len), @intCast(i), n - 1));
        }
    } else {
        for (0..n - 1) |k| try edges.append(a, kit.mkEdge(@intCast(edges.items.len), @intCast(k), @intCast(k + 1)));
        const max_edges = (n * 3) / 2 + 1;
        var attempts: u32 = 0;
        while (attempts < max_edges and edges.items.len < max_edges) : (attempts += 1) {
            const u = rng.uintLessThan(u32, n);
            const v = rng.uintLessThan(u32, n);
            if (u >= v or v == u + 1) continue;
            try edges.append(a, kit.mkEdge(@intCast(edges.items.len), u, v));
        }
    }
    const nodes = try a.alloc(sg.Node, n);
    for (nodes, 0..) |*node, i| node.* = kit.mkNode(@intCast(i), try std.fmt.allocPrint(a, "N{d}", .{i}));
    return kit.mkGraph(.TD, nodes, edges.items);
}

test "random diamonds and small DAGs lay out without validator violations" {
    defer @import("../../kit_test.zig").reset();
    var prng = std.Random.DefaultPrng.init(0xC0FFEE);
    for ([_]bool{ true, false }) |diamond| for (0..64) |_| {
        const s = try coords.layout(lk.arena(), try genGraph(lk.arena(), prng.random(), diamond), .{});
        for (s.edges) |e| try lk.expect(e.routed());
        try lk.eq(0, validate.interiorCrossings(s));
    };
}

test "a run through a foreign box interior is counted; a run beside the edge's own end box is not; an edge with no polyline is unrouted unless invisible" {
    defer @import("../../kit_test.zig").reset();
    var s = kit.emptySketch(25, 20, .LR);
    s.nodes = lk.boxes(&.{ .{ 0, 0, 5, 5 }, .{ 20, 0, 5, 5 }, .{ 10, 0, 5, 5 } });
    s.edges = &.{kit.makeEdge(1, lk.pts(&.{ .{ 5, 2 }, .{ 20, 2 } }), .{})};
    try lk.eq(1, validate.interiorCrossings(s));
    s.nodes = s.nodes[0..2];
    try lk.eq(0, validate.interiorCrossings(s));
    s.edges = &.{kit.makeEdge(10, lk.pts(&.{ .{ 2, 2 }, .{ 2, 20 } }), .{ .to = 99 })};
    try lk.eq(0, validate.interiorCrossings(s));
    s.edges = &.{kit.makeEdge(11, lk.pts(&.{ .{ -8, 2 }, .{ 13, 2 } }), .{ .from = 3, .to = 4 })};
    try lk.eq(1, validate.interiorCrossings(s));
    try lk.expect(!kit.makeEdge(1, &.{}, .{}).routed());
    try lk.expect(kit.makeEdge(2, &.{}, .{ .kind = .invisible }).routed());
}
