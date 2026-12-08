const std = @import("std");
const prim = @import("prim");
const kit = @import("../../kit_test.zig");
const sketch = @import("../sketch.zig");
const sketch_clearance = @import("../sketch_clearance.zig");
const bridges = @import("bridges.zig");
const clearance = @import("bridge_clearance.zig");

const t = std.testing;
const Crossing = bridges.Crossing;
const Placed = sketch.NodePlacement;
const Frame = sketch.ClusterFrame;

fn at(id: sketch.NodeId, x: i32, y: i32, w: u32, in: ?sketch.ClusterId) Placed {
    return kit.mkPlacementIn(id, .{ .x = x, .y = y, .w = w, .h = 3 }, in);
}

fn box(id: sketch.NodeId, x: i32, y: i32, in: ?sketch.ClusterId) Placed {
    return at(id, x, y, 6, in);
}

fn frame(id: sketch.ClusterId, x: i32, y: i32, w: u32, h: u32) Frame {
    return .{ .id = id, .rect = .{ .x = x, .y = y, .w = w, .h = h }, .parent_id = null, .label = "Real", .depth = 0 };
}

fn packing(id: sketch.ClusterId, x: i32, y: i32, w: u32, h: u32, parent: sketch.ClusterId) Frame {
    return .{ .id = id, .rect = .{ .x = x, .y = y, .w = w, .h = h }, .parent_id = parent, .label = "", .depth = 1, .synthetic = true };
}

fn cross(id: sketch.EdgeId, from: sketch.NodeId, to: sketch.NodeId) Crossing {
    return .{ .id = id, .from = from, .to = to, .kind = .solid, .arrow_from = .none, .arrow_to = .filled, .label = null };
}

fn route(crossings: []const Crossing, placements: []const Placed, frames: []const Frame, statics: []const sketch.EdgePath, build: prim.BridgeBuild) ![]sketch.EdgePath {
    return bridges.route(kit.arena(), crossings, placements, frames, &.{}, statics, .TD, build);
}

test "vertical stacked bridge routes straight when x-aligned" {
    const edges = try route(&.{cross(0, 0, 1)}, &.{ box(0, 10, 0, null), box(1, 10, 10, null) }, &.{}, &.{}, .plain);
    try t.expectEqual(@as(usize, 1), edges.len);
    try t.expectEqual(@as(usize, 2), edges[0].polyline.len);
    try t.expectEqual(@as(i32, 13), edges[0].polyline[0].x);
    try t.expectEqual(@as(i32, 13), edges[0].polyline[1].x);
    try t.expectEqual(sketch.Dir4.south, edges[0].port_from.side);
    try t.expectEqual(sketch.Dir4.north, edges[0].port_to.side);
}

test "vertical bridge jogs when x-misaligned, final segment vertical" {
    const edges = try route(&.{cross(0, 0, 1)}, &.{ box(0, 0, 0, null), box(1, 8, 20, null) }, &.{}, &.{}, .plain);
    const poly = edges[0].polyline;
    try t.expectEqual(@as(usize, 4), poly.len);
    try t.expectEqual(@as(i32, 18), poly[1].y);
    try t.expectEqual(@as(i32, 18), poly[2].y);
    try t.expectEqual(poly[poly.len - 2].x, poly[poly.len - 1].x);
    try t.expectEqual(sketch.Dir4.north, edges[0].port_to.side);
}

test "jog landing on a drawn frame border row is displaced outside it" {
    const edges = try route(&.{cross(0, 0, 1)}, &.{ box(0, 0, 0, null), box(1, 20, 8, 9) }, &.{ packing(9, 20, 8, 6, 3, 7), frame(7, 18, 6, 12, 7) }, &.{}, .plain);
    const poly = edges[0].polyline;
    try t.expectEqual(@as(usize, 4), poly.len);
    try t.expectEqual(@as(i32, 5), poly[1].y);
    try t.expectEqual(@as(i32, 5), poly[2].y);
    try t.expectEqual(poly[2].x, poly[3].x);
}

test "two same-side bridges with overlapping spans get distinct lines" {
    const placements = [_]Placed{ box(0, 0, 0, null), box(1, 30, 0, null), box(2, 8, 10, 7), box(3, 22, 10, 7) };
    const edges = try route(&.{ cross(0, 0, 3), cross(1, 1, 2) }, &placements, &.{frame(7, 6, 8, 24, 7)}, &.{}, .plain);
    try t.expectEqual(@as(usize, 2), edges.len);
    const jog0 = edges[0].polyline[1].y;
    const jog1 = edges[1].polyline[1].y;
    try t.expect(jog0 != jog1);
    try t.expect(jog0 < 8 and jog1 < 8);
    try t.expectEqual(@as(i32, 1), @max(jog0, jog1) - @min(jog0, jog1));
}

