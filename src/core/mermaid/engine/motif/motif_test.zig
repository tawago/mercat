const std = @import("std");
const kit = @import("../../kit_test.zig");
const sg = @import("../sem_graph.zig");
const motif = @import("../motif.zig");
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const mkEdge = kit.mkEdge;

fn plain(comptime n: u32) [n]sg.Node {
    var out: [n]sg.Node = undefined;
    for (&out, 0..) |*node, i| node.* = kit.mkNode(@intCast(i), "n");
    return out;
}

fn clustered(nodes: []sg.Node, edges: []const sg.Edge, id: sg.ClusterId, members: []const sg.NodeId) sg.SemGraph {
    var g = kit.mkGraph(.TD, nodes, edges);
    for (members) |m| nodes[m].cluster = id;
    g.clusters = kit.arena().dupe(sg.Cluster, &.{.{ .id = id, .raw_id = "M", .label = "M", .parent = null, .members = members, .sub_clusters = &.{} }}) catch unreachable;
    return g;
}

const two_runs = [_]sg.Edge{ mkEdge(0, 0, 1), mkEdge(1, 1, 2), mkEdge(2, 0, 3), mkEdge(3, 3, 4) };

test "non-parallel shapes, a run cut by a cluster border and a left-right graph pack nothing" {
    defer @import("../../kit_test.zig").reset();
    var four = plain(4);
    var five = plain(5);
    var lone = [2][1]sg.Node{ plain(1), plain(1) };
    var three = [2][3]sg.Node{ plain(3), plain(3) };
    const graphs = [_]sg.SemGraph{
        kit.mkGraph(.TD, &four, &.{ mkEdge(0, 0, 1), mkEdge(1, 1, 2), mkEdge(2, 2, 3) }),
        kit.mkGraph(.TD, &four, &.{ mkEdge(0, 0, 1), mkEdge(1, 0, 2), mkEdge(2, 0, 3) }),
        kit.mkGraph(.TD, &four, &.{ mkEdge(0, 0, 1), mkEdge(1, 0, 2), mkEdge(2, 1, 3), mkEdge(3, 2, 3) }),
        kit.mkGraph(.TD, &lone[0], &.{}),
        clustered(&lone[1], &.{}, 0, &.{0}),
        clustered(&three[0], &.{ mkEdge(0, 0, 1), mkEdge(1, 1, 2) }, 0, &.{ 1, 2 }),
        clustered(&three[1], &.{ mkEdge(0, 2, 0), mkEdge(1, 2, 1) }, 0, &.{2}),
        kit.mkGraph(.LR, &five, &two_runs),
    };
    for (graphs) |g| try expectEqual(@as(?sg.SemGraph, null), try motif.pack(kit.arena(), g));
}

test "microservices-shaped scope: merge node hoisted, pairs fuse into parallel" {
    defer @import("../../kit_test.zig").reset();
    var nodes = plain(8);
    const found = try motif.branches(kit.arena(), kit.mkGraph(.TD, &nodes, &.{ mkEdge(0, 0, 1), mkEdge(1, 2, 3), mkEdge(2, 4, 5), mkEdge(3, 6, 7), mkEdge(4, 2, 6), mkEdge(5, 4, 6) }));
    try expectEqual(@as(usize, 4), found.len);
    for (found) |b| try expectEqual(@as(usize, 2), b.nodes.len);
}

test "no node sits in two branches and no branch spans a cluster border, on a random-ish 15-node graph" {
    defer @import("../../kit_test.zig").reset();
    var nodes = plain(15);
    const edges = [_]sg.Edge{
        mkEdge(0, 0, 1),   mkEdge(1, 1, 2),   mkEdge(2, 2, 3),   mkEdge(3, 3, 4),    mkEdge(4, 3, 5),
        mkEdge(5, 3, 6),   mkEdge(6, 6, 7),   mkEdge(7, 7, 6),   mkEdge(8, 5, 8),    mkEdge(9, 8, 9),
        mkEdge(10, 9, 10), mkEdge(11, 4, 11), mkEdge(12, 5, 11), mkEdge(13, 12, 13), mkEdge(14, 11, 11),
    };
    const g = clustered(&nodes, &edges, 0, &.{ 8, 9 });
    var owners: [15]u32 = @splat(0);
    for (try motif.branches(kit.arena(), g)) |b| for (b.nodes) |n| {
        owners[n] += 1;
        try expectEqual(b.parent, g.clusterOf(n));
    };
    for (owners) |n| try expect(n <= 1);
}

test "parallel TD graph: one synthetic cluster per branch, members reassigned" {
    defer @import("../../kit_test.zig").reset();
    var nodes = plain(5);
    const g = kit.mkGraph(.TD, &nodes, &two_runs);
    const packed_g = (try motif.pack(kit.arena(), g)).?;
    try expectEqual(@as(usize, 2), packed_g.clusters.len);
    for (packed_g.clusters) |c| {
        try expect(c.synthetic and c.members.len == 2 and c.parent == null and c.label.len == 0);
        for (c.members) |m| try expectEqual(@as(?sg.ClusterId, c.id), packed_g.nodes[m].cluster);
    }
    try expectEqual(@as(?sg.ClusterId, null), packed_g.nodes[0].cluster);
    try expectEqual(@as(?sg.ClusterId, null), g.nodes[1].cluster);
}

test "parallel nested in a real cluster: parent wiring correct (microservices shape)" {
    defer @import("../../kit_test.zig").reset();
    var nodes = plain(5);
    const packed_g = (try motif.pack(kit.arena(), clustered(&nodes, &two_runs, 7, &.{ 1, 2, 3, 4 }))).?;
    try expectEqual(@as(usize, 3), packed_g.clusters.len);
    const m = packed_g.clusters[0];
    try expect(!m.synthetic and m.members.len == 0 and m.sub_clusters.len == 2);
    for (packed_g.clusters[1..]) |c| try expect(c.synthetic and c.parent.? == 7 and c.members.len == 2);
}
