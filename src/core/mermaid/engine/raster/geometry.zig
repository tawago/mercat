const std = @import("std");
const sketch = @import("../sketch.zig");
const lattice = @import("../lattice.zig");

pub const Move = lattice.Dir4;
pub const Point = sketch.Point;

pub fn straightMask(dir: Move) lattice.Neighbours {
    return switch (dir) {
        .north, .south => .{ .n = true, .s = true },
        .east, .west => .{ .e = true, .w = true },
    };
}

pub fn bitMask(dir: Move) lattice.Neighbours {
    return switch (dir) {
        .north => .{ .n = true },
        .east => .{ .e = true },
        .south => .{ .s = true },
        .west => .{ .w = true },
    };
}

pub fn orMask(a: lattice.Neighbours, b: lattice.Neighbours) lattice.Neighbours {
    return lattice.Neighbours.fromMask(a.toMask() | b.toMask());
}

pub fn firstDir(pts: []const sketch.Point) ?Move {
    if (pts.len < 2) return null;
    for (pts[0 .. pts.len - 1], pts[1..]) |a, b| {
        if (Move.of(a, b)) |d| return d;
    }
    return null;
}

pub fn lastDir(pts: []const sketch.Point) ?Move {
    if (pts.len < 2) return null;
    var last: ?Move = null;
    for (pts[0 .. pts.len - 1], pts[1..]) |a, b| {
        if (Move.of(a, b)) |d| last = d;
    }
    return last;
}

pub fn pointInBounds(p: sketch.Point, lat: *const lattice.Lattice) bool {
    return p.x >= 0 and p.y >= 0 and
        p.x < @as(i32, @intCast(lat.width)) and
        p.y < @as(i32, @intCast(lat.height));
}

pub const Coord = struct { x: u32, y: u32 };

pub fn toCoord(p: sketch.Point) Coord {
    std.debug.assert(p.x >= 0 and p.y >= 0);
    return .{ .x = @intCast(p.x), .y = @intCast(p.y) };
}

pub fn lateralArms(tip: lattice.Dir4, mask: lattice.Neighbours) lattice.Neighbours {
    return switch (tip) {
        .north, .south => .{ .e = mask.e, .w = mask.w },
        .east, .west => .{ .n = mask.n, .s = mask.s },
    };
}

pub fn cellAt(lat: *const lattice.Lattice, x: i32, y: i32) ?*const lattice.Cell {
    if (x < 0 or y < 0) return null;
    const ux: u32 = @intCast(x);
    const uy: u32 = @intCast(y);
    if (ux >= lat.width or uy >= lat.height) return null;
    return lat.atConst(ux, uy);
}

pub fn rectFitsLattice(r: sketch.Rect, lat: *const lattice.Lattice) bool {
    if (r.w == 0 or r.h == 0) return false;
    if (r.x < 0 or r.y < 0) return false;
    if (r.right() > @as(i32, @intCast(lat.width))) return false;
    if (r.bottom() > @as(i32, @intCast(lat.height))) return false;
    return true;
}

const testing = std.testing;

test "firstDir and lastDir skip zero-length segments and need two points" {
    const pts = [_]sketch.Point{ .{ .x = 2, .y = 2 }, .{ .x = 2, .y = 2 }, .{ .x = 5, .y = 2 }, .{ .x = 5, .y = 0 } };
    try testing.expectEqual(Move.east, firstDir(&pts).?);
    try testing.expectEqual(Move.north, lastDir(&pts).?);
    try testing.expectEqual(@as(?Move, null), firstDir(pts[0..2]));
    try testing.expectEqual(@as(?Move, null), lastDir(pts[0..1]));
    try testing.expectEqual(@as(?Move, null), firstDir(&.{}));
}
