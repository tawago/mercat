const std = @import("std");
const kit = @import("../../kit_test.zig");
const sg = @import("../sem_graph.zig");
const sketch = @import("../sketch.zig");
const coords = @import("../layout.zig");
const sugiyama = @import("sugiyama.zig");
const NodeGeom = @import("node_geom.zig").NodeGeom;

pub const arena = kit.arena;
pub const reset = kit.reset;
pub const expect = std.testing.expect;

pub fn eq(want: anytype, got: anytype) !void {
    try std.testing.expectEqual(@as(@TypeOf(got), want), got);
}

fn many(comptime T: type, n: usize) []T {
    return arena().alloc(T, n) catch unreachable;
}

pub fn pt(x: i32, y: i32) sketch.Point {
    return .{ .x = x, .y = y };
}

pub fn pts(xy: []const [2]i32) []sketch.Point {
    const out = many(sketch.Point, xy.len);
    for (xy, out) |p, *o| o.* = pt(p[0], p[1]);
    return out;
}

pub fn rect(r: [4]i32) sketch.Rect {
    return .{ .x = r[0], .y = r[1], .w = @intCast(r[2]), .h = @intCast(r[3]) };
}

pub fn boxes(rects: []const [4]i32) []sketch.NodePlacement {
    const out = many(sketch.NodePlacement, rects.len);
    for (rects, out, 0..) |r, *o, i| o.* = kit.mkPlacement(@intCast(i), rect(r));
    return out;
}

pub fn port(node: u32, side: sketch.Dir4, offset: u32) sketch.Port {
    return .{ .node = node, .side = side, .offset = offset };
}

pub fn geoms(xywh: []const [4]i32, layer_of: []const u32) []NodeGeom {
    const out = many(NodeGeom, xywh.len);
    for (xywh, out, 0..) |g, *o, i| o.* = .{ .x = g[0], .y = g[1], .w = @intCast(g[2]), .h = @intCast(g[3]), .layer = if (i < layer_of.len) layer_of[i] else 0 };
    return out;
}

pub fn layered(count: u32, layers: []const []const u32, edges: []const [2]u32) sugiyama.LayeredGraph {
    const nodes = many(sugiyama.LayerNode, count);
    for (nodes, 0..) |*n, i| n.* = .{ .real = @intCast(i) };
    const rows = many([]u32, layers.len);
    for (layers, rows) |l, *r| r.* = arena().dupe(u32, l) catch unreachable;
    const out = many(sugiyama.LayerEdge, edges.len);
    for (edges, out, 0..) |e, *o, i| o.* = .{ .from = e[0], .to = e[1], .edge = @intCast(i), .reversed = false };
    var index: std.AutoHashMapUnmanaged(sg.NodeId, u32) = .empty;
    for (0..count) |i| index.put(arena(), @intCast(i), @intCast(i)) catch unreachable;
    return .{ .nodes = nodes, .layers = rows, .edges = out, .reversed_edges = &.{}, .real_index = index, .arena = null };
}

pub fn layerOf(lg: sugiyama.LayeredGraph) []u32 {
    const out = many(u32, lg.nodes.len);
    for (lg.layers, 0..) |row, li| for (row) |v| {
        out[v] = @intCast(li);
    };
    return out;
}

pub fn lay(source: []const u8, opts: coords.LayoutOptions) !sketch.Sketch {
    return coords.layout(arena(), try kit.graph(source), opts);
}

pub fn placed(s: sketch.Sketch, g: sg.SemGraph, raw: []const u8) sketch.NodePlacement {
    for (g.nodes) |n| if (std.mem.eql(u8, n.raw_id, raw)) return sketch.placementById(s.nodes, n.id).?;
    unreachable;
}
