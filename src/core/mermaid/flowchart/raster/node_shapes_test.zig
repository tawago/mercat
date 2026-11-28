const std = @import("std");
const sketch = @import("../sketch.zig");
const lattice = @import("../lattice.zig");
const node_shapes = @import("node_shapes.zig");

const testing = std.testing;

fn makeLattice(alloc: std.mem.Allocator, w: u32, h: u32) !lattice.Lattice {
    const cells = try alloc.alloc(lattice.Cell, @as(usize, w) * @as(usize, h));
    for (cells) |*c| c.* = lattice.Cell.empty;
    return .{ .width = w, .height = h, .cells = cells };
}

fn buildNodeRect(lat: *lattice.Lattice, rect: sketch.Rect, id: u32) void {
    var y: i32 = rect.y;
    while (y < rect.bottom()) : (y += 1) {
        var x: i32 = rect.x;
        while (x < rect.right()) : (x += 1) {
            const border = (y == rect.y or y == rect.bottom() - 1 or x == rect.x or x == rect.right() - 1);
            lat.at(@intCast(x), @intCast(y)).* = .{
                .occupant = if (border)
                    .{ .node_border = .{ .node = id, .role = .corner_nw } }
                else
                    .{ .node_interior = id },
                .neighbours = .{},
            };
        }
    }
}

test "rasterizeSubroutineInner: width 4 draws no inner wall, width 5 does" {
    const allocator = testing.allocator;

    {
        var lat = try makeLattice(allocator, 10, 5);
        defer allocator.free(lat.cells);
        const rect: sketch.Rect = .{ .x = 0, .y = 0, .w = 4, .h = 3 };
        buildNodeRect(&lat, rect, 1);
        const np: sketch.NodePlacement = .{ .id = 1, .rect = rect, .shape = .subroutine, .lines = &.{}, .cluster_id = null };

        node_shapes.rasterizeSubroutineInner(&lat, np);

        switch (lat.atConst(1, 1).occupant) {
            .node_interior => {},
            else => return error.UnexpectedOverlayAtWidth4,
        }
        switch (lat.atConst(2, 1).occupant) {
            .node_interior => {},
            else => return error.UnexpectedOverlayAtWidth4,
        }
    }

    {
        var lat = try makeLattice(allocator, 10, 5);
        defer allocator.free(lat.cells);
        const rect: sketch.Rect = .{ .x = 0, .y = 0, .w = 5, .h = 3 };
        buildNodeRect(&lat, rect, 1);
        const np: sketch.NodePlacement = .{ .id = 1, .rect = rect, .shape = .subroutine, .lines = &.{}, .cluster_id = null };

        node_shapes.rasterizeSubroutineInner(&lat, np);

        switch (lat.atConst(1, 1).occupant) {
            .node_border => |b| {
                try testing.expectEqual(@as(lattice.NodeId, 1), b.node);
                try testing.expectEqual(lattice.BorderRole.edge_w, b.role);
            },
            else => return error.MissingLeftWall,
        }
        switch (lat.atConst(3, 1).occupant) {
            .node_border => |b| {
                try testing.expectEqual(@as(lattice.NodeId, 1), b.node);
                try testing.expectEqual(lattice.BorderRole.edge_e, b.role);
            },
            else => return error.MissingRightWall,
        }
    }
}

test "rasterizeRules turns a rule row into a separator meeting both walls, keeping the node colour" {
    const allocator = testing.allocator;
    var lat = try makeLattice(allocator, 8, 6);
    defer allocator.free(lat.cells);
    const rect: sketch.Rect = .{ .x = 1, .y = 0, .w = 6, .h = 6 };
    buildNodeRect(&lat, rect, 3);
    for (lat.cells) |*c| c.colour = 2;
    lat.at(1, 2).neighbours = .{ .n = true, .s = true };
    lat.at(6, 2).neighbours = .{ .n = true, .s = true };
    const np: sketch.NodePlacement = .{ .id = 3, .rect = rect, .shape = .rect, .lines = &.{}, .cluster_id = null, .rules = &.{2} };
    node_shapes.rasterizeRules(&lat, np);

    try testing.expectEqual(@as(u4, (lattice.Neighbours{ .n = true, .e = true, .s = true }).toMask()), lat.at(1, 2).neighbours.toMask());
    try testing.expectEqual(@as(u4, (lattice.Neighbours{ .n = true, .s = true, .w = true }).toMask()), lat.at(6, 2).neighbours.toMask());
    var x: u32 = 2;
    while (x < 6) : (x += 1) {
        const c = lat.at(x, 2).*;
        try testing.expectEqual(lattice.BorderRole.rule, c.occupant.node_border.role);
        try testing.expectEqual(@as(u32, 3), c.occupant.node_border.node);
        try testing.expectEqual(@as(u4, (lattice.Neighbours{ .e = true, .w = true }).toMask()), c.neighbours.toMask());
        try testing.expectEqual(@as(u8, 2), c.colour);
        try testing.expect(lat.at(x, 1).occupant == .node_interior);
        try testing.expect(lat.at(x, 3).occupant == .node_interior);
    }
}

test "rasterizeRules leaves a box without rules untouched" {
    const allocator = testing.allocator;
    var lat = try makeLattice(allocator, 6, 5);
    defer allocator.free(lat.cells);
    const rect: sketch.Rect = .{ .x = 0, .y = 0, .w = 6, .h = 5 };
    buildNodeRect(&lat, rect, 1);
    const before = try allocator.dupe(lattice.Cell, lat.cells);
    defer allocator.free(before);
    node_shapes.rasterizeRules(&lat, .{ .id = 1, .rect = rect, .shape = .rect, .lines = &.{}, .cluster_id = null });
    try testing.expectEqualSlices(u8, std.mem.sliceAsBytes(before), std.mem.sliceAsBytes(lat.cells));
}
