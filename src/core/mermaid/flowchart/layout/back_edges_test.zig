const std = @import("std");
const sg = @import("../sem_graph.zig");
const sketch = @import("../sketch.zig");
const sugiyama = @import("sugiyama.zig");
const back_edges = @import("back_edges.zig");
const routing = @import("routing.zig");

const testing = std.testing;
const NodeGeom = routing.NodeGeom;

test "allocateBackEdgeRails: span-ascending sort shares the innermost rail between disjoint short loops" {
    const a = testing.allocator;
    const N = 8;
    var nodes_buf: [N]sg.Node = undefined;
    for (0..N) |i| {
        nodes_buf[i] = .{
            .id = @intCast(i),
            .raw_id = "n",
            .label = "n",
            .shape = .rect,
            .classes = &.{},
            .cluster = null,
        };
    }
    var edges_buf: [7 + 3]sg.Edge = undefined;
    for (0..N - 1) |i| {
        edges_buf[i] = .{ .id = @intCast(i), .from = @intCast(i), .to = @intCast(i + 1), .kind = .solid, .arrow_from = .none, .arrow_to = .filled, .label = null };
    }
    const e_big_id: sg.EdgeId = 100;
    const e1_id: sg.EdgeId = 101;
    const e2_id: sg.EdgeId = 102;
    edges_buf[7] = .{ .id = e_big_id, .from = 7, .to = 0, .kind = .solid, .arrow_from = .none, .arrow_to = .filled, .label = null };
    edges_buf[8] = .{ .id = e1_id, .from = 2, .to = 1, .kind = .solid, .arrow_from = .none, .arrow_to = .filled, .label = null };
    edges_buf[9] = .{ .id = e2_id, .from = 6, .to = 5, .kind = .solid, .arrow_from = .none, .arrow_to = .filled, .label = null };

    const graph: sg.SemGraph = .{
        .direction = .TD,
        .nodes = &nodes_buf,
        .edges = &edges_buf,
        .clusters = &.{},
        .classes = &.{},
        .arena = null,
    };
    var lg = try sugiyama.assignLayers(a, graph);
    defer lg.deinit(a);
    try testing.expectEqual(@as(usize, N), lg.layers.len);

    var geom: [N]NodeGeom = undefined;
    var placements: [N]sketch.NodePlacement = undefined;
    for (0..N) |i| {
        const y: i32 = @intCast(i * 4);
        geom[i] = .{ .x = 0, .y = y, .w = 3, .h = 3, .layer = @intCast(i) };
        placements[i] = .{ .id = @intCast(i), .rect = .{ .x = 0, .y = y, .w = 3, .h = 3 }, .shape = .rect, .lines = &.{}, .cluster_id = null };
    }

    const rails = try back_edges.allocateBackEdgeRails(a, graph, lg, &geom, &placements);
    defer a.free(rails);

    const r_big = back_edges.findRail(rails, e_big_id);
    const r1 = back_edges.findRail(rails, e1_id);
    const r2 = back_edges.findRail(rails, e2_id);

    try testing.expectEqual(r1, r2);
    try testing.expect(r_big > r1);
}

test "an unshared back edge that hops past a box beside its end still enters its end across the face" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const dst = sketch.NodePlacement{ .id = 1, .rect = .{ .x = 0, .y = 13, .w = 14, .h = 3 }, .shape = .rect, .lines = &.{}, .cluster_id = null };
    const src = sketch.NodePlacement{ .id = 2, .rect = .{ .x = 5, .y = 19, .w = 5, .h = 3 }, .shape = .rect, .lines = &.{}, .cluster_id = null };
    const beside = sketch.NodePlacement{ .id = 3, .rect = .{ .x = 16, .y = 13, .w = 5, .h = 3 }, .shape = .rect, .lines = &.{}, .cluster_id = null };
    const placements = [_]sketch.NodePlacement{ dst, src, beside };
    const from = sketch.Port{ .node = 2, .side = .east, .offset = 1 };
    const to = sketch.Port{ .node = 1, .side = .east, .offset = 1 };
    const poly = try back_edges.backEdgePolylineAt(a, .TD, src, dst, from, to, 22, &placements, false, .plain);
    const last = poly[poly.len - 1];
    const before = poly[poly.len - 2];
    try testing.expectEqual(dst.rect.right(), last.x);
    try testing.expectEqual(last.y, before.y);
    try testing.expect(before.x > last.x);
}
