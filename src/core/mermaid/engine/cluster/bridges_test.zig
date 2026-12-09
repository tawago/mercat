const std = @import("std");
const prim = @import("prim");
const kit = @import("../../kit_test.zig");
const sketch = @import("../sketch.zig");
const sketch_clearance = @import("../sketch_clearance.zig");
const bridges = @import("bridges.zig");
const scene = @import("bridge_scene.zig");
const types = @import("bridge_types.zig");
const ledger = @import("../base/ledger.zig");
const bridge_fans = @import("bridge_fans.zig");

const t = std.testing;
const Crossing = bridges.Crossing;
const Placed = sketch.NodePlacement;
const Frame = sketch.ClusterFrame;
const Rect = sketch.Rect;
const placed = kit.mkPlacementIn;

fn sized(id: sketch.NodeId, x: i32, y: i32, w: u32, h: u32, in: ?sketch.ClusterId) Placed {
    return kit.mkPlacementIn(id, .{ .x = x, .y = y, .w = w, .h = h }, in);
}

fn box(id: sketch.NodeId, x: i32, y: i32, in: ?sketch.ClusterId) Placed {
    return sized(id, x, y, 6, 3, in);
}

fn titled(id: sketch.ClusterId, x: i32, y: i32, w: u32, h: u32, label: []const u8) Frame {
    return .{ .id = id, .rect = .{ .x = x, .y = y, .w = w, .h = h }, .parent_id = null, .label = label, .depth = 0 };
}

fn frame(id: sketch.ClusterId, x: i32, y: i32, w: u32, h: u32) Frame {
    return titled(id, x, y, w, h, "Real");
}

fn packing(id: sketch.ClusterId, x: i32, y: i32, w: u32, h: u32, parent: sketch.ClusterId) Frame {
    return .{ .id = id, .rect = .{ .x = x, .y = y, .w = w, .h = h }, .parent_id = parent, .label = "", .depth = 1, .synthetic = true };
}

fn cross(id: sketch.EdgeId, from: sketch.NodeId, to: sketch.NodeId) Crossing {
    return .{ .id = id, .from = from, .to = to, .kind = .solid, .arrow_from = .none, .arrow_to = .filled, .label = null };
}

fn route(crossings: []const Crossing, placements: []const Placed, frames: []const Frame, statics: []const sketch.EdgePath, build: prim.BridgeBuild) ![]sketch.EdgePath {
    return bridges.route(kit.arena(), crossings, .{ .placements = placements, .clusters = frames, .edge_paths = statics }, .TD, build);
}

test "jog landing on a drawn frame border row is displaced outside it" {
    defer @import("../../kit_test.zig").reset();
    const edges = try route(&.{cross(0, 0, 1)}, &.{ box(0, 0, 0, null), box(1, 20, 8, 9) }, &.{ packing(9, 20, 8, 6, 3, 7), frame(7, 18, 6, 12, 7) }, &.{}, .plain);
    const poly = edges[0].polyline;
    try t.expectEqual(.{ @as(usize, 4), @as(i32, 5), @as(i32, 5), poly[2].x }, .{ poly.len, poly[1].y, poly[2].y, poly[3].x });
}

test "two same-side bridges with overlapping spans get distinct lines" {
    defer @import("../../kit_test.zig").reset();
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
    defer @import("../../kit_test.zig").reset();
    const placements = [_]Placed{ box(0, 2, 0, null), box(1, 12, 0, null), box(2, 22, 0, null), box(3, 12, 10, 7) };
    const edges = try route(&.{ cross(0, 0, 3), cross(1, 1, 3), cross(2, 2, 3) }, &placements, &.{frame(7, 6, 8, 24, 7)}, &.{}, .plain);
    try t.expectEqual(.{ 3, 4, 2, 4 }, .{ edges.len, edges[0].polyline.len, edges[1].polyline.len, edges[2].polyline.len });
    try t.expectEqual(.{ edges[0].polyline[1].y, @as(i32, 7), edges[0].polyline[3].x }, .{ edges[2].polyline[1].y, edges[0].polyline[1].y, edges[1].polyline[1].x });
}

test "a bridge sharing a start with one peer and an end with another keys its request at the start" {
    defer @import("../../kit_test.zig").reset();
    const placements = [_]Placed{ box(0, 2, 0, null), box(1, 20, 0, null), box(2, 10, 10, 7), box(3, 28, 10, 7) };
    const edges = try route(&.{ cross(0, 0, 2), cross(1, 1, 2), cross(2, 1, 3) }, &placements, &.{frame(7, 6, 8, 32, 7)}, &.{}, .plain);
    try t.expectEqual(.{ @as(usize, 3), edges[1].polyline[1].y }, .{ edges.len, edges[2].polyline[1].y });
    try t.expect(edges[0].polyline[1].y != edges[1].polyline[1].y);
}

