const std = @import("std");
const kit = @import("../../kit_test.zig");
const rail_star = @import("../base/rail_star.zig");
const sketch = @import("../sketch.zig");
const lattice = @import("../lattice.zig");
const ink_paths = @import("ink_paths.zig");

const testing = std.testing;
const seg = kit.seg;
const Put = struct { u32, u32, lattice.Cell };

fn staged(buf: []lattice.Cell, w: u32, h: u32, puts: []const Put) lattice.Lattice {
    @memset(buf[0 .. w * h], lattice.Cell.empty);
    const lat: lattice.Lattice = .{ .width = w, .height = h, .cells = buf[0 .. w * h] };
    for (puts) |p| lat.at(p[0], p[1]).* = p[2];
    return lat;
}

fn rim(comptime arms: []const u8) lattice.Cell {
    return .{ .occupant = .{ .cluster_border = .{ .cluster = 0, .role = .edge_s } }, .neighbours = kit.arms(arms) };
}

const Trim = struct { w: u32 = 3, h: u32 = 3, puts: []const Put, at: [2]u32 = .{ 1, 1 }, want: u4 };

fn expectTrims(cases: []const Trim) !void {
    for (cases) |c| {
        var buf: [20]lattice.Cell = undefined;
        var lat = staged(&buf, c.w, c.h, c.puts);
        ink_paths.reconcile(&lat);
        try testing.expectEqual(c.want, lat.atConst(c.at[0], c.at[1]).neighbours.toMask());
    }
}

const label: lattice.Cell = .{ .occupant = .{ .label_char = 'x' }, .neighbours = .{} };

test "an arm into nothing is cleared and an arm into any held cell is kept; a head keeps every arm" {
    defer @import("../../kit_test.zig").reset();
    try expectTrims(&.{
        .{ .puts = &.{ .{ 1, 1, seg(0, "nesw", .{}) }, .{ 1, 0, seg(0, "s", .{}) }, .{ 1, 2, seg(0, "n", .{}) }, .{ 0, 1, seg(0, "e", .{}) } }, .want = 0b1101 },
        .{ .puts = &.{ .{ 1, 1, seg(0, "nesw", .{}) }, .{ 1, 0, seg(0, "s", .{}) }, .{ 1, 2, seg(0, "n", .{}) }, .{ 0, 1, seg(0, "e", .{}) }, .{ 2, 1, seg(0, "w", .{}) } }, .want = 0b1111 },
        .{ .puts = &.{ .{ 1, 1, seg(0, "nesw", .{}) }, .{ 1, 0, kit.wall(5, .edge_n, "") }, .{ 2, 1, kit.head(0, .west, "") }, .{ 0, 1, rim("") } }, .want = 0b1011 },
        .{ .puts = &.{.{ 1, 1, kit.head(0, .east, "nesw") }}, .want = 0b1111 },
        .{ .w = 4, .puts = &.{ .{ 2, 1, seg(0, "ew", .{}) }, .{ 3, 1, seg(0, "esw", .{}) } }, .at = .{ 3, 1 }, .want = 0b1000 },
        .{ .puts = &.{ .{ 1, 1, seg(0, "s", .{}) }, .{ 1, 2, label } }, .want = 0b0100 },
        .{ .h = 4, .puts = &.{.{ 1, 1, seg(0, "s", .{}) }}, .want = 0 },
    });
}

