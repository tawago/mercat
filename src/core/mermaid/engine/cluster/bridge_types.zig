const std = @import("std");
const sketch = @import("../sketch.zig");
const sg = @import("../sem_graph.zig");

const Pt = sketch.Point;
const Dir4 = sketch.Dir4;

pub const Crossing = struct {
    id: sketch.EdgeId,
    from: sg.NodeId,
    to: sg.NodeId,
    kind: sketch.EdgeKind,
    arrow_from: sketch.ArrowKind,
    arrow_to: sketch.ArrowKind,
    label: ?[]const u8,
    private: bool = false,
    share_key: ?u8 = 0,
    end_w: [2]u32 = .{ 0, 0 },
};

pub const Scene = struct {
    placements: []const sketch.NodePlacement,
    clusters: []const sketch.ClusterFrame,
    rails: []const sketch.Rail = &.{},
    edge_paths: []const sketch.EdgePath = &.{},
};

pub const RailEnd = enum { start, end };

pub const Sides = struct { exit: Dir4, entry: Dir4 };

pub fn clampBetween(lo: i32, hi: i32, want: i32) i32 {
    if (hi - lo < 2) return lo + 1;
    if (want <= lo) return lo + 1;
    if (want >= hi) return hi - 1;
    return want;
}

pub fn xy(p: Pt, horizontal: bool) [2]i32 {
    return if (horizontal) .{ p.x, p.y } else .{ p.y, p.x };
}

pub fn span(r: sketch.Rect, horizontal: bool) [2]i32 {
    return if (horizontal) .{ r.x, r.right() } else .{ r.y, r.bottom() };
}

pub const Pending = struct {
    cross: Crossing,
    gf: sketch.NodeId,
    gt: sketch.NodeId,
    from_rect: sketch.Rect,
    to_rect: sketch.Rect,
    to_box: sketch.Rect,
    sides: Sides,
    start: Pt,
    end: Pt,
    from_frame: ?sketch.ClusterId,
    to_frame: ?sketch.ClusterId,
    pref: ?i32,
    jog: ?i32 = null,
    rail_end: RailEnd = .start,

    pub fn vertical(p: Pending) bool {
        return p.sides.exit.vertical();
    }

    pub fn port(p: Pending, end: RailEnd) Pt {
        return if (end == .start) p.start else p.end;
    }

    pub fn side(p: Pending, end: RailEnd) Dir4 {
        return if (end == .start) p.sides.exit else p.sides.entry;
    }

    pub fn bounds(p: Pending) [2]i32 {
        return switch (p.sides.exit) {
            .south => .{ p.start.y, p.end.y },
            .north => .{ p.end.y, p.start.y },
            .east => .{ p.start.x, p.end.x },
            .west => .{ p.end.x, p.start.x },
        };
    }

    pub fn clampedJog(p: Pending) ?i32 {
        const b = p.bounds();
        return clampBetween(b[0], b[1], p.jog orelse return null);
    }

    pub fn resetJog(p: *Pending) void {
        p.pref = switch (p.sides.exit) {
            .south => if (p.start.x == p.end.x) null else @min(p.to_box.y - 1, p.end.y - 2),
            .north => if (p.start.x == p.end.x) null else @max(p.to_box.bottom(), p.end.y + 2),
            .east => if (p.start.y == p.end.y) null else @min(p.to_box.x - 1, p.end.x - 2),
            .west => if (p.start.y == p.end.y) null else @max(p.to_box.right(), p.end.x + 2),
        };
        p.jog = null;
    }

    pub fn sameAnchor(a: Pending, b: Pending) bool {
        if (a.to_frame) |frame| return b.to_frame == frame;
        return b.to_frame == null and a.gt == b.gt;
    }

    pub fn elbow(p: Pending, buf: *[4]Pt) []const Pt {
        const jc = p.clampedJog() orelse {
            buf[0..2].* = .{ p.start, p.end };
            return buf[0..2];
        };
        const v = p.vertical();
        buf.* = .{ p.start, .on(v, p.start.along(p.sides.exit), jc), .on(v, p.end.along(p.sides.exit), jc), p.end };
        return buf;
    }
};