test "scene.onFrameBorder ignores synthetic frames and disjoint spans" {
    defer @import("../../kit_test.zig").reset();
    const clusters = [_]Frame{ frame(1, 10, 5, 10, 6), packing(2, 40, 5, 10, 6, 1) };
    try t.expect(scene.onFrameBorder(true, 5, 0, 15, &clusters));
    try t.expect(!scene.onFrameBorder(true, 5, 0, 9, &clusters));
    try t.expect(!scene.onFrameBorder(true, 5, 40, 49, &clusters));
    try t.expect(scene.onFrameBorder(true, 10, 12, 18, &clusters));
}

test "assignJogs: shared-request merge across different cluster depths picks the closest-to-target preference" {
    defer @import("../../kit_test.zig").reset();
    const placements = [_]Placed{ box(0, 12, 0, null), box(1, 8, 25, 7), box(2, 22, 25, 8) };
    const edges = try route(&.{ cross(0, 0, 1), cross(1, 0, 2) }, &placements, &.{ frame(7, 6, 20, 24, 10), packing(8, 20, 22, 8, 6, 7) }, &.{}, .plain);
    try t.expectEqual(.{ 2, 21, 21 }, .{ edges.len, edges[0].polyline[1].y, edges[1].polyline[1].y });
}

test "verticalCorridor: the source-side jog row (one past the source) is collision-free above the pierced child" {
    defer @import("../../kit_test.zig").reset();
    const placements = [_]Placed{ box(0, 12, 0, null), sized(3, 10, 5, 10, 3, null), box(1, 40, 20, null) };
    const poly = (try route(&.{cross(0, 0, 1)}, &placements, &.{}, &.{}, .plain))[0].polyline;
    try t.expectEqual(.{ 5, 15, 3 }, .{ poly.len, poly[1].x, poly[1].y });
    try t.expect(!sketch_clearance.columnTouchesAny(poly[1].x, poly[0].y, poly[1].y, &placements, 0, 1));
}

test "a vertical corridor's descent column never lands on a drawn frame border" {
    defer @import("../../kit_test.zig").reset();
    const placements = [_]Placed{ box(0, 2, 0, null), box(3, 2, 7, 7), box(1, 5, 20, null) };
    const frames = [_]Frame{frame(7, 0, 4, 10, 12)};
    const poly = (try route(&.{cross(0, 0, 1)}, &placements, &frames, &.{}, .plain))[0].polyline;
    try t.expectEqual(@as(usize, 6), poly.len);

    const naive = sketch_clearance.clearLine(false, poly[5].x, poly[1].y, poly[3].y, &placements, 0, 1, .{ .margin = true });
    try t.expect(scene.onFrameBorder(false, naive, poly[1].y, poly[3].y, &frames));

    const run_col = poly[2].x;
    try t.expectEqual(poly[3].x, run_col);
    try t.expect(!scene.onFrameBorder(false, run_col, poly[2].y, poly[3].y, &frames));
    try t.expect(!sketch_clearance.columnTouchesAny(run_col, poly[2].y, poly[3].y, &placements, 0, 1));
}

test "a re-routed corridor raises no crossing demand on the frame it leaves" {
    defer @import("../../kit_test.zig").reset();
    const placements = [_]Placed{ box(0, 4, 2, 1), box(1, 4, 7, 1), box(2, 0, 16, null), box(3, 10, 16, null) };
    const edges = try route(&.{ cross(0, 0, 2), cross(1, 1, 3) }, &placements, &.{frame(1, 2, 0, 12, 13)}, &.{}, .plain);
    try t.expectEqual(@as(usize, 2), edges.len);
    try t.expect(edges[0].polyline.len > 4);
    for (edges) |e| {
        try t.expectEqual(.{ @as(u32, 3), placements[e.from].rect.x + 3 }, .{ e.port_from.offset, e.polyline[0].x });
    }
}

