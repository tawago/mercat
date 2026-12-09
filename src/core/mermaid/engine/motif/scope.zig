const std = @import("std");
const kit = @import("../../kit_test.zig");
const sg = @import("../sem_graph.zig");
pub const Vert = union(enum) { node: sg.NodeId, cluster: sg.ClusterId };
pub const Scope = struct { verts: []const Vert, edges: []const [2]u32 };

pub fn build(a: std.mem.Allocator, graph: sg.SemGraph, parent: ?sg.ClusterId) error{OutOfMemory}!Scope {
    var verts: std.ArrayListUnmanaged(Vert) = .empty;
    for (graph.nodes) |n| if (n.cluster == parent) try verts.append(a, .{ .node = n.id });
    for (graph.clusters) |c| if (c.parent == parent) try verts.append(a, .{ .cluster = c.id });
    var edges: std.ArrayListUnmanaged([2]u32) = .empty;
    for (graph.edges) |e| {
        const rf = repOf(graph, verts.items, parent, e.from) orelse continue;
        const rt = repOf(graph, verts.items, parent, e.to) orelse continue;
        const seen = for (edges.items) |x| {
            if (x[0] == rf and x[1] == rt) break true;
        } else false;
        if (rf != rt and !seen) try edges.append(a, .{ rf, rt });
    }
    return .{ .verts = verts.items, .edges = edges.items };
}

fn repOf(graph: sg.SemGraph, verts: []const Vert, parent: ?sg.ClusterId, id: sg.NodeId) ?u32 {
    var want: Vert = .{ .node = id };
    var holder = graph.clusterOf(id);
    while (holder != parent) {
        const cid = holder orelse return null;
        const c = for (graph.clusters) |c| {
            if (c.id == cid) break c;
        } else return null;
        want = .{ .cluster = c.id };
        holder = c.parent;
    }
    for (verts, 0..) |v, i| if (std.meta.eql(v, want)) return @intCast(i);
    return null;
}

test "vertex order: direct members then child clusters, both in graph order" {
    defer @import("../../kit_test.zig").reset();
    const nodes = [_]sg.Node{ kit.mkNode(0, "A"), kit.mkNodeIn(1, "M1", 7), kit.mkNode(2, "B"), kit.mkNodeIn(3, "M2", 7), kit.mkNodeIn(4, "N1", 3) };
    var g = kit.mkGraph(.TD, &nodes, &.{});
    g.clusters = &.{
        .{ .id = 3, .raw_id = "c3", .label = "C3", .parent = 7, .members = &.{4}, .sub_clusters = &.{} },
        .{ .id = 99, .raw_id = "c99", .label = "C99", .parent = null, .members = &.{}, .sub_clusters = &.{} },
        .{ .id = 7, .raw_id = "c7", .label = "C7", .parent = null, .members = &.{ 1, 3 }, .sub_clusters = &.{3} },
    };
    try std.testing.expectEqualDeep(@as([]const Vert, &.{ .{ .node = 0 }, .{ .node = 2 }, .{ .cluster = 99 }, .{ .cluster = 7 } }), (try build(kit.arena(), g, null)).verts);
    try std.testing.expectEqualDeep(@as([]const Vert, &.{ .{ .node = 1 }, .{ .node = 3 }, .{ .cluster = 3 } }), (try build(kit.arena(), g, 7)).verts);
}
