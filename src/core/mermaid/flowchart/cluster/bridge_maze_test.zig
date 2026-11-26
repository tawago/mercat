const std = @import("std");
const sketch = @import("../sketch.zig");
const bridges = @import("bridges.zig");

const Pt = sketch.Point;
const Crossing = bridges.Crossing;

fn box(id: sketch.NodeId, x: i32, y: i32, w: u32, h: u32, cluster: ?sketch.ClusterId) sketch.NodePlacement {
    return .{ .id = id, .rect = .{ .x = x, .y = y, .w = w, .h = h }, .shape = .rect, .lines = &.{"N"}, .cluster_id = cluster };
}

fn frame(id: sketch.ClusterId, x: i32, y: i32, w: u32, h: u32, label: []const u8) sketch.ClusterFrame {
    return .{ .id = id, .rect = .{ .x = x, .y = y, .w = w, .h = h }, .parent_id = null, .label = label, .depth = 0 };
}

fn crossing(id: sketch.EdgeId, from: sketch.NodeId, to: sketch.NodeId, private: bool) Crossing {
    return .{ .id = id, .from = from, .to = to, .kind = .solid, .arrow_from = .none, .arrow_to = .filled, .label = null, .private = private };
}

const Pass = enum { across, along, turn, end };

/// Every cell of `poly`, with how the line passes it.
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

/// Cells two lines share other than by one crossing the other straight.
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

/// Cells of `path` that lie in a box other than its two ends.
fn throughBoxes(a: std.mem.Allocator, path: sketch.EdgePath, placements: []const sketch.NodePlacement) !usize {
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
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const placements = [_]sketch.NodePlacement{
        box(0, 6, 0, 7, 3, null),
        box(1, 4, 7, 10, 3, 0),
        box(2, 5, 12, 8, 3, 0),
    };
    const clusters = [_]sketch.ClusterFrame{frame(0, 0, 5, 18, 12, "Core")};
    const inner = [_]sketch.EdgePath{.{
        .id = 0,
        .from = 1,
        .to = 2,
        .polyline = &.{ .{ .x = 9, .y = 9 }, .{ .x = 9, .y = 12 } },
        .port_from = .{ .node = 1, .side = .south, .offset = 5 },
        .port_to = .{ .node = 2, .side = .north, .offset = 4 },
        .arrow_from = .none,
        .arrow_to = .filled,
        .label = null,
        .kind = .solid,
    }};
    const map = [_]sketch.NodeId{ 0, 1, 2 };
    const edges = try bridges.route(a, &.{crossing(0, 0, 2, true)}, &placements, &clusters, &.{}, &inner, .TD, &map, .plain);
    try std.testing.expectEqual(@as(usize, 0), try throughBoxes(a, edges[0], &placements));
    const both = [_]sketch.EdgePath{ inner[0], edges[0] };
    try std.testing.expectEqual(@as(usize, 0), try meets(a, &both));
}

test "private crossings into a face too short for them all take ports of their own, in the order of their far boxes" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const placements = [_]sketch.NodePlacement{
        box(0, 0, 0, 4, 3, null),
        box(1, 5, 0, 4, 3, null),
        box(2, 10, 0, 4, 3, null),
        box(3, 15, 0, 4, 3, null),
        box(4, 7, 8, 5, 3, 0),
    };
    const clusters = [_]sketch.ClusterFrame{frame(0, 0, 4, 19, 9, "X")};
    const map = [_]sketch.NodeId{ 0, 1, 2, 3, 4 };
    const crossings = [_]Crossing{ crossing(0, 2, 4, true), crossing(1, 0, 4, true), crossing(2, 3, 4, true), crossing(3, 1, 4, true) };
    const edges = try bridges.route(a, &crossings, &placements, &clusters, &.{}, &.{}, .TD, &map, .plain);
    try std.testing.expectEqual(@as(usize, 0), try meets(a, edges));
    for (edges, 0..) |e, i| {
        const n = e.polyline.len;
        const last = e.polyline[n - 1];
        const before = e.polyline[n - 2];
        try std.testing.expect(@abs(last.x - before.x) + @abs(last.y - before.y) >= 3);
        try std.testing.expectEqual(@as(usize, 0), try throughBoxes(a, e, &placements));
        for (edges[i + 1 ..]) |o| {
            try std.testing.expect(e.port_to.side != o.port_to.side or e.port_to.offset != o.port_to.offset);
            if (e.port_to.side != .north or o.port_to.side != .north) continue;
            try std.testing.expectEqual(e.from < o.from, e.port_to.offset < o.port_to.offset);
        }
    }
}