test "sceneObstacles derives the pivot and tap head cells the raster stamps" {
    defer @import("../../kit_test.zig").reset();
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
    defer @import("../../kit_test.zig").reset();
    const statics = [_]sketch.EdgePath{kit.makeEdge(90, &.{ .{ .x = 16, .y = 18 }, .{ .x = 30, .y = 18 } }, .{ .from = 3, .to = 2, .sides = .{ .east, .east }, .offsets = .{ 1, 1 }, .arrow_to = .none })};
    for ([_]bool{ false, true }) |fan_in| {
        const pivot_y: i32 = if (fan_in) 20 else 0;
        const placements = [_]Placed{ box(0, 10, pivot_y, null), box(1, 2, 20 - pivot_y, null), box(2, 22, 20 - pivot_y, null), sized(3, 16, 8, 4, 3, null) };
        const crossings = if (fan_in) [_]Crossing{ cross(0, 1, 0), cross(1, 2, 0) } else [_]Crossing{ cross(0, 0, 1), cross(1, 0, 2) };
        if (fan_in) {
            const plain = try route(&crossings, &placements, &.{}, &statics, .plain);
            try t.expectEqual(.{ 18, 18 }, .{ plain[0].polyline[1].y, plain[1].polyline[1].y });
        }
        const edges = try route(&crossings, &placements, &.{}, &statics, .railed);
        try t.expectEqual(.{ 2, 4 }, .{ edges.len, edges[0].polyline.len });
        const shared: usize = if (fan_in) 3 else 0;
        try t.expectEqual(.{ edges[0].polyline[shared].x, edges[0].polyline[1].y }, .{ edges[1].polyline[shared].x, edges[1].polyline[1].y });
        try t.expect(edges[0].polyline[1].y != 18);
    }
}

test "clearOfBorders surrenders the coordinate after its search bound" {
    defer @import("../../kit_test.zig").reset();
    const runs = try kit.arena().alloc([2]sketch.Point, 4200);
    for (runs, 0..) |*r, i| {
        const y: i32 = 10 - @as(i32, @intCast(i));
        r.* = .{ .{ .x = 0, .y = y }, .{ .x = 20, .y = y } };
    }
    try t.expectEqual(@as(i32, 10 - 4096), scene.clearOfBorders(.north, 10, 0, 20, &.{}, .{ .runs = runs }));
    try t.expectEqual(@as(i32, 9), scene.clearOfBorders(.north, 10, 0, 20, &.{}, .{ .runs = runs[0..1] }));
}

fn lone(id: sketch.EdgeId, from: sketch.NodeId, to: sketch.NodeId) Crossing {
    var c = cross(id, from, to);
    c.private = true;
    return c;
}

const Pt = sketch.Point;

const Pass = enum { across, along, turn, end };

fn cellsOf(a: std.mem.Allocator, poly: []const Pt) !std.AutoArrayHashMapUnmanaged(Pt, Pass) {
    var out: std.AutoArrayHashMapUnmanaged(Pt, Pass) = .empty;
    for (poly[0 .. poly.len - 1], poly[1..], 0..) |p, q, i| {
        const dx = std.math.sign(q.x - p.x);
        const dy = std.math.sign(q.y - p.y);
        var c = p;
        while (true) : (c = .{ .x = c.x + dx, .y = c.y + dy }) {
            const first = c.x == p.x and c.y == p.y;
            const last = c.x == q.x and c.y == q.y;
            const pass: Pass = if ((first and i == 0) or (last and i + 2 == poly.len)) .end else if (first or last) .turn else if (dy == 0) .across else .along;
            try out.put(a, c, pass);
            if (last) break;
        }
    }
    return out;
}

fn meets(a: std.mem.Allocator, paths: []const sketch.EdgePath) !usize {
    var n: usize = 0;
    for (paths, 0..) |p, i| {
        const mine = try cellsOf(a, p.polyline);
        for (paths[i + 1 ..]) |q| {
            var theirs = try cellsOf(a, q.polyline);
            var it = theirs.iterator();
            while (it.next()) |e| {
                const pass = mine.get(e.key_ptr.*) orelse continue;
                const straight = (pass == .across and e.value_ptr.* == .along) or (pass == .along and e.value_ptr.* == .across);
                n += @intFromBool(!straight);
            }
        }
    }
    return n;
}

fn throughBoxes(a: std.mem.Allocator, path: sketch.EdgePath, placements: []const Placed) !usize {
    var n: usize = 0;
    var cells = try cellsOf(a, path.polyline);
    var it = cells.iterator();
    while (it.next()) |e| for (placements) |p| {
        if (p.id == path.from or p.id == path.to) continue;
        n += @intFromBool(p.rect.contains(e.key_ptr.*));
    };
    return n;
}

test "a private crossing goes round a box that stands in its straight line" {
    defer @import("../../kit_test.zig").reset();
    const a = kit.arena();
    const placements = [_]Placed{ sized(0, 6, 0, 7, 3, null), sized(1, 4, 7, 10, 3, 0), sized(2, 5, 12, 8, 3, 0) };
    const clusters = [_]Frame{titled(0, 0, 5, 18, 12, "Core")};
    const inner = [_]sketch.EdgePath{kit.makeEdge(0, &.{ .{ .x = 9, .y = 9 }, .{ .x = 9, .y = 12 } }, .{ .from = 1, .to = 2, .sides = .{ .south, .north }, .offsets = .{ 5, 4 } })};
    const edges = try bridges.route(a, &.{lone(0, 0, 2)}, .{ .placements = &placements, .clusters = &clusters, .edge_paths = &inner }, .TD, .plain);
    try t.expectEqual(@as(usize, 0), try throughBoxes(a, edges[0], &placements));
    try t.expectEqual(@as(usize, 0), try meets(a, &.{ inner[0], edges[0] }));
}