test "an arm across one blank cell is kept only before a node border or cluster boundary that answers it, or a head" {
    defer @import("../../kit_test.zig").reset();
    const bridge = [_]Put{ .{ 0, 1, rim("e") }, .{ 1, 1, rim("ew") }, .{ 2, 1, rim("w") }, .{ 1, 0, seg(0, "s", .{}) } };
    try expectTrims(&.{
        .{ .h = 4, .puts = &.{ .{ 1, 1, seg(0, "s", .{}) }, .{ 1, 3, kit.wall(5, .edge_n, "n") } }, .want = 0b0100 },
        .{ .h = 4, .puts = &.{ .{ 1, 1, seg(0, "s", .{}) }, .{ 1, 3, kit.head(0, .south, "") } }, .want = 0b0100 },
        .{ .h = 4, .puts = &.{ .{ 1, 1, seg(0, "nesw", .{}) }, .{ 1, 0, seg(0, "s", .{}) }, .{ 2, 1, seg(0, "w", .{}) }, .{ 0, 1, seg(0, "e", .{}) }, .{ 1, 3, kit.wall(5, .edge_n, "ew") } }, .want = 0b1011 },
        .{ .w = 5, .puts = &.{ .{ 3, 1, seg(0, "nesw", .{}) }, .{ 3, 0, seg(0, "s", .{}) }, .{ 4, 1, seg(0, "w", .{}) }, .{ 3, 2, seg(0, "n", .{}) }, .{ 1, 1, rim("ns") } }, .at = .{ 3, 1 }, .want = 0b0111 },
        .{ .puts = &bridge, .at = .{ 1, 0 }, .want = 0b0100 },
        .{ .puts = &bridge, .want = 0b1010 },
    });
}

test "a second rider of the same fan stamps the rail role on a shared cell; a lone rider, a rider of another fan or of none, and a head cell stamp nothing" {
    defer @import("../../kit_test.zig").reset();
    const R = lattice.EdgeRole;
    const Row = struct { rider: u32, role: R, want: R };
    for ([_]Row{
        .{ .rider = 7, .role = .fan_out_dropper, .want = .fan_out_dropper },
        .{ .rider = 8, .role = .fan_out_dropper, .want = .fan_out_rail },
        .{ .rider = 8, .role = .fan_in_dropper, .want = .fan_out_dropper },
        .{ .rider = 8, .role = .forward, .want = .fan_out_dropper },
    }) |r| {
        var cell = seg(7, "nesw", .{ .role = .fan_out_dropper });
        ink_paths.markShared(&cell, r.rider, r.role);
        try testing.expectEqual(r.want, cell.occupant.edge_segment.role);
        try testing.expectEqual(@as(u32, 7), cell.occupant.edge_segment.edge);
    }
    var tip = kit.head(7, .south, "");
    ink_paths.markShared(&tip, 8, .fan_out_dropper);
    try testing.expect(tip.occupant == .arrowhead);
}

const members = [_]rail_star.RailClaimMember{
    .{ .edge = 0, .endpoints = .{ 5, 6 }, .sites = .{ .{ .node = 5, .side = .south, .offset = 1 }, .{ .node = 6, .side = .north, .offset = 1 } }, .arrows = .{ .none, .filled }, .kind = .solid, .pivot_end = .source },
    .{ .edge = 1, .endpoints = .{ 5, 7 }, .sites = .{ .{ .node = 5, .side = .south, .offset = 1 }, .{ .node = 7, .side = .north, .offset = 1 } }, .arrows = .{ .none, .filled }, .kind = .solid, .pivot_end = .source },
};
const claims = [_]rail_star.RailClaim{.{ .id = 1, .polarity = .out, .members = &members }};
const own_rail = [_]sketch.Rail{.{ .pivot = 5, .stem = kit.pts(&.{ 1, 1, 1, 2 }), .crossbar = .{ .{ .x = 0, .y = 2 }, .{ .x = 2, .y = 2 } }, .taps = &.{.{ .edge = 0, .node = 6, .at = .{ .x = 1, .y = 2 }, .landing = .{ .x = 1, .y = 4 } }}, .kind = .solid }};
const under_pivot: Put = .{ 1, 1, kit.wall(5, .edge_s, "s") };
const rail4: Put = .{ 1, 2, seg(0, "nesw", .{ .role = .fan_out_rail }) };

