const std = @import("std");
const sg = @import("../sem_graph.zig");
const sugiyama = @import("sugiyama.zig");

const assignLayers = sugiyama.assignLayers;
const testing = std.testing;

fn mkNode(id: sg.NodeId, raw: []const u8) sg.Node {
    return .{
        .id = id,
        .raw_id = raw,
        .label = raw,
        .shape = .rect,
        .classes = &.{},
        .cluster = null,
    };
}

fn mkEdge(id: sg.EdgeId, from: sg.NodeId, to: sg.NodeId) sg.Edge {
    return .{
        .id = id,
        .from = from,
        .to = to,
        .kind = .solid,
        .arrow_from = .none,
        .arrow_to = .filled,
        .label = null,
    };
}

test "diamond" {
    const nodes = [_]sg.Node{
        mkNode(0, "A"), mkNode(1, "B"), mkNode(2, "C"), mkNode(3, "D"),
    };
    const edges = [_]sg.Edge{
        mkEdge(0, 0, 1),
        mkEdge(1, 0, 2),
        mkEdge(2, 1, 3),
        mkEdge(3, 2, 3),
    };
    const g = sg.SemGraph{
        .direction = .TD,
        .nodes = &nodes,
        .edges = &edges,
        .clusters = &.{},
        .classes = &.{},
        .arena = null,
    };
    var lg = try assignLayers(testing.allocator, g);
    defer lg.deinit(testing.allocator);

    try testing.expectEqual(@as(usize, 3), lg.layers.len);
    try testing.expectEqual(@as(usize, 1), lg.layers[0].len);
    try testing.expectEqual(@as(usize, 2), lg.layers[1].len);
    try testing.expectEqual(@as(usize, 1), lg.layers[2].len);
    try testing.expectEqual(@as(usize, 0), lg.reversed_edges.len);
}

test "cycle removed" {
    const nodes = [_]sg.Node{ mkNode(0, "A"), mkNode(1, "B") };
    const edges = [_]sg.Edge{ mkEdge(0, 0, 1), mkEdge(1, 1, 0) };
    const g = sg.SemGraph{
        .direction = .TD,
        .nodes = &nodes,
        .edges = &edges,
        .clusters = &.{},
        .classes = &.{},
        .arena = null,
    };
    var lg = try assignLayers(testing.allocator, g);
    defer lg.deinit(testing.allocator);

    try testing.expectEqual(@as(usize, 1), lg.reversed_edges.len);
    try testing.expectEqual(@as(usize, 2), lg.layers.len);
    for (lg.nodes) |n| try testing.expect(n == .real);
}

test "a long edge inserts one virtual per skipped layer, so every layered edge spans one layer" {
    const nodes = [_]sg.Node{
        mkNode(0, "A"), mkNode(1, "B"), mkNode(2, "C"), mkNode(3, "D"),
    };
    // A->D skips one layer in the first graph and two in the second.
    const graphs = [_][4]sg.Edge{
        .{ mkEdge(0, 0, 1), mkEdge(1, 0, 2), mkEdge(2, 2, 3), mkEdge(3, 0, 3) },
        .{ mkEdge(0, 0, 1), mkEdge(1, 1, 2), mkEdge(2, 2, 3), mkEdge(3, 0, 3) },
    };
    for (graphs, [_]usize{ 1, 2 }) |edges, want_virtuals| {
        const g = sg.SemGraph{
            .direction = .TD,
            .nodes = &nodes,
            .edges = &edges,
            .clusters = &.{},
            .classes = &.{},
            .arena = null,
        };
        var lg = try assignLayers(testing.allocator, g);
        defer lg.deinit(testing.allocator);

        try testing.expectEqual(want_virtuals + 2, lg.layers.len);
        var virtuals: usize = 0;
        for (lg.nodes) |n| switch (n) {
            .virtual => virtuals += 1,
            .real => {},
        };
        try testing.expectEqual(want_virtuals, virtuals);
        try testing.expectEqual(4 + want_virtuals, lg.nodes.len);
        for (lg.edges) |e| {
            var lf: usize = std.math.maxInt(usize);
            var lt: usize = std.math.maxInt(usize);
            for (lg.layers, 0..) |row, li| {
                for (row) |idx| {
                    if (idx == e.from) lf = li;
                    if (idx == e.to) lt = li;
                }
            }
            try testing.expect(lf != std.math.maxInt(usize));
            try testing.expect(lt == lf + 1);
        }
    }
}