test "private crossings into a face too short for them all take ports of their own, in the order of their far boxes" {
    defer @import("../../kit_test.zig").reset();
    const a = kit.arena();
    const placements = [_]Placed{ sized(0, 0, 0, 4, 3, null), sized(1, 5, 0, 4, 3, null), sized(2, 10, 0, 4, 3, null), sized(3, 15, 0, 4, 3, null), sized(4, 7, 8, 5, 3, 0) };
    const clusters = [_]Frame{titled(0, 0, 4, 19, 9, "X")};
    const crossings = [_]Crossing{ lone(0, 2, 4), lone(1, 0, 4), lone(2, 3, 4), lone(3, 1, 4) };
    const edges = try bridges.route(a, &crossings, .{ .placements = &placements, .clusters = &clusters }, .TD, .plain);
    try t.expectEqual(@as(usize, 0), try meets(a, edges));
    for (edges, 0..) |e, i| {
        const n = e.polyline.len;
        const last = e.polyline[n - 1];
        const before = e.polyline[n - 2];
        try t.expect(@abs(last.x - before.x) + @abs(last.y - before.y) >= 3);
        try t.expectEqual(@as(usize, 0), try throughBoxes(a, e, &placements));
        for (edges[i + 1 ..]) |o| {
            try t.expect(e.port_to.side != o.port_to.side or e.port_to.offset != o.port_to.offset);
            if (e.port_to.side != .north or o.port_to.side != .north) continue;
            try t.expectEqual(e.from < o.from, e.port_to.offset < o.port_to.offset);
        }
    }
}

test "level private crossings out of a box with one free cell on that face take ports of their own" {
    defer @import("../../kit_test.zig").reset();
    const a = kit.arena();
    const placements = [_]Placed{ sized(0, 4, 4, 5, 3, 0), sized(1, 22, 2, 5, 3, 1), sized(2, 22, 6, 5, 3, 1) };
    const clusters = [_]Frame{ titled(0, 0, 1, 13, 9, "X"), titled(1, 17, 0, 14, 11, "Y") };
    const crossings = [_]Crossing{ lone(0, 0, 1), lone(1, 0, 2) };
    const edges = try bridges.route(a, &crossings, .{ .placements = &placements, .clusters = &clusters }, .LR, .plain);
    try t.expectEqual(@as(usize, 0), try meets(a, edges));
    try t.expect(edges[0].port_from.side != edges[1].port_from.side or edges[0].port_from.offset != edges[1].port_from.offset);
    for (edges) |e| try t.expectEqual(@as(usize, 0), try throughBoxes(a, e, &placements));
}

test "a private crossing passes a frame clear of its title and of its corners" {
    defer @import("../../kit_test.zig").reset();
    const a = kit.arena();
    const placements = [_]Placed{ sized(0, 3, 0, 5, 3, null), sized(1, 3, 8, 5, 3, 0) };
    const clusters = [_]Frame{titled(0, 0, 5, 16, 8, "Domain")};
    const edges = try bridges.route(a, &.{lone(0, 0, 1)}, .{ .placements = &placements, .clusters = &clusters }, .TD, .plain);
    var cells = try cellsOf(a, edges[0].polyline);
    var crossed: usize = 0;
    var it = cells.iterator();
    while (it.next()) |e| {
        const p = e.key_ptr.*;
        const on_top = p.y == 5 and p.x >= 0 and p.x < 16;
        const on_side = (p.x == 0 or p.x == 15) and p.y >= 5 and p.y < 13;
        if (!on_top and !on_side) continue;
        crossed += 1;
        try t.expect(e.value_ptr.* == .along or e.value_ptr.* == .across);
        if (on_top) try t.expect(p.x >= 10 and p.x <= 13);
        if (on_side) try t.expect(p.y > 6 and p.y < 11);
    }
    try t.expectEqual(@as(usize, 1), crossed);
}

test "a private crossing with an end label keeps a straight run for it past its head" {
    defer @import("../../kit_test.zig").reset();
    const a = kit.arena();
    const placements = [_]Placed{ sized(0, 0, 0, 5, 3, null), sized(1, 10, 6, 7, 3, null) };
    var c = lone(0, 0, 1);
    const bare = (try bridges.route(a, &.{c}, .{ .placements = &placements, .clusters = &.{} }, .TD, .plain))[0];
    try t.expectEqual(.{ sketch.Dir4.north, @as(i32, 3) }, .{ bare.port_to.side, bare.polyline[bare.polyline.len - 1].y - bare.polyline[bare.polyline.len - 2].y });

    c.end_w = .{ 0, 4 };
    const labelled = (try bridges.route(a, &.{c}, .{ .placements = &placements, .clusters = &.{} }, .TD, .plain))[0];
    const last = labelled.polyline[labelled.polyline.len - 1];
    const before = labelled.polyline[labelled.polyline.len - 2];
    try t.expectEqual(sketch.Dir4.west, labelled.port_to.side);
    try t.expect(last.x - before.x >= 7);
}

