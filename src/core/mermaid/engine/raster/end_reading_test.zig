const std = @import("std");
const kit = @import("../../kit_test.zig");
const sketch = @import("../sketch.zig");
const end_reading = @import("end_reading.zig");

const testing = std.testing;

fn path(poly: []const sketch.Point, head: bool) sketch.EdgePath {
    return kit.makeEdge(0, poly, .{ .sides = .{ .south, .north }, .offsets = .{ 2, 2 }, .arrow_to = if (head) .filled else .none });
}

fn drawn(nodes: []const sketch.NodePlacement, edges: []const sketch.EdgePath, side: []const bool) sketch.Sketch {
    return .{ .bbox = .{ .x = 0, .y = 0, .w = 40, .h = 40 }, .direction = .TD, .nodes = nodes, .clusters = &.{}, .edges = edges, .end_side = side, .diagnostics = &.{}, .budget = .{ .max_width = 40, .rung = 0 } };
}

test "an edge the Graph gives no end side has no end reading, so a flowchart's mid labels go where they always went" {
    const nodes = [_]sketch.NodePlacement{ kit.mkPlacement(0, .{ .x = 0, .y = 0, .w = 5, .h = 3 }), kit.mkPlacement(1, .{ .x = 0, .y = 12, .w = 5, .h = 3 }) };
    const poly = [_]sketch.Point{ .{ .x = 2, .y = 2 }, .{ .x = 2, .y = 12 } };
    const edges = [_]sketch.EdgePath{path(&poly, true)};
    try testing.expectEqual(@as(usize, 0), (try end_reading.ends(testing.allocator, drawn(&nodes, &edges, &.{}))).len);
    const off = [_]bool{false};
    try testing.expectEqual(@as(usize, 0), (try end_reading.ends(testing.allocator, drawn(&nodes, &edges, &off))).len);
}

test "right of a vertical end run a text reads as the end from beside the head's base to the nearer half, and never on the other side" {
    const nodes = [_]sketch.NodePlacement{ kit.mkPlacement(0, .{ .x = 0, .y = 0, .w = 5, .h = 3 }), kit.mkPlacement(1, .{ .x = 0, .y = 12, .w = 5, .h = 3 }) };
    const poly = [_]sketch.Point{ .{ .x = 2, .y = 2 }, .{ .x = 2, .y = 12 } };
    const edges = [_]sketch.EdgePath{path(&poly, true)};
    const on = [_]bool{true};
    const ends = try end_reading.ends(testing.allocator, drawn(&nodes, &edges, &on));
    defer testing.allocator.free(ends);
    try testing.expectEqual(@as(usize, 2), ends.len);
    try testing.expect(end_reading.reads(ends, 3, 3, 1));
    try testing.expect(end_reading.reads(ends, 3, 6, 4));
    try testing.expect(!end_reading.reads(ends, 3, 7, 1));
    try testing.expect(end_reading.reads(ends, 3, 10, 1));
    try testing.expect(!end_reading.reads(ends, 3, 11, 1));
    try testing.expect(!end_reading.reads(ends, -3, 6, 4));
    try testing.expect(!end_reading.reads(ends, 4, 6, 1));
}

test "below a horizontal end run a text reads as the end where a cell stands under a host cell, and under the tip by its first cell at a left face and its last at a right face" {
    const nodes = [_]sketch.NodePlacement{ kit.mkPlacement(0, .{ .x = 0, .y = 0, .w = 5, .h = 3 }), kit.mkPlacement(1, .{ .x = 20, .y = 0, .w = 5, .h = 3 }) };
    const poly = [_]sketch.Point{ .{ .x = 4, .y = 1 }, .{ .x = 20, .y = 1 } };
    var edge = path(&poly, false);
    edge.port_from = .{ .node = 0, .side = .east, .offset = 1 };
    edge.port_to = .{ .node = 1, .side = .west, .offset = 1 };
    const edges = [_]sketch.EdgePath{edge};
    const on = [_]bool{true};
    const ends = try end_reading.ends(testing.allocator, drawn(&nodes, &edges, &on));
    defer testing.allocator.free(ends);
    try testing.expect(end_reading.reads(ends, 6, 2, 3));
    try testing.expect(!end_reading.reads(ends, 6, 0, 3));
    try testing.expect(!end_reading.reads(ends, 12, 2, 1));
    try testing.expect(end_reading.reads(ends, 1, 2, 5));
    try testing.expect(!end_reading.reads(ends, 0, 2, 5));
    try testing.expect(end_reading.reads(ends, 19, 2, 4));
    try testing.expect(!end_reading.reads(ends, 20, 2, 4));
}

test "a straight end run that carries a middle point reads to its nearer half, not to the middle point" {
    const nodes = [_]sketch.NodePlacement{ kit.mkPlacement(0, .{ .x = 0, .y = 0, .w = 5, .h = 3 }), kit.mkPlacement(1, .{ .x = 0, .y = 12, .w = 5, .h = 3 }) };
    const poly = [_]sketch.Point{ .{ .x = 2, .y = 2 }, .{ .x = 2, .y = 4 }, .{ .x = 2, .y = 12 } };
    const edges = [_]sketch.EdgePath{path(&poly, true)};
    const on = [_]bool{true};
    const ends = try end_reading.ends(testing.allocator, drawn(&nodes, &edges, &on));
    defer testing.allocator.free(ends);
    try testing.expect(end_reading.reads(ends, 3, 5, 1));
}

test "the ends of relations drawn on a shared tree read too: the pivot's end of the stem and each tap's end" {
    const nodes = [_]sketch.NodePlacement{ kit.mkPlacement(0, .{ .x = 0, .y = 0, .w = 5, .h = 3 }), kit.mkPlacement(1, .{ .x = 0, .y = 12, .w = 5, .h = 3 }), kit.mkPlacement(2, .{ .x = 8, .y = 12, .w = 5, .h = 3 }) };
    const stem = [_]sketch.Point{ .{ .x = 2, .y = 2 }, .{ .x = 2, .y = 6 } };
    const taps = [_]sketch.Tap{
        .{ .edge = 0, .node = 1, .at = .{ .x = 2, .y = 6 }, .landing = .{ .x = 2, .y = 12 } },
        .{ .edge = 1, .node = 2, .at = .{ .x = 10, .y = 6 }, .landing = .{ .x = 10, .y = 12 } },
    };
    const rails = [_]sketch.Rail{.{ .pivot = 0, .stem = &stem, .crossbar = .{ .{ .x = 2, .y = 6 }, .{ .x = 10, .y = 6 } }, .taps = &taps, .kind = .solid }};
    const on = [_]bool{ true, true };
    var s = drawn(&nodes, &.{}, &on);
    s.rails = &rails;
    const ends = try end_reading.ends(testing.allocator, s);
    defer testing.allocator.free(ends);
    try testing.expectEqual(@as(usize, 4), ends.len);
    try testing.expect(end_reading.reads(ends, 3, 4, 1));
    try testing.expect(end_reading.reads(ends, 11, 9, 1));
    try testing.expect(!end_reading.reads(ends, 11, 5, 1));
    const off = [_]bool{ false, false };
    s.end_side = &off;
    try testing.expectEqual(@as(usize, 0), (try end_reading.ends(testing.allocator, s)).len);
}