test "a self-loop is excluded from the LayeredGraph" {
    const nodes = [_]sg.Node{ mkNode(0, "A"), mkNode(1, "B") };
    const edges = [_]sg.Edge{
        mkEdge(0, 0, 0),
        mkEdge(1, 0, 1),
    };
    const g = sg.SemGraph{
        .direction = .TD,
        .nodes = &nodes,
        .edges = &edges,
        .clusters = &.{},
        .classes = &.{},
        .arena = null,
    };
    var lg = try assignLayers(testing.allocator, g);
    defer lg.deinit(testing.allocator);

    try testing.expectEqual(@as(usize, 1), lg.edges.len);
    try testing.expectEqual(@as(sg.EdgeId, 1), lg.edges[0].edge);
    try testing.expectEqual(@as(usize, 2), lg.layers.len);
}

test "iterative cycle-removal DFS handles a very deep chain without stack overflow" {
    const n: usize = 20_000;
    const nodes = try testing.allocator.alloc(sg.Node, n);
    defer testing.allocator.free(nodes);
    const edges = try testing.allocator.alloc(sg.Edge, n - 1);
    defer testing.allocator.free(edges);
    for (nodes, 0..) |*node, i| node.* = mkNode(@intCast(i), "N");
    for (edges, 0..) |*edge, i| edge.* = mkEdge(@intCast(i), @intCast(i), @intCast(i + 1));

    const g = sg.SemGraph{
        .direction = .TD,
        .nodes = nodes,
        .edges = edges,
        .clusters = &.{},
        .classes = &.{},
        .arena = null,
    };
    var lg = try assignLayers(testing.allocator, g);
    defer lg.deinit(testing.allocator);

    try testing.expectEqual(n, lg.layers.len);
    for (lg.layers) |row| try testing.expectEqual(@as(usize, 1), row.len);
    try testing.expectEqual(n, lg.nodes.len);
    for (lg.nodes) |node| try testing.expect(node == .real);
    try testing.expectEqual(@as(usize, 0), lg.reversed_edges.len);
}

test "empty graph errors" {
    const g = sg.SemGraph{
        .direction = .TD,
        .nodes = &.{},
        .edges = &.{},
        .clusters = &.{},
        .classes = &.{},
        .arena = null,
    };
    try testing.expectError(error.EmptyGraph, assignLayers(testing.allocator, g));
}

test "the earlier-layer fact decides which end is laid out first; none means the source" {
    const nodes = [_]sg.Node{ mkNode(0, "A"), mkNode(1, "B") };
    for ([_]?sg.NodeId{ null, 0, 1 }, [_]sg.NodeId{ 0, 0, 1 }) |earlier, first| {
        var edges = [_]sg.Edge{mkEdge(0, 0, 1)};
        edges[0].earlier = earlier;
        const g = sg.SemGraph{ .direction = .TD, .nodes = &nodes, .edges = &edges, .clusters = &.{}, .classes = &.{}, .arena = null };
        var lg = try assignLayers(testing.allocator, g);
        defer lg.deinit(testing.allocator);
        try testing.expectEqual(@as(usize, 0), lg.reversed_edges.len);
        try testing.expectEqual(sugiyama.LayerNode{ .real = first }, lg.nodes[lg.layers[0][0]]);
    }
    var stray = [_]sg.Edge{mkEdge(0, 0, 1)};
    stray[0].earlier = 2;
    const bad = sg.SemGraph{ .direction = .TD, .nodes = &nodes, .edges = &stray, .clusters = &.{}, .classes = &.{}, .arena = null };
    try testing.expectError(error.InconsistentEdge, assignLayers(testing.allocator, bad));
}