test "level private crossings out of a box with one free cell on that face take ports of their own" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const placements = [_]sketch.NodePlacement{
        box(0, 4, 4, 5, 3, 0),
        box(1, 22, 2, 5, 3, 1),
        box(2, 22, 6, 5, 3, 1),
    };
    const clusters = [_]sketch.ClusterFrame{ frame(0, 0, 1, 13, 9, "X"), frame(1, 17, 0, 14, 11, "Y") };
    const map = [_]sketch.NodeId{ 0, 1, 2 };
    const crossings = [_]Crossing{ crossing(0, 0, 1, true), crossing(1, 0, 2, true) };
    const edges = try bridges.route(a, &crossings, &placements, &clusters, &.{}, &.{}, .LR, &map, .plain);
    try std.testing.expectEqual(@as(usize, 0), try meets(a, edges));
    try std.testing.expect(edges[0].port_from.side != edges[1].port_from.side or edges[0].port_from.offset != edges[1].port_from.offset);
    for (edges) |e| try std.testing.expectEqual(@as(usize, 0), try throughBoxes(a, e, &placements));
}

test "a private crossing passes a frame clear of its title and of its corners" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const placements = [_]sketch.NodePlacement{
        box(0, 3, 0, 5, 3, null),
        box(1, 3, 8, 5, 3, 0),
    };
    const clusters = [_]sketch.ClusterFrame{frame(0, 0, 5, 16, 8, "Domain")};
    const map = [_]sketch.NodeId{ 0, 1 };
    const edges = try bridges.route(a, &.{crossing(0, 0, 1, true)}, &placements, &clusters, &.{}, &.{}, .TD, &map, .plain);
    var cells = try cellsOf(a, edges[0].polyline);
    var crossed: usize = 0;
    var it = cells.iterator();
    while (it.next()) |e| {
        const p = e.key_ptr.*;
        const on_top = p.y == 5 and p.x >= 0 and p.x < 16;
        const on_side = (p.x == 0 or p.x == 15) and p.y >= 5 and p.y < 13;
        if (!on_top and !on_side) continue;
        crossed += 1;
        try std.testing.expect(e.value_ptr.* == .along or e.value_ptr.* == .across);
        if (on_top) try std.testing.expect(p.x >= 10 and p.x <= 13);
        if (on_side) try std.testing.expect(p.y > 6 and p.y < 11);
    }
    try std.testing.expectEqual(@as(usize, 1), crossed);
}

test "a private crossing with an end label keeps a straight run for it past its head" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const placements = [_]sketch.NodePlacement{
        box(0, 0, 0, 5, 3, null),
        box(1, 10, 6, 7, 3, null),
    };
    const map = [_]sketch.NodeId{ 0, 1 };
    var c = crossing(0, 0, 1, true);
    const bare = (try bridges.route(a, &.{c}, &placements, &.{}, &.{}, &.{}, .TD, &map, .plain))[0];
    try std.testing.expectEqual(sketch.Dir4.north, bare.port_to.side);
    try std.testing.expectEqual(@as(i32, 3), bare.polyline[bare.polyline.len - 1].y - bare.polyline[bare.polyline.len - 2].y);

    c.end_w = .{ 0, 4 };
    const labelled = (try bridges.route(a, &.{c}, &placements, &.{}, &.{}, &.{}, .TD, &map, .plain))[0];
    const last = labelled.polyline[labelled.polyline.len - 1];
    const before = labelled.polyline[labelled.polyline.len - 2];
    try std.testing.expectEqual(sketch.Dir4.west, labelled.port_to.side);
    try std.testing.expect(last.x - before.x >= 7);
}
