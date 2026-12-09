const std = @import("std");
const kit = @import("../../kit_test.zig");
const sketch = @import("../sketch.zig");
const split_mod = @import("split.zig");
const entry_inset = @import("entry_inset.zig");

const t = std.testing;
const Arrival = split_mod.Arrival;
const Departure = split_mod.Departure;
const super: split_mod.SuperNode = .{ .outer_node = 0, .cluster_id = 7, .child_piece = 1, .synthetic = false };
const nodes = [_]sketch.NodePlacement{ kit.mkPlacementIn(100, .{ .x = 0, .y = 0, .w = 6, .h = 3 }, null), kit.mkPlacementIn(101, .{ .x = 0, .y = 5, .w = 6, .h = 3 }, null) };

fn inset(arrivals: []const Arrival, departures: []const Departure, over: split_mod.SuperNode, placed: []const sketch.NodePlacement) entry_inset.EntryInset {
    var s = kit.emptySketch(20, 20, .TD);
    s.nodes = placed;
    return entry_inset.entryArrivalInset(arrivals, departures, over, 0, s);
}

fn arriving(arrivals: []const Arrival) entry_inset.EntryInset {
    return inset(arrivals, &.{}, super, &nodes);
}

fn leaving(departures: []const Departure) entry_inset.EntryInset {
    return inset(&.{}, departures, super, &nodes);
}

test "entryArrivalInset" {
    defer @import("../../kit_test.zig").reset();
    const top = [_]Arrival{.{ .to = 100, .side = .north, .edge = 0 }};
    const hit = arriving(&top);
    try t.expectEqual(.{ 1, 1, 0, 1 }, .{ hit.north, hit.hExtra(), hit.wExtra(), hit.dyExtra() });
    try t.expectEqual(@as(u32, 0), arriving(&.{.{ .to = 101, .side = .north, .edge = 0 }}).hExtra());

    var nested = nodes;
    nested[0].cluster_id = 9;
    try t.expectEqual(@as(u32, 0), inset(&top, &.{}, super, &nested).hExtra());
    var syn = super;
    syn.synthetic = true;
    try t.expectEqual(@as(u32, 0), inset(&top, &.{}, syn, &nodes).hExtra());

    const lr = arriving(&.{.{ .to = 100, .side = .west, .edge = 0 }});
    try t.expectEqual(.{ 1, 1, 0, 1 }, .{ lr.west, lr.wExtra(), lr.hExtra(), lr.dxExtra() });
    try t.expectEqual(@as(i32, 0), lr.dyExtra());
    const both = arriving(&.{ top[0], .{ .to = 100, .side = .west, .edge = 0 } });
    try t.expectEqual(.{ 1, 1 }, .{ both.hExtra(), both.wExtra() });
}

test "entryArrivalInset: a crossing leg's label width becomes run room inside the frame" {
    defer @import("../../kit_test.zig").reset();
    const td = inset(&.{.{ .to = 100, .side = .north, .label_w = 8, .edge = 0 }}, &.{.{ .from = 101, .side = .south, .label_w = 8, .edge = 0 }}, super, &nodes);
    try t.expectEqual(.{ 3, 2, 0 }, .{ td.north, td.south, td.wExtra() });
    const spill = arriving(&.{.{ .to = 100, .side = .north, .label_w = 20, .edge = 0 }});
    try t.expectEqual(.{ @as(u32, 6), spill.west }, .{ spill.west, spill.east });
    try t.expectEqual(@as(u32, 0), leaving(&.{.{ .from = 100, .side = .south, .label_w = 8, .edge = 0 }}).south);
    try t.expectEqual(@as(u32, 3), arriving(&.{ .{ .to = 100, .side = .north, .label_w = 8, .edge = 0 }, .{ .to = 101, .side = .north, .edge = 0 } }).north);
    try t.expectEqual(@as(u32, 10), arriving(&.{.{ .to = 100, .side = .west, .label_w = 8, .edge = 0 }}).west);
}

test "entryArrivalInset: an end label gets its run past the mark and one clear cell from the frame" {
    defer @import("../../kit_test.zig").reset();
    try t.expectEqual(@as(u32, 1), arriving(&.{.{ .to = 100, .side = .north, .edge = 0 }}).north);
    try t.expectEqual(@as(u32, 2), arriving(&.{.{ .to = 100, .side = .north, .end_w = 2, .edge = 0 }}).north);
    try t.expectEqual(@as(u32, 1), arriving(&.{.{ .to = 100, .side = .north, .end_w = 2, .head = false, .edge = 0 }}).north);
    try t.expectEqual(@as(u32, 1), leaving(&.{.{ .from = 101, .side = .south, .end_w = 1, .edge = 0 }}).south);
    try t.expectEqual(@as(u32, 2), leaving(&.{.{ .from = 101, .side = .south, .end_w = 1, .tail = true, .edge = 0 }}).south);
    try t.expectEqual(@as(u32, 4), arriving(&.{.{ .to = 100, .side = .west, .end_w = 5, .edge = 0 }}).west);
}
