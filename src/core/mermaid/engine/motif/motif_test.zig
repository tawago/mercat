const std = @import("std");
const kit = @import("../../kit_test.zig");
const sg = @import("../sem_graph.zig");
const motif = @import("../motif.zig");
const pack = @import("pack.zig");

fn graphOf(nodes: []const sg.Node, edges: []const sg.Edge, clusters: []const sg.Cluster) sg.SemGraph {
    return .{
        .direction = .TD,
        .nodes = nodes,
        .edges = edges,
        .clusters = clusters,
        .classes = &.{},
        .arena = null,
    };
}

fn findKind(tree: motif.MotifTree, kind: motif.MotifKind) ?motif.Motif {
    for (tree.motifs) |m| {
        if (m.kind == kind) return m;
    }
    return null;
}

fn countKind(tree: motif.MotifTree, kind: motif.MotifKind) usize {
    var n: usize = 0;
    for (tree.motifs) |m| {
        if (m.kind == kind) n += 1;
    }
    return n;
}

fn expectPartition(tree: motif.MotifTree, graph: sg.SemGraph) !void {
    for (graph.nodes) |n| {
        var owners: usize = 0;
        for (tree.motifs) |m| {
            for (m.members) |mid| {
                if (mid == n.id) owners += 1;
            }
        }
        try std.testing.expectEqual(@as(usize, 1), owners);
    }
}

test "non-parallel shapes decompose to a partition with no parallel motif, and pack declines" {
    const a = kit.arena();

    const four = [_]sg.Node{ kit.mkNodeIn(0, "n", null), kit.mkNodeIn(1, "n", null), kit.mkNodeIn(2, "n", null), kit.mkNodeIn(3, "n", null) };
    const lone_members = [_]sg.NodeId{0};
    const lone_cluster = [_]sg.Cluster{.{
        .id = 0,
        .raw_id = "c",
        .label = "C",
        .parent = null,
        .members = &lone_members,
        .sub_clusters = &.{},
    }};
    const graphs = [_]sg.SemGraph{
        graphOf(&four, &.{ kit.mkEdge(0, 0, 1), kit.mkEdge(1, 1, 2), kit.mkEdge(2, 2, 3) }, &.{}),
        graphOf(&four, &.{ kit.mkEdge(0, 0, 1), kit.mkEdge(1, 0, 2), kit.mkEdge(2, 0, 3) }, &.{}),
        graphOf(&four, &.{ kit.mkEdge(0, 0, 1), kit.mkEdge(1, 0, 2), kit.mkEdge(2, 1, 3), kit.mkEdge(3, 2, 3) }, &.{}),
        graphOf(&.{kit.mkNodeIn(0, "n", null)}, &.{}, &.{}),
        graphOf(&.{kit.mkNodeIn(0, "n", 0)}, &.{}, &lone_cluster),
    };
    for (graphs) |g| {
        const tree = try motif.decompose(a, g);
        try expectPartition(tree, g);
        try std.testing.expectEqual(@as(usize, 0), countKind(tree, .parallel));
        try std.testing.expectEqual(@as(?sg.SemGraph, null), try pack.transform(a, g, tree));
    }
}

test "cluster cuts the tree: no motif spans the border" {
    const a = kit.arena();

    const nodes = [_]sg.Node{ kit.mkNodeIn(0, "n", null), kit.mkNodeIn(1, "n", 0), kit.mkNodeIn(2, "n", 0) };
    const edges = [_]sg.Edge{ kit.mkEdge(0, 0, 1), kit.mkEdge(1, 1, 2) };
    const members = [_]sg.NodeId{ 1, 2 };
    const clusters = [_]sg.Cluster{.{
        .id = 0,
        .raw_id = "c",
        .label = "C",
        .parent = null,
        .members = &members,
        .sub_clusters = &.{},
    }};
    const g = graphOf(&nodes, &edges, &clusters);

    const tree = try motif.decompose(a, g);
    const cm = findKind(tree, .cluster) orelse return error.NoClusterMotif;
    try std.testing.expectEqual(@as(?sg.ClusterId, 0), cm.cluster_id);
    try std.testing.expectEqual(@as(usize, 0), cm.members.len);
    for (tree.motifs) |m| {
        var inside = false;
        var outside = false;
        for (m.members) |mid| {
            if (mid == 0) outside = true else inside = true;
        }
        try std.testing.expect(!(inside and outside));
    }
    try expectPartition(tree, g);
}