test "bridges sharing one target port share a single rail" {
    const placements = [_]Placed{ box(0, 2, 0, null), box(1, 12, 0, null), box(2, 22, 0, null), box(3, 12, 10, 7) };
    const edges = try route(&.{ cross(0, 0, 3), cross(1, 1, 3), cross(2, 2, 3) }, &placements, &.{frame(7, 6, 8, 24, 7)}, &.{}, .plain);
    try t.expectEqual(@as(usize, 3), edges.len);
    try t.expectEqual(@as(usize, 4), edges[0].polyline.len);
    try t.expectEqual(@as(usize, 2), edges[1].polyline.len);
    try t.expectEqual(@as(usize, 4), edges[2].polyline.len);
    try t.expectEqual(edges[0].polyline[1].y, edges[2].polyline[1].y);
    try t.expectEqual(@as(i32, 7), edges[0].polyline[1].y);
    try t.expectEqual(edges[0].polyline[3].x, edges[1].polyline[1].x);
}

test "a bridge sharing a start with one peer and an end with another keys its request at the start" {
    const placements = [_]Placed{ box(0, 2, 0, null), box(1, 20, 0, null), box(2, 10, 10, 7), box(3, 28, 10, 7) };
    const edges = try route(&.{ cross(0, 0, 2), cross(1, 1, 2), cross(2, 1, 3) }, &placements, &.{frame(7, 6, 8, 32, 7)}, &.{}, .plain);
    try t.expectEqual(@as(usize, 3), edges.len);
    try t.expectEqual(edges[1].polyline[1].y, edges[2].polyline[1].y);
    try t.expect(edges[0].polyline[1].y != edges[1].polyline[1].y);
}

test "clearance.onFrameBorder ignores synthetic frames and disjoint spans" {
    const clusters = [_]Frame{ frame(1, 10, 5, 10, 6), packing(2, 40, 5, 10, 6, 1) };
    try t.expect(clearance.onFrameBorder(true, 5, 0, 15, &clusters));
    try t.expect(!clearance.onFrameBorder(true, 5, 0, 9, &clusters));
    try t.expect(!clearance.onFrameBorder(true, 5, 40, 49, &clusters));
    try t.expect(clearance.onFrameBorder(true, 10, 12, 18, &clusters));
}

test "assignJogs: shared-request merge across different cluster depths picks the closest-to-target preference" {
    const placements = [_]Placed{ box(0, 12, 0, null), box(1, 8, 25, 7), box(2, 22, 25, 8) };
    const edges = try route(&.{ cross(0, 0, 1), cross(1, 0, 2) }, &placements, &.{ frame(7, 6, 20, 24, 10), packing(8, 20, 22, 8, 6, 7) }, &.{}, .plain);
    try t.expectEqual(@as(usize, 2), edges.len);
    try t.expectEqual(@as(i32, 21), edges[0].polyline[1].y);
    try t.expectEqual(@as(i32, 21), edges[1].polyline[1].y);
}

test "verticalCorridor: the source-side jog row (one past the source) is collision-free above the pierced child" {
    const placements = [_]Placed{ box(0, 12, 0, null), at(3, 10, 5, 10, null), box(1, 40, 20, null) };
    const poly = (try route(&.{cross(0, 0, 1)}, &placements, &.{}, &.{}, .plain))[0].polyline;
    try t.expectEqual(@as(usize, 5), poly.len);
    try t.expectEqual(@as(i32, 15), poly[1].x);
    try t.expectEqual(@as(i32, 3), poly[1].y);
    try t.expect(!sketch_clearance.columnTouchesAny(poly[1].x, poly[0].y, poly[1].y, &placements, 0, 1));
}

test "a vertical corridor's descent column never lands on a drawn frame border" {
    const placements = [_]Placed{ box(0, 2, 0, null), box(3, 2, 7, 7), box(1, 5, 20, null) };
    const frames = [_]Frame{frame(7, 0, 4, 10, 12)};
    const poly = (try route(&.{cross(0, 0, 1)}, &placements, &frames, &.{}, .plain))[0].polyline;
    try t.expectEqual(@as(usize, 6), poly.len);

    const naive = sketch_clearance.clearLine(false, poly[5].x, poly[1].y, poly[3].y, &placements, 0, 1, .{ .margin = true });
    try t.expect(clearance.onFrameBorder(false, naive, poly[1].y, poly[3].y, &frames));

    const run_col = poly[2].x;
    try t.expectEqual(poly[3].x, run_col);
    try t.expect(!clearance.onFrameBorder(false, run_col, poly[2].y, poly[3].y, &frames));
    try t.expect(!sketch_clearance.columnTouchesAny(run_col, poly[2].y, poly[3].y, &placements, 0, 1));
}