const Strip = struct {
    puts: []const Put,
    pivot: ?[2]u32 = .{ 0, 2 },
    dir: sketch.Direction = .TD,
    claimed: bool = true,
    rail: bool = false,
    at: [2]u32 = .{ 1, 2 },
    want: u4 = 0b1111,
};

fn expectStrips(cases: []const Strip) !void {
    for (cases) |c| {
        var buf: [15]lattice.Cell = undefined;
        var lat = staged(&buf, 3, 5, c.puts);
        var s = kit.emptySketch(3, 5, c.dir);
        const p = c.pivot orelse .{ 0, 0 };
        const nodes = [1]sketch.NodePlacement{kit.mkPlacement(5, .{ .x = 0, .y = @intCast(p[0]), .w = 3, .h = p[1] })};
        if (c.pivot != null) s.nodes = &nodes;
        if (c.claimed) s.sharing.claims = &claims;
        if (c.rail) s.rails = &own_rail;
        ink_paths.resolveMasks(&lat, s);
        try testing.expectEqual(c.want, lat.atConst(c.at[0], c.at[1]).neighbours.toMask());
    }
}

test "a fan-out rail cell loses the arm away from its pivot when nothing answers it: the child's descent below, the rise above, a stroke into an away-facing head" {
    defer @import("../../kit_test.zig").reset();
    try expectStrips(&.{
        .{ .puts = &.{ under_pivot, rail4, .{ 1, 3, seg(9, "es", .{}) } }, .want = 0b1011 },
        .{ .puts = &.{ rail4, .{ 1, 1, seg(9, "ne", .{}) } }, .pivot = .{ 4, 1 }, .want = 0b1110 },
        .{ .puts = &.{ under_pivot, rail4, .{ 1, 3, kit.head(7, .north, "") } }, .want = 0b1011 },
        .{ .puts = &.{.{ 1, 2, seg(0, "new", .{ .role = .fan_out_rail }) }}, .want = 0b1011 },
    });
}

test "a fan-out rail cell keeps its arms: onto a head's footing or an answering arm, in a sideways diagram, beside another rail cell of the column, on a first-class rail, with no claim or no placeable pivot, beside the pivot, and off the rail role or the junction shape" {
    defer @import("../../kit_test.zig").reset();
    const upper: Put = .{ 1, 1, seg(0, "nesw", .{ .role = .fan_out_rail }) };
    try expectStrips(&.{
        .{ .puts = &.{ under_pivot, rail4, .{ 1, 3, kit.head(7, .south, "") } } },
        .{ .puts = &.{ .{ 1, 1, kit.head(7, .north, "") }, rail4 }, .pivot = .{ 4, 1 } },
        .{ .puts = &.{ under_pivot, rail4, .{ 1, 3, seg(9, "nes", .{}) } } },
        .{ .puts = &.{rail4}, .dir = .LR },
        .{ .puts = &.{rail4}, .dir = .RL },
        .{ .puts = &.{ upper, rail4 }, .pivot = .{ 0, 1 }, .at = .{ 1, 1 } },
        .{ .puts = &.{ upper, rail4 }, .pivot = .{ 0, 1 } },
        .{ .puts = &.{ upper, .{ 1, 2, seg(3, "nesw", .{ .role = .fan_in_rail }) } }, .pivot = .{ 0, 1 }, .at = .{ 1, 1 } },
        .{ .puts = &.{rail4}, .pivot = .{ 0, 1 }, .rail = true },
        .{ .puts = &.{rail4}, .claimed = false },
        .{ .puts = &.{rail4}, .pivot = null },
        .{ .puts = &.{rail4}, .pivot = .{ 0, 5 } },
        .{ .puts = &.{.{ 0, 2, seg(0, "nesw", .{ .role = .fan_out_dropper }) }}, .at = .{ 0, 2 } },
        .{ .puts = &.{.{ 2, 2, seg(0, "ns", .{ .role = .fan_out_rail }) }}, .at = .{ 2, 2 }, .want = 0b0101 },
    });
}
