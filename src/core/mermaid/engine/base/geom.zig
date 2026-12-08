const std = @import("std");

pub const Dir4 = enum {
    north,
    east,
    south,
    west,

    pub fn reverse(d: Dir4) Dir4 {
        return @enumFromInt(@intFromEnum(d) +% 2);
    }

    pub fn vertical(d: Dir4) bool {
        return d == .north or d == .south;
    }

    pub fn delta(d: Dir4) Point {
        return switch (d) {
            .north => .{ .x = 0, .y = -1 },
            .east => .{ .x = 1, .y = 0 },
            .south => .{ .x = 0, .y = 1 },
            .west => .{ .x = -1, .y = 0 },
        };
    }

    pub fn of(a: Point, b: Point) ?Dir4 {
        const dx = b.x - a.x;
        const dy = b.y - a.y;
        if ((dx == 0) == (dy == 0)) return null;
        if (dx > 0) return .east;
        if (dx < 0) return .west;
        return if (dy > 0) .south else .north;
    }
};

pub const Point = struct {
    x: i32,
    y: i32,

    pub fn on(horizontal: bool, run: i32, line: i32) Point {
        return if (horizontal) .{ .x = run, .y = line } else .{ .x = line, .y = run };
    }

    pub fn eql(p: Point, q: Point) bool {
        return p.x == q.x and p.y == q.y;
    }

    pub fn moved(p: Point, dx: i32, dy: i32) Point {
        return .{ .x = p.x + dx, .y = p.y + dy };
    }

    pub fn step(p: Point, d: Dir4) Point {
        return p.stepBy(d, 1);
    }

    pub fn stepBy(p: Point, d: Dir4, n: i32) Point {
        const u = d.delta();
        return .{ .x = p.x + u.x * n, .y = p.y + u.y * n };
    }

    pub fn unit(p: Point, q: Point) Point {
        return .{ .x = std.math.sign(q.x - p.x), .y = std.math.sign(q.y - p.y) };
    }

    pub fn along(p: Point, side: Dir4) i32 {
        return if (side.vertical()) p.x else p.y;
    }

    pub fn toward(p: Point, q: Point) Point {
        const u = p.unit(q);
        return p.moved(u.x, u.y);
    }

    pub fn dist(p: Point, q: Point) i32 {
        return @intCast(@abs(p.x - q.x) + @abs(p.y - q.y));
    }

    pub fn inSpan(c: Point, p: Point, q: Point) bool {
        return between(c.x, p.x, q.x) and between(c.y, p.y, q.y);
    }

    pub fn onRun(c: Point, p: Point, q: Point) bool {
        return (p.x == q.x or p.y == q.y) and c.inSpan(p, q);
    }

    pub fn in(c: Point, list: []const Point) bool {
        for (list) |p| if (p.eql(c)) return true;
        return false;
    }
};

pub fn between(v: i32, a: i32, b: i32) bool {
    return v >= @min(a, b) and v <= @max(a, b);
}

pub const Site = struct { side: Dir4, offset: u32 };

pub const Port = struct {
    node: u32,
    side: Dir4,
    offset: u32,

    pub fn of(port: Port, node: u32) ?Port {
        return if (port.node == node) port else null;
    }

    pub fn eql(a: Port, b: Port) bool {
        return a.node == b.node and a.side == b.side and a.offset == b.offset;
    }
};

pub const Rect = struct {
    x: i32,
    y: i32,
    w: u32,
    h: u32,

    pub fn right(self: Rect) i32 {
        return self.x + @as(i32, @intCast(self.w));
    }

    pub fn bottom(self: Rect) i32 {
        return self.y + @as(i32, @intCast(self.h));
    }

    pub fn contains(self: Rect, p: Point) bool {
        if (self.w == 0 or self.h == 0) return false;
        return p.x >= self.x and p.x < self.right() and
            p.y >= self.y and p.y < self.bottom();
    }

    pub fn overlaps(self: Rect, o: Rect) bool {
        if (self.w == 0 or self.h == 0) return false;
        if (o.w == 0 or o.h == 0) return false;
        return self.x < o.right() and o.x < self.right() and
            self.y < o.bottom() and o.y < self.bottom();
    }

    pub fn center(r: Rect) Point {
        return .{ .x = r.x + @divTrunc(@as(i32, @intCast(r.w)), 2), .y = r.y + @divTrunc(@as(i32, @intCast(r.h)), 2) };
    }

    pub fn face(r: Rect, side: Dir4, c: i32) Point {
        return switch (side) {
            .north => .{ .x = c, .y = r.y },
            .south => .{ .x = c, .y = r.bottom() - 1 },
            .west => .{ .x = r.x, .y = c },
            .east => .{ .x = r.right() - 1, .y = c },
        };
    }

    pub fn port(r: Rect, side: Dir4, offset: u32) Point {
        const o: i32 = @intCast(offset);
        return r.face(side, if (side.vertical()) r.x + o else r.y + o);
    }

    pub fn siteOf(r: Rect, p: Point) ?Site {
        const in_x = p.x >= r.x and p.x < r.right();
        const in_y = p.y >= r.y and p.y < r.bottom();
        if (p.y == r.y and in_x) return .{ .side = .north, .offset = @intCast(p.x - r.x) };
        if (p.y == r.bottom() - 1 and in_x) return .{ .side = .south, .offset = @intCast(p.x - r.x) };
        if (p.x == r.x and in_y) return .{ .side = .west, .offset = @intCast(p.y - r.y) };
        if (p.x == r.right() - 1 and in_y) return .{ .side = .east, .offset = @intCast(p.y - r.y) };
        return null;
    }

    pub fn interior(r: Rect, p: Point) bool {
        if (r.w < 3 or r.h < 3) return false;
        return p.x > r.x and p.x < r.right() - 1 and p.y > r.y and p.y < r.bottom() - 1;
    }

    pub fn lineTouches(r: Rect, horizontal: bool, c: i32, lo: i32, hi: i32) bool {
        if (horizontal) return c >= r.y and c < r.bottom() and lo < r.right() and hi >= r.x;
        return c >= r.x and c < r.right() and lo < r.bottom() and hi >= r.y;
    }

    pub fn lineIntrudes(r: Rect, horizontal: bool, c: i32, lo: i32, hi: i32) bool {
        if (r.w < 3 or r.h < 3) return false;
        if (horizontal) return c > r.y and c < r.bottom() - 1 and lo < r.right() - 1 and hi > r.x;
        return c > r.x and c < r.right() - 1 and lo < r.bottom() - 1 and hi > r.y;
    }

    pub fn runIntrudes(r: Rect, a: Point, b: Point) bool {
        if (r.interior(a) or r.interior(b)) return true;
        if (a.x == b.x) return r.lineIntrudes(false, a.x, @min(a.y, b.y), @max(a.y, b.y));
        if (a.y == b.y) return r.lineIntrudes(true, a.y, @min(a.x, b.x), @max(a.x, b.x));
        if (r.w < 3 or r.h < 3) return false;
        return @min(a.x, b.x) < r.right() - 1 and @max(a.x, b.x) > r.x and @min(a.y, b.y) < r.bottom() - 1 and @max(a.y, b.y) > r.y;
    }
};

