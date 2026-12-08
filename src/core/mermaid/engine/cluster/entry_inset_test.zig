const std = @import("std");
const kit = @import("../../kit_test.zig");
const sketch = @import("../sketch.zig");
const split_mod = @import("split.zig");
const entry_inset = @import("entry_inset.zig");

fn tSketch(nodes: []const sketch.NodePlacement) sketch.Sketch {
    return .{ .bbox = .{ .x = 0, .y = 0, .w = 20, .h = 20 }, .direction = .TD, .nodes = nodes, .clusters = &.{}, .edges = &.{}, .rails = &.{}, .diagnostics = &.{}, .budget = .{ .max_width = 20, .rung = 0 } };
}

test "entryArrivalInset" {
    const t = std.testing;
    const super: split_mod.SuperNode = .{ .outer_node = 0, .cluster_id = 7, .child_piece = 1, .synthetic = false };
    const nodes = [_]sketch.NodePlacement{ kit.mkPlacementIn(100, .{ .x = 0, .y = 0, .w = 6, .h = 3 }, null), kit.mkPlacementIn(101, .{ .x = 0, .y = 5, .w = 6, .h = 3 }, null) };
    const s = tSketch(&nodes);

    const arrive_top = [_]split_mod.Arrival{.{ .to = 100, .side = .north, .edge = 0 }};
    const hit = entry_inset.entryArrivalInset(&arrive_top, &.{}, super, 0, s);
    try t.expectEqual(@as(u32, 1), hit.north);
    try t.expectEqual(@as(u32, 1), hit.hExtra());
    try t.expectEqual(@as(u32, 0), hit.wExtra());
    try t.expectEqual(@as(i32, 1), hit.dyExtra());

    const arrive_deep = [_]split_mod.Arrival{.{ .to = 101, .side = .north, .edge = 0 }};
    try t.expectEqual(@as(u32, 0), entry_inset.entryArrivalInset(&arrive_deep, &.{}, super, 0, s).hExtra());

    const nodes_nested = [_]sketch.NodePlacement{ kit.mkPlacementIn(100, .{ .x = 0, .y = 0, .w = 6, .h = 3 }, 9), kit.mkPlacementIn(101, .{ .x = 0, .y = 5, .w = 6, .h = 3 }, null) };
    try t.expectEqual(@as(u32, 0), entry_inset.entryArrivalInset(&arrive_top, &.{}, super, 0, tSketch(&nodes_nested)).hExtra());

    var syn = super;
    syn.synthetic = true;
    try t.expectEqual(@as(u32, 0), entry_inset.entryArrivalInset(&arrive_top, &.{}, syn, 0, s).hExtra());

    const arrive_left = [_]split_mod.Arrival{.{ .to = 100, .side = .west, .edge = 0 }};
    const lr = entry_inset.entryArrivalInset(&arrive_left, &.{}, super, 0, s);
    try t.expectEqual(@as(u32, 1), lr.west);
    try t.expectEqual(@as(u32, 1), lr.wExtra());
    try t.expectEqual(@as(u32, 0), lr.hExtra());
    try t.expectEqual(@as(i32, 1), lr.dxExtra());
    try t.expectEqual(@as(i32, 0), lr.dyExtra());

    const arrive_both = [_]split_mod.Arrival{ .{ .to = 100, .side = .north, .edge = 0 }, .{ .to = 100, .side = .west, .edge = 0 } };
    const both = entry_inset.entryArrivalInset(&arrive_both, &.{}, super, 0, s);
    try t.expectEqual(@as(u32, 1), both.hExtra());
    try t.expectEqual(@as(u32, 1), both.wExtra());
}