fn one(x: i32, y: i32, w: u32, h: u32) [1]Frame {
    return .{titled(1, x, y, w, h, "S")};
}

fn req(side: sketch.Dir4, want: i32, lo: i32, hi: i32, node: sketch.NodeId) scene.FaceReq {
    return .{ .frame = 1, .side = side, .want = want, .lo = lo, .hi = hi, .group = scene.groupKey(node, side) };
}

fn resolve(reqs: []const scene.FaceReq, frames: []const Frame) ![]i32 {
    return scene.resolveFaces(kit.arena(), reqs, .{ .placements = &.{}, .clusters = frames });
}

const End = struct { sketch.NodeId, Rect, ?sketch.ClusterId };

fn pend(exit: sketch.Dir4, from: End, to: End) types.Pending {
    return .{
        .cross = .{ .id = 0, .from = from[0], .to = to[0], .kind = .solid, .arrow_from = .none, .arrow_to = .filled, .label = null },
        .gf = from[0],
        .gt = to[0],
        .from_rect = from[1],
        .to_rect = to[1],
        .to_box = to[1],
        .sides = .{ .exit = exit, .entry = exit.reverse() },
        .start = from[1].port(exit, scene.sideOffset(from[1], exit)),
        .end = to[1].port(exit.reverse(), scene.sideOffset(to[1], exit)),
        .from_frame = from[2],
        .to_frame = to[2],
        .pref = null,
    };
}

fn discipline(pends: []const types.Pending, frames: []const Frame, placements: []const Placed) ![]types.Pending {
    const out = try kit.arena().dupe(types.Pending, pends);
    try bridges.disciplineFaces(kit.arena(), out, .{ .placements = placements, .clusters = frames });
    return out;
}

test "two edges into one port are one corridor and keep one column" {
    defer @import("../../kit_test.zig").reset();
    try t.expectEqualSlices(i32, &.{ 6, 6 }, try resolve(&.{ req(.north, 6, 4, 8, 3), req(.north, 6, 4, 8, 3) }, &one(0, 0, 12, 8)));
}

test "two corridors demanding one border column: the later one shifts sideways" {
    defer @import("../../kit_test.zig").reset();
    try t.expectEqualSlices(i32, &.{ 6, 7, 5 }, try resolve(&.{ req(.north, 6, 4, 8, 3), req(.north, 6, 4, 8, 4), req(.north, 6, 4, 8, 5) }, &one(0, 0, 12, 8)));
}

test "a corridor demanding a frame corner is moved off it" {
    defer @import("../../kit_test.zig").reset();
    const frames = one(0, 0, 12, 8);
    const got = try resolve(&.{ req(.north, 11, 8, 12, 3), req(.west, 0, 0, 4, 4) }, &frames);
    try t.expectEqualSlices(i32, &.{ 12, 1 }, got);
    try t.expect(!scene.onCorner(frames[0].rect, .north, got[0]));
    try t.expect(!scene.onCorner(frames[0].rect, .west, got[1]));
}

test "a corridor with no legal column in its own face keeps its column" {
    defer @import("../../kit_test.zig").reset();
    const rng = scene.faceRange(.{ .x = 5, .y = 0, .w = 2, .h = 3 }, .north);
    try t.expect(rng.hi < rng.lo);
    try t.expectEqualSlices(i32, &.{ 6, 6 }, try resolve(&.{ req(.north, 6, 4, 8, 3), req(.north, 6, rng.lo, rng.hi, 4) }, &one(0, 0, 12, 8)));
}

test "a slide that would drive the approach run through a node box is refused" {
    defer @import("../../kit_test.zig").reset();
    const frames = one(0, 10, 14, 12);
    const t1: Rect = .{ .x = 4, .y = 12, .w = 6, .h = 3 };
    const t2: Rect = .{ .x = 4, .y = 17, .w = 6, .h = 3 };
    const src: Rect = .{ .x = 4, .y = 0, .w = 6, .h = 3 };
    const pends = [_]types.Pending{ pend(.south, .{ 0, src, null }, .{ 1, t1, 1 }), pend(.south, .{ 0, src, null }, .{ 2, t2, 1 }) };
    const got = try discipline(&pends, &frames, &.{ placed(0, src, null), placed(1, t1, 1), placed(2, t2, 1) });
    try t.expectEqual(.{ 7, 7, 3 }, .{ got[0].end.x, got[1].end.x, scene.portOffset(t2, .north, got[1].end.x) });

    const open = try discipline(&pends, &frames, &.{ placed(0, src, null), placed(2, t2, 1) });
    try t.expectEqual(.{ 7, 8, 4 }, .{ open[0].end.x, open[1].end.x, scene.portOffset(t2, .north, open[1].end.x) });
    for (open) |p| try t.expectEqual(@as(u32, 3), scene.portOffset(src, .south, p.start.x));
}