pub const Motion = struct {
    dx: i32 = 0,
    dy: i32 = 0,
    flip_x: ?i32 = null,
    flip_y: ?i32 = null,

    pub fn flip(horizontal: bool, r: Rect) Motion {
        return if (horizontal) .{ .flip_x = r.x + r.right() } else .{ .flip_y = r.y + r.bottom() };
    }

    pub fn point(m: Motion, p: Point) Point {
        return .{
            .x = if (m.flip_x) |k| k - 1 - p.x else p.x + m.dx,
            .y = if (m.flip_y) |k| k - 1 - p.y else p.y + m.dy,
        };
    }

    pub fn rect(m: Motion, r: Rect) Rect {
        return .{
            .x = if (m.flip_x) |k| k - r.right() else r.x + m.dx,
            .y = if (m.flip_y) |k| k - r.bottom() else r.y + m.dy,
            .w = r.w,
            .h = r.h,
        };
    }

    pub fn side(m: Motion, s: Dir4) Dir4 {
        const flips = if (s.vertical()) m.flip_y != null else m.flip_x != null;
        return if (flips) s.reverse() else s;
    }

    pub fn offset(m: Motion, s: Dir4, o: u32, r: Rect) u32 {
        const span = if (s.vertical()) r.w else r.h;
        const flips = if (s.vertical()) m.flip_x != null else m.flip_y != null;
        return if (flips and span != 0) span - 1 - o else o;
    }

    pub fn points(m: Motion, a: std.mem.Allocator, pts: []const Point) error{OutOfMemory}![]Point {
        const out = try a.alloc(Point, pts.len);
        for (pts, out) |p, *o| o.* = m.point(p);
        return out;
    }
};

pub const Runs = struct {
    points: []const Point,
    i: usize = 0,

    pub fn next(self: *Runs) ?[2]Point {
        if (self.i + 1 >= self.points.len) return null;
        self.i += 1;
        return .{ self.points[self.i - 1], self.points[self.i] };
    }
};

pub fn runs(points: []const Point) Runs {
    return .{ .points = points };
}

pub const Cells = struct {
    at: ?Point,
    end: Point,

    pub fn next(self: *Cells) ?Point {
        const here = self.at orelse return null;
        self.at = if (here.eql(self.end)) null else here.toward(self.end);
        return here;
    }
};

pub fn cells(a: Point, b: Point) Cells {
    return .{ .at = a, .end = b };
}

pub const Keep = enum { lower, first };

pub const Sets = struct {
    parent: []u32,

    pub fn init(a: std.mem.Allocator, n: usize) error{OutOfMemory}!Sets {
        const parent = try a.alloc(u32, n);
        for (parent, 0..) |*p, i| p.* = @intCast(i);
        return .{ .parent = parent };
    }

    pub fn find(s: Sets, x: u32) u32 {
        var r = x;
        while (s.parent[r] != r) r = s.parent[r];
        var c = x;
        while (s.parent[c] != r) {
            const next = s.parent[c];
            s.parent[c] = r;
            c = next;
        }
        return r;
    }

    pub fn join(s: Sets, x: u32, y: u32, keep: Keep) ?u32 {
        const rx = s.find(x);
        const ry = s.find(y);
        if (rx == ry) return null;
        const top = if (keep == .lower) @min(rx, ry) else rx;
        s.parent[if (top == rx) ry else rx] = top;
        return top;
    }
};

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
