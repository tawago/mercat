const std = @import("std");
const geom = @import("prim").geom;

const Dir4 = geom.Dir4;
const Point = geom.Point;
const Rect = geom.Rect;
const Site = geom.Site;
const Motion = geom.Motion;
const Sets = geom.Sets;
const cells = geom.cells;
const runs = geom.runs;

test "a direction reverses, steps and reads back from two points" {
    const t = std.testing;
    for ([_]Dir4{ .north, .east, .south, .west }) |d| {
        const p: Point = .{ .x = 3, .y = 4 };
        try t.expectEqual(d, Dir4.of(p, p.stepBy(d, 2)).?);
        try t.expectEqual(d.reverse(), Dir4.of(p.step(d), p).?);
        try t.expect(p.step(d).step(d.reverse()).eql(p));
    }
    try t.expectEqual(@as(?Dir4, null), Dir4.of(.{ .x = 0, .y = 0 }, .{ .x = 1, .y = 1 }));
    try t.expectEqual(@as(?Dir4, null), Dir4.of(.{ .x = 2, .y = 2 }, .{ .x = 2, .y = 2 }));
    try t.expect(Point.on(true, 5, 9).eql(.{ .x = 5, .y = 9 }));
    try t.expect(Point.on(false, 5, 9).eql(.{ .x = 9, .y = 5 }));
}

test "a port reads back as its site and a flip sends it to the far face" {
    const t = std.testing;
    const r: Rect = .{ .x = 4, .y = 2, .w = 7, .h = 5 };
    for ([_]Dir4{ .north, .south, .west, .east }) |side| {
        const site = r.siteOf(r.port(side, 2)).?;
        try t.expectEqual(side, site.side);
        try t.expectEqual(@as(u32, 2), site.offset);
    }
    try t.expectEqual(@as(?Site, null), r.siteOf(.{ .x = 6, .y = 4 }));
    const m = Motion.flip(false, r);
    try t.expect(m.point(r.port(.north, 2)).eql(r.port(.south, 2)));
    try t.expectEqual(r, m.rect(r));
    try t.expectEqual(Dir4.south, m.side(.north));
    try t.expectEqual(Dir4.east, m.side(.east));
    try t.expectEqual(@as(u32, 3), m.offset(.east, 1, r));
    try t.expectEqual(@as(u32, 1), m.offset(.north, 1, r));
}

test "a run intrudes only strictly inside the border, and touches on it" {
    const t = std.testing;
    const r: Rect = .{ .x = 0, .y = 0, .w = 5, .h = 4 };
    try t.expect(r.lineTouches(true, 0, -3, 0));
    try t.expect(!r.lineIntrudes(true, 0, -3, 9));
    try t.expect(r.lineIntrudes(true, 1, -3, 1));
    try t.expect(!r.lineIntrudes(true, 1, -3, 0));
    try t.expect(r.runIntrudes(.{ .x = 2, .y = -1 }, .{ .x = 2, .y = 2 }));
    try t.expect(!r.runIntrudes(.{ .x = 4, .y = -1 }, .{ .x = 4, .y = 9 }));
    try t.expect(!(Rect{ .x = 0, .y = 0, .w = 2, .h = 9 }).runIntrudes(.{ .x = 1, .y = 1 }, .{ .x = 1, .y = 5 }));
}

test "cells walk a run end to end and runs pair a polyline" {
    const t = std.testing;
    var it = cells(.{ .x = 2, .y = 1 }, .{ .x = 0, .y = 1 });
    var n: i32 = 0;
    while (it.next()) |c| : (n += 1) try t.expect(c.eql(.{ .x = 2 - n, .y = 1 }));
    try t.expectEqual(@as(i32, 3), n);
    var one = cells(.{ .x = 7, .y = 7 }, .{ .x = 7, .y = 7 });
    try t.expect(one.next() != null and one.next() == null);
    var rs = runs(&.{ .{ .x = 0, .y = 0 }, .{ .x = 0, .y = 3 }, .{ .x = 4, .y = 3 } });
    try t.expectEqual(@as(i32, 3), rs.next().?[1].y);
    try t.expectEqual(@as(i32, 4), rs.next().?[1].x);
    try t.expectEqual(@as(?[2]Point, null), rs.next());
    var none = runs(&.{});
    try t.expectEqual(@as(?[2]Point, null), none.next());
}

test "sets keep the lower root or the first one" {
    const t = std.testing;
    var buf: [4]u32 = .{ 0, 1, 2, 3 };
    const s: Sets = .{ .parent = &buf };
    try t.expectEqual(@as(?u32, 1), s.join(3, 1, .lower));
    try t.expectEqual(@as(?u32, 2), s.join(2, 0, .first));
    try t.expectEqual(@as(?u32, null), s.join(0, 2, .first));
    try t.expectEqual(@as(?u32, 1), s.join(3, 0, .lower));
    try t.expectEqual(@as(u32, 1), s.find(2));
}