test "the node-clearance run is read along the face's own axis" {
    defer @import("../../kit_test.zig").reset();
    const frames = one(10, 0, 14, 14);
    const n1: Rect = .{ .x = 12, .y = 2, .w = 4, .h = 6 };
    const n2: Rect = .{ .x = 18, .y = 2, .w = 4, .h = 6 };
    const src: Rect = .{ .x = 0, .y = 2, .w = 4, .h = 6 };
    const pends = [_]types.Pending{ pend(.east, .{ 0, src, null }, .{ 1, n1, 1 }), pend(.east, .{ 0, src, null }, .{ 2, n2, 1 }) };
    const open = try discipline(&pends, &frames, &.{ placed(0, src, null), placed(2, n2, 1) });
    try t.expect(open[0].end.y != open[1].end.y);
    const blocked = try discipline(&pends, &frames, &.{ placed(0, src, null), placed(1, n1, 1), placed(2, n2, 1) });
    try t.expectEqual(blocked[0].end.y, blocked[1].end.y);
}

test "both endpoints inside one drawn frame cross no border and never slide" {
    defer @import("../../kit_test.zig").reset();
    const r1: Rect = .{ .x = 4, .y = 2, .w = 6, .h = 3 };
    const r2: Rect = .{ .x = 4, .y = 7, .w = 6, .h = 3 };
    const got = try discipline(&.{ pend(.south, .{ 1, r1, 1 }, .{ 2, r2, 1 }), pend(.north, .{ 2, r2, 1 }, .{ 1, r1, 1 }) }, &one(0, 0, 14, 12), &.{});
    for (got) |g| {
        try t.expectEqual(.{ 7, 7 }, .{ g.start.x, g.end.x });
    }
}

test "drawnFrame walks through synthetic packing frames to the drawn one" {
    defer @import("../../kit_test.zig").reset();
    const frames = [_]Frame{
        one(0, 0, 14, 12)[0],
        .{ .id = 2, .rect = .{ .x = 2, .y = 2, .w = 8, .h = 6 }, .parent_id = 1, .label = "", .depth = 1, .synthetic = true },
    };
    try t.expectEqual(@as(?sketch.ClusterId, 1), scene.drawnFrame(&frames, placed(5, .{ .x = 3, .y = 3, .w = 4, .h = 3 }, 2)));
    try t.expectEqual(@as(?sketch.ClusterId, null), scene.drawnFrame(&frames, placed(6, .{ .x = 20, .y = 0, .w = 4, .h = 3 }, null)));
}

test "a descent escaping a frame wall leaves the frame instead of stepping inside it" {
    defer @import("../../kit_test.zig").reset();
    const frames = one(11, 3, 12, 11);
    const placements = [_]Placed{
        placed(0, .{ .x = 4, .y = 0, .w = 6, .h = 3 }, null),
        placed(1, .{ .x = 4, .y = 16, .w = 6, .h = 3 }, null),
        placed(2, .{ .x = 0, .y = 4, .w = 10, .h = 9 }, null),
    };
    try t.expectEqual(@as(i32, 11), sketch_clearance.clearLine(false, 7, 3, 15, &placements, 0, 1, .{ .margin = true }));
    try t.expectEqual(@as(i32, 10), scene.descentColumn(7, 3, 15, .{ .placements = &placements, .clusters = &frames }, 0, 1, .{}));

    const inner = [_]Placed{ placements[0], placed(1, .{ .x = 13, .y = 8, .w = 6, .h = 3 }, 1), placements[2] };
    const held = scene.descentColumn(16, 3, 15, .{ .placements = &inner, .clusters = &frames }, 0, 1, .{});
    try t.expect(held > 11 and held < 22);
}

fn span(exit: sketch.Dir4, start: sketch.Point, end: sketch.Point) types.Pending {
    var p = pend(exit, .{ 10, .{ .x = 0, .y = 0, .w = 4, .h = 3 }, null }, .{ 11, .{ .x = 0, .y = 20, .w = 4, .h = 3 }, null });
    p.start = start;
    p.end = end;
    return p;
}

