const std = @import("std");
const sketch = @import("../sketch.zig");
const slots = @import("slots.zig");
const settle = @import("slots_settle.zig");

const box: sketch.NodePlacement = .{ .id = 0, .rect = .{ .x = 0, .y = 0, .w = 5, .h = 3 }, .shape = .rect, .lines = &.{"A"}, .cluster_id = null };
const below: sketch.NodePlacement = .{ .id = 1, .rect = .{ .x = 0, .y = 15, .w = 5, .h = 3 }, .shape = .rect, .lines = &.{"B"}, .cluster_id = null };

fn path(id: sketch.EdgeId, pts: []const sketch.Point) sketch.EdgePath {
    const port: sketch.Port = .{ .node = 0, .side = .south, .offset = 2 };
    return .{ .id = id, .from = 0, .to = 1, .polyline = pts, .port_from = port, .port_to = port, .arrow_from = .none, .arrow_to = .none, .label = null, .kind = .solid, .origin = id };
}

fn claim() sketch.Slot {
    return slots.place(0, 0, .{ .node = 0, .text = "1" }, .{ .x = 2, .y = 2 }, .south, false, false);
}

test "a claim the drawn routes keep stays where it was claimed" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const own = path(0, &.{ .{ .x = 2, .y = 2 }, .{ .x = 2, .y = 15 } });
    const out = try settle.settle(arena.allocator(), &.{claim()}, &.{own}, &.{}, &.{ box, below }, false);
    try std.testing.expectEqual(@as(i32, 3), out[0].row);
    try std.testing.expect(out[0].lawful);
}

test "another route through the clearing moves the claim further along its own end run" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const own = path(0, &.{ .{ .x = 2, .y = 2 }, .{ .x = 2, .y = 15 } });
    const other = path(1, &.{ .{ .x = 3, .y = 4 }, .{ .x = 10, .y = 4 } });
    const out = try settle.settle(arena.allocator(), &.{claim()}, &.{ own, other }, &.{}, &.{ box, below }, false);
    try std.testing.expectEqual(@as(i32, 6), out[0].row);
    try std.testing.expectEqual(@as(i32, 3), out[0].first);
    try std.testing.expect(out[0].lawful);
}

test "with no lawful place the claim takes the closest blank place, marked unlawful" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const own = path(0, &.{ .{ .x = 2, .y = 2 }, .{ .x = 2, .y = 15 } });
    const other = path(1, &.{ .{ .x = 4, .y = 3 }, .{ .x = 4, .y = 14 } });
    const out = try settle.settle(arena.allocator(), &.{claim()}, &.{ own, other }, &.{}, &.{ box, below }, false);
    try std.testing.expectEqual(@as(i32, 3), out[0].row);
    try std.testing.expect(!out[0].lawful);
}

test "with no lawful place the blank place closest to the tip wins though another edge touches it" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const own = path(0, &.{ .{ .x = 2, .y = 2 }, .{ .x = 2, .y = 15 } });
    const other = path(1, &.{ .{ .x = 4, .y = 3 }, .{ .x = 4, .y = 8 } });
    const out = try settle.settle(arena.allocator(), &.{claim()}, &.{ own, other }, &.{}, &.{ box, below }, false);
    try std.testing.expectEqual(@as(i32, 3), out[0].row);
    try std.testing.expect(!out[0].lawful);
}

test "a decorated end run too short past its decoration puts the label beside the decoration" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const near: sketch.NodePlacement = .{ .id = 1, .rect = .{ .x = 0, .y = 5, .w = 5, .h = 3 }, .shape = .rect, .lines = &.{"B"}, .cluster_id = null };
    const own = path(0, &.{ .{ .x = 2, .y = 2 }, .{ .x = 2, .y = 4 } });
    const decorated = slots.place(0, 0, .{ .node = 0, .text = "1" }, .{ .x = 2, .y = 2 }, .south, true, false);
    const out = try settle.settle(arena.allocator(), &.{decorated}, &.{own}, &.{}, &.{ box, near }, false);
    try std.testing.expectEqual(@as(usize, 1), out.len);
    try std.testing.expectEqual(@as(i32, 3), out[0].row);
    try std.testing.expectEqual(@as(i32, 3), out[0].first);
    try std.testing.expect(!out[0].lawful);
}

test "a vertical end run that turns at its tip puts the label past the turn" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const own = path(0, &.{ .{ .x = 2, .y = 2 }, .{ .x = 2, .y = 3 }, .{ .x = 12, .y = 3 }, .{ .x = 12, .y = 15 } });
    const out = try settle.settle(arena.allocator(), &.{claim()}, &.{own}, &.{}, &.{ box, below }, false);
    try std.testing.expectEqual(@as(i32, 4), out[0].row);
    try std.testing.expectEqual(@as(i32, 2), out[0].first);
    try std.testing.expect(!out[0].lawful);
}

test "with no blank place left the claim is omitted, so no ink is written over" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const own = path(0, &.{ .{ .x = 2, .y = 2 }, .{ .x = 2, .y = 15 } });
    const other = path(1, &.{ .{ .x = 3, .y = 3 }, .{ .x = 3, .y = 14 } });
    const out = try settle.settle(arena.allocator(), &.{claim()}, &.{ own, other }, &.{}, &.{ box, below }, false);
    try std.testing.expectEqual(@as(usize, 0), out.len);
}

test "a route drawn later through the label's cells omits the claim; one beside it makes it unlawful" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const own = path(0, &.{ .{ .x = 2, .y = 2 }, .{ .x = 2, .y = 15 } });
    const through = path(1, &.{ .{ .x = 3, .y = 3 }, .{ .x = 10, .y = 3 } });
    const beside = path(1, &.{ .{ .x = 4, .y = 3 }, .{ .x = 10, .y = 3 } });
    const a = arena.allocator();
    try std.testing.expectEqual(@as(usize, 0), (try settle.standing(a, &.{claim()}, &.{ own, through }, &.{}, &.{ box, below }, &.{})).len);
    const kept = try settle.standing(a, &.{claim()}, &.{ own, beside }, &.{}, &.{ box, below }, &.{});
    try std.testing.expectEqual(@as(usize, 1), kept.len);
    try std.testing.expect(!kept[0].lawful);
}

test "a route that ends at the tip, running on or turning there, holds the label under the tip" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const right: sketch.NodePlacement = .{ .id = 0, .rect = .{ .x = 10, .y = 0, .w = 5, .h = 3 }, .shape = .rect, .lines = &.{"A"}, .cluster_id = null };
    const s = slots.place(0, 0, .{ .node = 0, .text = "e1" }, .{ .x = 10, .y = 1 }, .west, false, false);
    const on = path(0, &.{ .{ .x = 9, .y = 1 }, .{ .x = 7, .y = 1 }, .{ .x = 7, .y = 10 } });
    const turning = path(0, &.{ .{ .x = 9, .y = 1 }, .{ .x = 9, .y = -6 } });
    for ([2]sketch.EdgePath{ on, turning }) |own| {
        const out = try settle.settle(arena.allocator(), &.{s}, &.{own}, &.{}, &.{right}, false);
        try std.testing.expectEqual(@as(usize, 1), out.len);
        try std.testing.expectEqual(sketch.SlotPlace.border, out[0].place);
        try std.testing.expectEqual(@as(i32, 2), out[0].row);
        try std.testing.expectEqual(@as(i32, 9), out[0].first);
        try std.testing.expect(out[0].lawful);
    }
}
