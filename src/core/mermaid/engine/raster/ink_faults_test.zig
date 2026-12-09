const std = @import("std");
const kit = @import("../../kit_test.zig");
const sketch = @import("../sketch.zig");
const lattice = @import("../lattice.zig");
const ink_faults = @import("ink_faults.zig");

const testing = std.testing;

test "a head is fed only by a base cell with an arm toward it, or by label text; an arrowhead and a diamond end alike, in every direction" {
    defer @import("../../kit_test.zig").reset();
    const label: lattice.Cell = .{ .occupant = .{ .label_char = 'x' }, .neighbours = .{} };
    const Row = struct { base: lattice.Cell, tip: lattice.Dir4, want: u32 };
    const rows = [_]Row{
        .{ .base = kit.seg(0, "ns", .{}), .tip = .south, .want = 0 },
        .{ .base = kit.seg(0, "ew", .{}), .tip = .south, .want = 1 },
        .{ .base = kit.seg(0, "new", .{}), .tip = .south, .want = 1 },
        .{ .base = kit.seg(0, "nesw", .{}), .tip = .south, .want = 0 },
        .{ .base = lattice.Cell.empty, .tip = .east, .want = 1 },
        .{ .base = label, .tip = .south, .want = 0 },
        .{ .base = kit.seg(0, "ns", .{}), .tip = .north, .want = 0 },
        .{ .base = kit.seg(0, "ew", .{}), .tip = .west, .want = 0 },
    };
    for (rows) |r| for ([_]lattice.ArrowKind{ .filled, .diamond_filled, .diamond_hollow }) |arrow| {
        const lat = try kit.makeLattice(kit.arena(), 3, 3);
        lat.at(1, 1).* = .{ .occupant = .{ .arrowhead = .{ .dir = r.tip, .edge = 0, .arrow = arrow } }, .neighbours = .{} };
        lat.cell((sketch.Point{ .x = 1, .y = 1 }).step(r.tip.reverse())).?.* = r.base;
        try testing.expectEqual(r.want, ink_faults.arrowBases(lat, .{}).violations);
    };
}

test "a lateral arm on a head is counted per arm; an arm along its axis counts none" {
    defer @import("../../kit_test.zig").reset();
    const lat = try kit.makeLattice(kit.arena(), 3, 1);
    lat.at(0, 0).* = kit.seg(7, "ew", .{});
    lat.at(1, 0).* = kit.head(7, .east, "ew");
    lat.at(2, 0).* = kit.wall(3, .edge_n, "");
    for ([3][]const u8{ "", "n", "s" }, 0..) |arm, want| {
        if (arm.len != 0) lat.at(1, 0).neighbours = lat.at(1, 0).neighbours.with(if (arm[0] == 'n') .{ .n = true } else .{ .s = true });
        try testing.expectEqual(@as(u32, @intCast(want)), ink_faults.arrowBases(lat, .{}).lateral_arms);
    }
}