test "bounds run from the exit port to the entry port along the flow, a jog is clamped inside them, and a north exit resets below the target" {
    defer @import("../../kit_test.zig").reset();
    var p = span(.south, .{ .x = 1, .y = 2 }, .{ .x = 5, .y = 20 });
    var back = span(.north, .{ .x = 1, .y = 20 }, .{ .x = 5, .y = 2 });
    try t.expectEqual(.{ [2]i32{ 2, 20 }, [2]i32{ 2, 20 } }, .{ p.bounds(), back.bounds() });
    try t.expectEqual([2]i32{ 3, 30 }, span(.east, .{ .x = 3, .y = 1 }, .{ .x = 30, .y = 4 }).bounds());
    try t.expectEqual([2]i32{ 3, 30 }, span(.west, .{ .x = 30, .y = 1 }, .{ .x = 3, .y = 4 }).bounds());

    try t.expectEqual(@as(?i32, null), p.clampedJog());
    for ([_]i32{ 0, 99, 11 }, [_]i32{ 3, 19, 11 }) |jog, clamped| {
        p.jog = jog;
        try t.expectEqual(@as(?i32, clamped), p.clampedJog());
    }
    back.to_box = .{ .x = 0, .y = 0, .w = 4, .h = 3 };
    back.jog = 7;
    back.resetJog();
    try t.expectEqual(.{ @as(?i32, 4), @as(?i32, null) }, .{ back.pref, back.jog });
}

fn crossing(id: u32, from: u32, to: u32, kind: sketch.EdgeKind) Crossing {
    return .{ .id = id, .from = from, .to = to, .kind = kind, .arrow_from = .none, .arrow_to = .filled, .label = null };
}

fn into9(id: sketch.EdgeId, from: sketch.NodeId, poly: []const Pt) sketch.EdgePath {
    return kit.makeEdge(id, poly, .{ .from = from, .to = 9, .sides = .{ .south, .north }, .offsets = .{ 1, 3 } });
}

test "groups are the pivot's crossings in input order, two or more, without self-loops or invisible ones" {
    defer @import("../../kit_test.zig").reset();
    const crossings = [_]Crossing{
        crossing(0, 1, 5, .solid),     crossing(1, 2, 6, .solid),  crossing(2, 1, 7, .solid), crossing(3, 1, 1, .solid),
        crossing(4, 1, 8, .invisible), crossing(5, 2, 9, .dotted), crossing(6, 3, 5, .solid),
    };
    const out = try bridge_fans.groups(kit.arena(), &crossings, .source);
    try t.expectEqual(@as(usize, 2), out.len);
    try t.expectEqualSlices(usize, &.{ 0, 2 }, out[0]);
    try t.expectEqualSlices(usize, &.{ 1, 5 }, out[1]);
    const into = try bridge_fans.groups(kit.arena(), &crossings, .target);
    try t.expectEqual(@as(usize, 1), into.len);
    try t.expectEqualSlices(usize, &.{ 0, 6 }, into[0]);
}

test "a fan groups crossings of one sharing group, and a crossing in none joins no fan" {
    defer @import("../../kit_test.zig").reset();
    var crossings = [_]Crossing{ crossing(0, 1, 5, .solid), crossing(1, 1, 6, .solid), crossing(2, 1, 7, .solid), crossing(3, 1, 8, .solid), crossing(4, 1, 9, .solid) };
    for ([_]usize{ 1, 2, 3, 4 }, [_]?u8{ 2, null, 2, null }) |i, key| crossings[i].share_key = key;
    const out = try bridge_fans.groups(kit.arena(), &crossings, .source);
    try t.expectEqual(@as(usize, 1), out.len);
    try t.expectEqualSlices(usize, &.{ 1, 3 }, out[0]);
}

test "a licensed cross-border fan-in with no routed geometry records not selected; a mixed one records the refusal" {
    defer @import("../../kit_test.zig").reset();
    const a = kit.arena();
    const crossings = [_]Crossing{ crossing(4, 1, 9, .solid), crossing(5, 2, 9, .solid), crossing(6, 3, 8, .solid) };
    const routed = [_]sketch.EdgePath{ into9(4, 1, &.{}), into9(5, 2, &.{}), kit.makeEdge(6, &.{}, .{ .from = 3, .to = 8, .sides = .{ .south, .north }, .offsets = .{ 1, 0 } }) };

    const bundles = try bridge_fans.plan(a, &crossings, &routed);
    try t.expectEqual(.{ 0, 3 }, .{ bundles.selected_bundles.len, bundles.memberships.len });
    const licensed = bundles.memberships[0].target.?;
    try t.expect(licensed == .independent);
    try t.expectEqual(ledger.IndependentReason.not_selected, licensed.independent.reason);
    try t.expectEqual(licensed.independent.candidate_bundle, bundles.memberships[1].target.?.independent.candidate_bundle);
    try t.expect(bundles.memberships[0].source == null);
    try t.expect(bundles.memberships[2].source == null and bundles.memberships[2].target == null);

    var mixed = crossings;
    mixed[1].arrow_to = .circle;
    const refused = try bridge_fans.plan(a, &mixed, &routed);
    try t.expectEqual(.{ @as(usize, 0), ledger.IndependentReason.licence_refused }, .{ refused.selected_bundles.len, refused.memberships[0].target.?.independent.reason });
}

