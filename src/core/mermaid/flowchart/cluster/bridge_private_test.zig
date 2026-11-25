const std = @import("std");
const sketch = @import("../sketch.zig");
const scene = @import("bridge_scene.zig");
const clearance = @import("bridge_clearance.zig");

const Pt = sketch.Point;

const frame = [_]sketch.ClusterFrame{.{ .id = 0, .rect = .{ .x = 0, .y = 10, .w = 20, .h = 10 }, .parent_id = null, .label = "Shapes", .depth = 0 }};

test "a run down through a frame title's name pierces the name; one beside it pierces a blank" {
    const through_name = [_]Pt{ .{ .x = 5, .y = 0 }, .{ .x = 5, .y = 15 } };
    const through_lead = [_]Pt{ .{ .x = 2, .y = 0 }, .{ .x = 2, .y = 15 } };
    const through_trail = [_]Pt{ .{ .x = 9, .y = 0 }, .{ .x = 9, .y = 15 } };
    const past = [_]Pt{ .{ .x = 10, .y = 0 }, .{ .x = 10, .y = 15 } };
    try std.testing.expectEqual(scene.TitlePierces{ .name = 1 }, scene.titlePierces(&through_name, &frame));
    try std.testing.expectEqual(scene.TitlePierces{ .blank = 1 }, scene.titlePierces(&through_lead, &frame));
    try std.testing.expectEqual(scene.TitlePierces{ .blank = 1 }, scene.titlePierces(&through_trail, &frame));
    try std.testing.expectEqual(scene.TitlePierces{}, scene.titlePierces(&past, &frame));
}

test "a crossing next to a port, or one beside another along a run, is crowded" {
    const other = [_][2]Pt{
        .{ .{ .x = 0, .y = 2 }, .{ .x = 9, .y = 2 } },
        .{ .{ .x = 0, .y = 6 }, .{ .x = 9, .y = 6 } },
        .{ .{ .x = 0, .y = 7 }, .{ .x = 9, .y = 7 } },
    };
    const ink: clearance.Obstacles = .{ .runs = &other };
    const near_port = [_]Pt{ .{ .x = 4, .y = 0 }, .{ .x = 4, .y = 4 } };
    const stacked = [_]Pt{ .{ .x = 4, .y = 3 }, .{ .x = 4, .y = 12 } };
    const apart = [_]Pt{ .{ .x = 4, .y = 4 }, .{ .x = 4, .y = 7 }, .{ .x = 12, .y = 7 } };
    try std.testing.expectEqual(@as(u64, 1), scene.crowdedCrossings(&near_port, ink, &.{}));
    try std.testing.expectEqual(@as(u64, 1), scene.crowdedCrossings(&stacked, ink, &.{}));
    try std.testing.expectEqual(@as(u64, 0), scene.crowdedCrossings(&apart, .{ .runs = other[0..1] }, &.{}));
}

test "a crossing right after a frame side is crowded; the frame alone next to a port is not" {
    const other = [_][2]Pt{.{ .{ .x = 0, .y = 11 }, .{ .x = 30, .y = 11 } }};
    const after_frame = [_]Pt{ .{ .x = 4, .y = 5 }, .{ .x = 4, .y = 15 } };
    const frame_only = [_]Pt{ .{ .x = 4, .y = 8 }, .{ .x = 4, .y = 15 } };
    try std.testing.expectEqual(@as(u64, 1), scene.crowdedCrossings(&after_frame, .{ .runs = &other }, &frame));
    try std.testing.expectEqual(@as(u64, 0), scene.crowdedCrossings(&frame_only, .{}, &frame));
}

test "a run one cell inside a frame side runs along it" {
    const hug = [_]Pt{ .{ .x = 1, .y = 5 }, .{ .x = 1, .y = 25 } };
    const clear = [_]Pt{ .{ .x = 2, .y = 5 }, .{ .x = 2, .y = 25 } };
    try std.testing.expectEqual(@as(u64, 7), scene.wallHugs(&hug, &frame));
    try std.testing.expectEqual(@as(u64, 0), scene.wallHugs(&clear, &frame));
}