test "entryArrivalInset: a crossing leg's label width becomes run room inside the frame" {
    const t = std.testing;
    const super: split_mod.SuperNode = .{ .outer_node = 0, .cluster_id = 7, .child_piece = 1, .synthetic = false };
    const nodes = [_]sketch.NodePlacement{ kit.mkPlacementIn(100, .{ .x = 0, .y = 0, .w = 6, .h = 3 }, null), kit.mkPlacementIn(101, .{ .x = 0, .y = 5, .w = 6, .h = 3 }, null) };
    const s = tSketch(&nodes);

    const enter = [_]split_mod.Arrival{.{ .to = 100, .side = .north, .label_w = 8, .edge = 0 }};
    const leave = [_]split_mod.Departure{.{ .from = 101, .side = .south, .label_w = 8, .edge = 0 }};
    const td = entry_inset.entryArrivalInset(&enter, &leave, super, 0, s);
    try t.expectEqual(@as(u32, 3), td.north);
    try t.expectEqual(@as(u32, 2), td.south);
    try t.expectEqual(@as(u32, 0), td.wExtra());

    const wide = [_]split_mod.Arrival{.{ .to = 100, .side = .north, .label_w = 20, .edge = 0 }};
    const spill = entry_inset.entryArrivalInset(&wide, &.{}, super, 0, s);
    try t.expectEqual(@as(u32, 6), spill.west);
    try t.expectEqual(spill.west, spill.east);

    const deep = [_]split_mod.Departure{.{ .from = 100, .side = .south, .label_w = 8, .edge = 0 }};
    try t.expectEqual(@as(u32, 0), entry_inset.entryArrivalInset(&.{}, &deep, super, 0, s).south);

    const shared = [_]split_mod.Arrival{ .{ .to = 100, .side = .north, .label_w = 8, .edge = 0 }, .{ .to = 101, .side = .north, .edge = 0 } };
    try t.expectEqual(@as(u32, 3), entry_inset.entryArrivalInset(&shared, &.{}, super, 0, s).north);

    const lr = [_]split_mod.Arrival{.{ .to = 100, .side = .west, .label_w = 8, .edge = 0 }};
    try t.expectEqual(@as(u32, 10), entry_inset.entryArrivalInset(&lr, &.{}, super, 0, s).west);
}

test "entryArrivalInset: an end label gets its run past the mark and one clear cell from the frame" {
    const t = std.testing;
    const super: split_mod.SuperNode = .{ .outer_node = 0, .cluster_id = 7, .child_piece = 1, .synthetic = false };
    const nodes = [_]sketch.NodePlacement{ kit.mkPlacementIn(100, .{ .x = 0, .y = 0, .w = 6, .h = 3 }, null), kit.mkPlacementIn(101, .{ .x = 0, .y = 5, .w = 6, .h = 3 }, null) };
    const s = tSketch(&nodes);

    const bare = [_]split_mod.Arrival{.{ .to = 100, .side = .north, .edge = 0 }};
    try t.expectEqual(@as(u32, 1), entry_inset.entryArrivalInset(&bare, &.{}, super, 0, s).north);
    const headed = [_]split_mod.Arrival{.{ .to = 100, .side = .north, .end_w = 2, .edge = 0 }};
    try t.expectEqual(@as(u32, 2), entry_inset.entryArrivalInset(&headed, &.{}, super, 0, s).north);
    const headless = [_]split_mod.Arrival{.{ .to = 100, .side = .north, .end_w = 2, .head = false, .edge = 0 }};
    try t.expectEqual(@as(u32, 1), entry_inset.entryArrivalInset(&headless, &.{}, super, 0, s).north);

    const leave = [_]split_mod.Departure{.{ .from = 101, .side = .south, .end_w = 1, .edge = 0 }};
    try t.expectEqual(@as(u32, 1), entry_inset.entryArrivalInset(&.{}, &leave, super, 0, s).south);
    const marked = [_]split_mod.Departure{.{ .from = 101, .side = .south, .end_w = 1, .tail = true, .edge = 0 }};
    try t.expectEqual(@as(u32, 2), entry_inset.entryArrivalInset(&.{}, &marked, super, 0, s).south);

    const level = [_]split_mod.Arrival{.{ .to = 100, .side = .west, .end_w = 5, .edge = 0 }};
    try t.expectEqual(@as(u32, 4), entry_inset.entryArrivalInset(&level, &.{}, super, 0, s).west);
}