test "microservices-shaped scope: merge node hoisted, pairs fuse into parallel" {
    const a = kit.arena();

    const nodes = [_]sg.Node{
        kit.mkNodeIn(0, "n", null), kit.mkNodeIn(1, "n", null), kit.mkNodeIn(2, "n", null), kit.mkNodeIn(3, "n", null),
        kit.mkNodeIn(4, "n", null), kit.mkNodeIn(5, "n", null), kit.mkNodeIn(6, "n", null), kit.mkNodeIn(7, "n", null),
    };
    const edges = [_]sg.Edge{
        kit.mkEdge(0, 0, 1), kit.mkEdge(1, 2, 3), kit.mkEdge(2, 4, 5), kit.mkEdge(3, 6, 7),
        kit.mkEdge(4, 2, 6), kit.mkEdge(5, 4, 6),
    };
    const g = graphOf(&nodes, &edges, &.{});

    const tree = try motif.decompose(a, g);
    const par = findKind(tree, .parallel) orelse return error.NoParallelMotif;
    try std.testing.expectEqual(@as(usize, 8), par.members.len);
    try std.testing.expectEqual(@as(usize, 1), tree.roots.len);
    try expectPartition(tree, g);
}

test "partition invariant on a random-ish 15-node graph" {
    const a = kit.arena();

    const nodes = [_]sg.Node{
        kit.mkNodeIn(0, "n", null),  kit.mkNodeIn(1, "n", null),  kit.mkNodeIn(2, "n", null),  kit.mkNodeIn(3, "n", null),
        kit.mkNodeIn(4, "n", null),  kit.mkNodeIn(5, "n", null),  kit.mkNodeIn(6, "n", null),  kit.mkNodeIn(7, "n", null),
        kit.mkNodeIn(8, "n", 0),     kit.mkNodeIn(9, "n", 0),     kit.mkNodeIn(10, "n", null), kit.mkNodeIn(11, "n", null),
        kit.mkNodeIn(12, "n", null), kit.mkNodeIn(13, "n", null), kit.mkNodeIn(14, "n", null),
    };
    const edges = [_]sg.Edge{
        kit.mkEdge(0, 0, 1),   kit.mkEdge(1, 1, 2),    kit.mkEdge(2, 2, 3),
        kit.mkEdge(3, 3, 4),   kit.mkEdge(4, 3, 5),    kit.mkEdge(5, 3, 6),
        kit.mkEdge(6, 6, 7),   kit.mkEdge(7, 7, 6),    kit.mkEdge(8, 5, 8),
        kit.mkEdge(9, 8, 9),   kit.mkEdge(10, 9, 10),  kit.mkEdge(11, 4, 11),
        kit.mkEdge(12, 5, 11), kit.mkEdge(13, 12, 13), kit.mkEdge(14, 11, 11),
    };
    const members = [_]sg.NodeId{ 8, 9 };
    const clusters = [_]sg.Cluster{.{
        .id = 0,
        .raw_id = "c",
        .label = "C",
        .parent = null,
        .members = &members,
        .sub_clusters = &.{},
    }};
    const g = graphOf(&nodes, &edges, &clusters);

    const tree = try motif.decompose(a, g);
    try expectPartition(tree, g);
}

test "branching cluster vertex wraps in prime; the cluster motif stays pure" {
    const a = kit.arena();

    const nodes = [_]sg.Node{ kit.mkNodeIn(0, "n", null), kit.mkNodeIn(1, "n", null), kit.mkNodeIn(2, "n", 0) };
    const edges = [_]sg.Edge{ kit.mkEdge(0, 2, 0), kit.mkEdge(1, 2, 1) };
    const members = [_]sg.NodeId{2};
    const clusters = [_]sg.Cluster{.{
        .id = 0,
        .raw_id = "c",
        .label = "C",
        .parent = null,
        .members = &members,
        .sub_clusters = &.{},
    }};
    const g = graphOf(&nodes, &edges, &clusters);

    const tree = try motif.decompose(a, g);
    try std.testing.expectEqual(@as(usize, 1), tree.roots.len);
    const root = tree.motifs[tree.roots[0]];
    try std.testing.expectEqual(motif.MotifKind.prime, root.kind);
    var found_cluster = false;
    for (root.children) |ci| {
        const c = tree.motifs[ci];
        if (c.kind != .cluster) continue;
        found_cluster = true;
        try std.testing.expectEqual(@as(?sg.ClusterId, 0), c.cluster_id);
        try std.testing.expectEqual(@as(usize, 0), c.members.len);
    }
    try std.testing.expect(found_cluster);
    try expectPartition(tree, g);
}
