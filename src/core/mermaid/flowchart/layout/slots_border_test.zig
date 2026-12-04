const std = @import("std");
const sketch = @import("../sketch.zig");
const border = @import("slots_border.zig");

fn ordinary(port: sketch.Point, step: sketch.Point, text: []const u8) sketch.Slot {
    return .{ .edge = 0, .end = 1, .node = 1, .text = text, .port = port, .step = step, .first_host = 1, .last_host = 1, .row = 0, .first = 0, .last = 0 };
}

const box: sketch.NodePlacement = .{ .id = 1, .rect = .{ .x = 10, .y = 0, .w = 5, .h = 3 }, .shape = .rect, .lines = &.{"B"}, .cluster_id = null };

test "at a left face the first display cell stands under the tip and the rest runs over the bottom outline" {
    const s = border.place(ordinary(.{ .x = 10, .y = 1 }, .{ .x = -1, .y = 0 }, "1..*"), false);
    try std.testing.expectEqual(sketch.SlotPlace.border, s.place);
    try std.testing.expectEqual(@as(i32, 2), s.row);
    try std.testing.expectEqual(@as(i32, 9), s.first);
    try std.testing.expectEqual(@as(i32, 12), s.last);
    try std.testing.expect(border.fits(s, box, &.{}, false));
}

test "at a right face the last display cell stands under the tip" {
    const right: sketch.NodePlacement = .{ .id = 1, .rect = .{ .x = 0, .y = 0, .w = 7, .h = 3 }, .shape = .rect, .lines = &.{"A"}, .cluster_id = null };
    const s = border.place(ordinary(.{ .x = 6, .y = 1 }, .{ .x = 1, .y = 0 }, "1..*"), false);
    try std.testing.expectEqual(@as(i32, 7), s.last);
    try std.testing.expectEqual(@as(i32, 4), s.first);
    try std.testing.expect(border.fits(s, right, &.{}, false));
}

test "a border label that would leave its box, cover a port or come near one does not fit" {
    const wide = border.place(ordinary(.{ .x = 10, .y = 1 }, .{ .x = -1, .y = 0 }, "0..many"), false);
    try std.testing.expect(!border.fits(wide, box, &.{}, false));
    const s = border.place(ordinary(.{ .x = 10, .y = 1 }, .{ .x = -1, .y = 0 }, "1..*"), false);
    try std.testing.expect(!border.fits(s, box, &.{.{ .x = 12, .y = 2 }}, false));
    try std.testing.expect(!border.fits(s, box, &.{.{ .x = 13, .y = 2 }}, false));
    try std.testing.expect(border.fits(s, box, &.{.{ .x = 14, .y = 2 }}, false));
}

test "a border label keeps off the box's text and its separators" {
    const tall: sketch.NodePlacement = .{ .id = 1, .rect = .{ .x = 10, .y = 0, .w = 9, .h = 6 }, .shape = .rect, .lines = &.{ "Order", "+id" }, .cluster_id = null, .head_lines = 1, .rules = &.{2} };
    const over_text = border.place(ordinary(.{ .x = 10, .y = 2 }, .{ .x = -1, .y = 0 }, "1..*"), false);
    try std.testing.expect(!border.fits(over_text, tall, &.{}, false));
    const padding = border.place(ordinary(.{ .x = 10, .y = 2 }, .{ .x = -1, .y = 0 }, "1.."), false);
    try std.testing.expect(border.fits(padding, tall, &.{}, false));
    const separator = border.place(ordinary(.{ .x = 10, .y = 1 }, .{ .x = -1, .y = 0 }, "1*"), false);
    try std.testing.expect(!border.fits(separator, tall, &.{}, false));
    const under_tip = border.place(ordinary(.{ .x = 10, .y = 1 }, .{ .x = -1, .y = 0 }, "1"), false);
    try std.testing.expect(border.fits(under_tip, tall, &.{}, false));
}