test "a re-routed corridor raises no crossing demand on the frame it leaves" {
    const placements = [_]Placed{ box(0, 4, 2, 1), box(1, 4, 7, 1), box(2, 0, 16, null), box(3, 10, 16, null) };
    const edges = try route(&.{ cross(0, 0, 2), cross(1, 1, 3) }, &placements, &.{frame(1, 2, 0, 12, 13)}, &.{}, .plain);
    try t.expectEqual(@as(usize, 2), edges.len);
    try t.expect(edges[0].polyline.len > 4);
    for (edges) |e| {
        try t.expectEqual(@as(u32, 3), e.port_from.offset);
        try t.expectEqual(placements[e.from].rect.x + 3, e.polyline[0].x);
    }
}

test "sceneObstacles derives the pivot and tap head cells the raster stamps" {
    const rails = [_]sketch.Rail{.{
        .pivot = 0,
        .stem = &.{ .{ .x = 7, .y = 10 }, .{ .x = 7, .y = 8 } },
        .crossbar = .{ .{ .x = 4, .y = 8 }, .{ .x = 10, .y = 8 } },
        .taps = &.{
            .{ .edge = 0, .node = 1, .at = .{ .x = 4, .y = 8 }, .landing = .{ .x = 4, .y = 12 }, .arrow = .filled },
            .{ .edge = 1, .node = 2, .at = .{ .x = 10, .y = 8 }, .landing = .{ .x = 10, .y = 12 }, .arrow = .none },
        },
        .kind = .solid,
        .role = .fan_in_dropper,
        .pivot_arrow = .filled,
    }};
    const obs = try bridges.sceneObstacles(kit.arena(), &rails, &.{});
    try t.expectEqualSlices(sketch.Point, &.{ .{ .x = 7, .y = 9 }, .{ .x = 4, .y = 11 } }, obs.heads);
    try t.expect(obs.blocks(true, 8, 0, 20));
    try t.expect(obs.blocks(false, 7, 8, 10));
    try t.expect(obs.blocks(false, 10, 8, 12));
    try t.expect(!obs.blocks(true, 7, 0, 20));
}

test "a licensed shared-source or shared-target fan moves its whole rail off a static run the scene models as no obstacle" {
    const statics = [_]sketch.EdgePath{kit.makeEdge(90, &.{ .{ .x = 16, .y = 18 }, .{ .x = 30, .y = 18 } }, .{ .from = 3, .to = 2, .sides = .{ .east, .east }, .offsets = .{ 1, 1 }, .arrow_to = .none })};
    for ([_]bool{ false, true }) |fan_in| {
        const pivot_y: i32 = if (fan_in) 20 else 0;
        const placements = [_]Placed{ box(0, 10, pivot_y, null), box(1, 2, 20 - pivot_y, null), box(2, 22, 20 - pivot_y, null), at(3, 16, 8, 4, null) };
        const crossings = if (fan_in) [_]Crossing{ cross(0, 1, 0), cross(1, 2, 0) } else [_]Crossing{ cross(0, 0, 1), cross(1, 0, 2) };
        if (fan_in) {
            const plain = try route(&crossings, &placements, &.{}, &statics, .plain);
            try t.expectEqual(@as(i32, 18), plain[0].polyline[1].y);
            try t.expectEqual(@as(i32, 18), plain[1].polyline[1].y);
        }
        const edges = try route(&crossings, &placements, &.{}, &statics, .railed);
        try t.expectEqual(@as(usize, 2), edges.len);
        try t.expectEqual(@as(usize, 4), edges[0].polyline.len);
        const shared: usize = if (fan_in) 3 else 0;
        try t.expectEqual(edges[0].polyline[shared].x, edges[1].polyline[shared].x);
        try t.expectEqual(edges[0].polyline[1].y, edges[1].polyline[1].y);
        try t.expect(edges[0].polyline[1].y != 18);
    }
}

test "clearOfBorders surrenders the coordinate after its search bound" {
    const runs = try kit.arena().alloc([2]sketch.Point, 4200);
    for (runs, 0..) |*r, i| {
        const y: i32 = 10 - @as(i32, @intCast(i));
        r.* = .{ .{ .x = 0, .y = y }, .{ .x = 20, .y = y } };
    }
    try t.expectEqual(@as(i32, 10 - 4096), clearance.clearOfBorders(.north, 10, 0, 20, &.{}, .{ .runs = runs }));
    try t.expectEqual(@as(i32, 9), clearance.clearOfBorders(.north, 10, 0, 20, &.{}, .{ .runs = runs[0..1] }));
}