test "a licensed cross-border fan-in whose members join on one rail from the target port records a selected bundle; re-contact past the rail stays not selected" {
    defer @import("../../kit_test.zig").reset();
    const a = kit.arena();
    const crossings = [_]Crossing{ crossing(4, 1, 9, .solid), crossing(5, 2, 9, .solid), crossing(6, 3, 9, .solid) };
    const routed = [_]sketch.EdgePath{
        into9(4, 1, &.{ .{ .x = 2, .y = 0 }, .{ .x = 2, .y = 4 }, .{ .x = 10, .y = 4 }, .{ .x = 10, .y = 9 } }),
        into9(5, 2, &.{ .{ .x = 10, .y = 0 }, .{ .x = 10, .y = 9 } }),
        into9(6, 3, &.{ .{ .x = 18, .y = 0 }, .{ .x = 18, .y = 4 }, .{ .x = 10, .y = 4 }, .{ .x = 10, .y = 9 } }),
    };
    const bundles = try bridge_fans.plan(a, &crossings, &routed);
    try t.expectEqual(@as(usize, 1), bundles.selected_bundles.len);
    try t.expectEqualSlices(ledger.EdgeId, &.{ 4, 5, 6 }, bundles.selected_bundles[0].members);
    for (bundles.memberships) |m| {
        try t.expectEqual(ledger.MembershipDisposition{ .selected = 0 }, m.target.?);
        try t.expect(m.source == null);
    }

    var touching = routed;
    touching[2] = into9(6, 3, &.{ .{ .x = 4, .y = 0 }, .{ .x = 4, .y = 2 }, .{ .x = 2, .y = 2 }, .{ .x = 2, .y = 3 }, .{ .x = 18, .y = 3 }, .{ .x = 18, .y = 4 }, .{ .x = 10, .y = 4 }, .{ .x = 10, .y = 9 } });
    const stays = try bridge_fans.plan(a, &crossings, &touching);
    try t.expectEqual(.{ @as(usize, 0), ledger.IndependentReason.not_selected }, .{ stays.selected_bundles.len, stays.memberships[0].target.?.independent.reason });
}

test "a crossing the router skipped takes no membership row" {
    defer @import("../../kit_test.zig").reset();
    const bundles = try bridge_fans.plan(kit.arena(), &.{ crossing(0, 1, 9, .solid), crossing(1, 2, 9, .solid) }, &.{into9(0, 1, &.{})});
    try t.expectEqual(.{ 1, 0 }, .{ bundles.memberships.len, bundles.memberships[0].edge });
}

test "realizedRail accepts a shared stem with disjoint tails and refuses re-contact" {
    defer @import("../../kit_test.zig").reset();
    const a = kit.arena();
    const stem_west = [_]Pt{ .{ .x = 10, .y = 0 }, .{ .x = 10, .y = 4 }, .{ .x = 2, .y = 4 }, .{ .x = 2, .y = 9 } };
    const stem_east = [_]Pt{ .{ .x = 10, .y = 0 }, .{ .x = 10, .y = 4 }, .{ .x = 16, .y = 4 }, .{ .x = 16, .y = 9 } };
    try t.expect(try bridge_fans.realizedRail(a, &.{ &stem_west, &stem_east }, .source));
    try t.expect(!try bridge_fans.realizedRail(a, &.{ &stem_west, &stem_east }, .target));
    try t.expect(!try bridge_fans.realizedRail(a, &.{ &stem_west, &.{ .{ .x = 11, .y = 0 }, .{ .x = 11, .y = 9 } } }, .source));
    const recross = [_]Pt{ .{ .x = 10, .y = 0 }, .{ .x = 10, .y = 4 }, .{ .x = 16, .y = 4 }, .{ .x = 16, .y = 6 }, .{ .x = 2, .y = 6 }, .{ .x = 2, .y = 8 } };
    try t.expect(!try bridge_fans.realizedRail(a, &.{ &stem_west, &recross }, .source));
    const from_west = [_]Pt{ .{ .x = 2, .y = 0 }, .{ .x = 2, .y = 4 }, .{ .x = 10, .y = 4 }, .{ .x = 10, .y = 9 } };
    const from_east = [_]Pt{ .{ .x = 16, .y = 0 }, .{ .x = 16, .y = 4 }, .{ .x = 10, .y = 4 }, .{ .x = 10, .y = 9 } };
    try t.expect(!try bridge_fans.realizedRail(a, &.{ &from_west, &from_east }, .source));
}
