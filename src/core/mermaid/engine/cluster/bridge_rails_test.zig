const std = @import("std");
const kit = @import("../../kit_test.zig");
const sketch = @import("../sketch.zig");
const bridge_rails = @import("bridge_rails.zig");

const Pt = sketch.Point;

test "realizedRail accepts a shared stem with disjoint tails and refuses re-contact" {
    const a = kit.arena();

    const stem_west = [_]Pt{ .{ .x = 10, .y = 0 }, .{ .x = 10, .y = 4 }, .{ .x = 2, .y = 4 }, .{ .x = 2, .y = 9 } };
    const stem_east = [_]Pt{ .{ .x = 10, .y = 0 }, .{ .x = 10, .y = 4 }, .{ .x = 16, .y = 4 }, .{ .x = 16, .y = 9 } };
    var pa = kit.makeEdge(0, &stem_west, .{ .sides = .{ .south, .north } });
    var pb = kit.makeEdge(0, &stem_east, .{ .sides = .{ .south, .north } });
    try std.testing.expect(try bridge_rails.realizedRail(a, &.{ pa, pb }, .source));
    try std.testing.expect(!try bridge_rails.realizedRail(a, &.{ pa, pb }, .target));

    const other = [_]Pt{ .{ .x = 11, .y = 0 }, .{ .x = 11, .y = 9 } };
    pb = kit.makeEdge(0, &other, .{ .sides = .{ .south, .north } });
    try std.testing.expect(!try bridge_rails.realizedRail(a, &.{ pa, pb }, .source));

    const recross = [_]Pt{ .{ .x = 10, .y = 0 }, .{ .x = 10, .y = 4 }, .{ .x = 16, .y = 4 }, .{ .x = 16, .y = 6 }, .{ .x = 2, .y = 6 }, .{ .x = 2, .y = 8 } };
    pa = kit.makeEdge(0, &stem_west, .{ .sides = .{ .south, .north } });
    pb = kit.makeEdge(0, &recross, .{ .sides = .{ .south, .north } });
    try std.testing.expect(!try bridge_rails.realizedRail(a, &.{ pa, pb }, .source));

    const from_west = [_]Pt{ .{ .x = 2, .y = 0 }, .{ .x = 2, .y = 4 }, .{ .x = 10, .y = 4 }, .{ .x = 10, .y = 9 } };
    const from_east = [_]Pt{ .{ .x = 16, .y = 0 }, .{ .x = 16, .y = 4 }, .{ .x = 10, .y = 4 }, .{ .x = 10, .y = 9 } };
    try std.testing.expect(!try bridge_rails.realizedRail(a, &.{ kit.makeEdge(0, &from_west, .{ .sides = .{ .south, .north } }), kit.makeEdge(0, &from_east, .{ .sides = .{ .south, .north } }) }, .source));
}

