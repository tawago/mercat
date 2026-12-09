const std = @import("std");
const sketch = @import("../sketch.zig");
const sketch_clearance = @import("../sketch_clearance.zig");
const lanes = @import("../base/lanes.zig");
const types = @import("bridge_types.zig");

const Pt = sketch.Point;
const Dir4 = sketch.Dir4;
const Rect = sketch.Rect;
const geom = sketch.geom;
const Scene = types.Scene;
const Pending = types.Pending;
const xy = types.xy;
const span = types.span;

pub const JogReq = struct { span_lo: i32, span_hi: i32, pref: i32 };

pub const Outward = struct {
    from: i32,
    sign: i32 = 1,
    reach: i32,
    d: i32 = 1,
    second: bool = false,

    pub fn next(self: *Outward) ?i32 {
        if (self.d > self.reach) return null;
        const step = self.sign * self.d;
        if (self.second) {
            self.second = false;
            self.d += 1;
            return self.from - step;
        }
        self.second = true;
        return self.from + step;
    }

    pub fn best(self: *Outward, lo: i32, hi: i32, start: u64, ctx: anytype) ?i32 {
        var pick: ?i32 = null;
        var least = start;
        while (self.next()) |c| {
            if (c <= lo or c >= hi) continue;
            const s = ctx.score(c);
            if (s >= least) continue;
            least = s;
            pick = c;
            if (s == 0) break;
        }
        return pick;
    }
};

pub fn outwardSign(entry: Dir4) i32 {
    return if (entry == .north or entry == .west) -1 else 1;
}

pub fn onFrameBorder(row: bool, coord: i32, lo: i32, hi: i32, clusters: []const sketch.ClusterFrame) bool {
    for (clusters) |c| {
        if (c.synthetic or c.rect.w == 0 or c.rect.h == 0) continue;
        const along = span(c.rect, row);
        const across = span(c.rect, !row);
        if ((coord == across[0] or coord == across[1] - 1) and lo < along[1] and hi >= along[0]) return true;
    }
    return false;
}

pub const Obstacles = struct {
    heads: []const Pt = &.{},
    runs: []const [2]Pt = &.{},

    pub fn blocks(o: Obstacles, row: bool, coord: i32, lo: i32, hi: i32) bool {
        for (o.heads) |h| {
            const at = xy(h, row);
            if (at[1] == coord and at[0] >= lo and at[0] <= hi) return true;
        }
        for (o.runs) |s| {
            const a = xy(s[0], row);
            const b = xy(s[1], row);
            if ((s[0].y == s[1].y) == row and a[1] == coord and @min(a[0], b[0]) <= hi and @max(a[0], b[0]) >= lo) return true;
        }
        return false;
    }

    pub fn covers(o: Obstacles, p: Pt) bool {
        if (p.in(o.heads)) return true;
        for (o.runs) |s| if (p.inSpan(s[0], s[1])) return true;
        return false;
    }
};

pub const Ink = struct {
    heads: std.ArrayListUnmanaged(Pt) = .empty,
    runs: std.ArrayListUnmanaged([2]Pt) = .empty,

    pub fn from(arena: std.mem.Allocator, base: Obstacles) error{OutOfMemory}!Ink {
        var ink: Ink = .{};
        try ink.heads.appendSlice(arena, base.heads);
        try ink.runs.appendSlice(arena, base.runs);
        return ink;
    }

    pub fn seen(ink: Ink) Obstacles {
        return .{ .heads = ink.heads.items, .runs = ink.runs.items };
    }

    pub fn legs(ink: *Ink, arena: std.mem.Allocator, poly: []const Pt) error{OutOfMemory}!void {
        var it = sketch.geom.runs(poly);
        while (it.next()) |leg| try ink.runs.append(arena, leg);
    }

    pub fn tips(ink: *Ink, arena: std.mem.Allocator, poly: []const Pt, arrow_from: sketch.ArrowKind, arrow_to: sketch.ArrowKind) error{OutOfMemory}!void {
        const n = poly.len;
        if (n < 2) return;
        if (arrow_to != .none) if (Dir4.of(poly[n - 1], poly[n - 2])) |d| try ink.heads.append(arena, poly[n - 1].step(d));
        if (arrow_from != .none) if (Dir4.of(poly[0], poly[1])) |d| try ink.heads.append(arena, poly[0].step(d));
    }

    pub fn line(ink: *Ink, arena: std.mem.Allocator, poly: []const Pt, arrow_from: sketch.ArrowKind, arrow_to: sketch.ArrowKind) error{OutOfMemory}!void {
        try ink.legs(arena, poly);
        try ink.tips(arena, poly, arrow_from, arrow_to);
    }
};

pub fn clearOfBorders(entry: Dir4, coord: i32, lo: i32, hi: i32, clusters: []const sketch.ClusterFrame, obstacles: Obstacles) i32 {
    const row = entry.vertical();
    var c = coord;
    var guard: u32 = 0;
    while (guard < 4096 and (onFrameBorder(row, c, lo, hi, clusters) or obstacles.blocks(row, c, lo, hi))) : (guard += 1) c += outwardSign(entry);
    return c;
}

const ByPref = struct {
    reqs: []const JogReq,
    sign: i32,

    fn lt(ctx: ByPref, a: usize, b: usize) bool {
        return ctx.sign * ctx.reqs[a].pref < ctx.sign * ctx.reqs[b].pref;
    }
};

pub fn resolveJogs(arena: std.mem.Allocator, reqs: []const JogReq, entry: Dir4, clusters: []const sketch.ClusterFrame, obstacles: Obstacles) error{OutOfMemory}![]i32 {
    const out = try arena.alloc(i32, reqs.len);
    const sign = outwardSign(entry);
    const part = try arena.alloc(bool, reqs.len);
    @memset(part, false);
    for (reqs, 0..) |ra, i| for (reqs[i + 1 ..], i + 1..) |rb, j| if (ra.span_lo <= rb.span_hi and rb.span_lo <= ra.span_hi) {
        part[i] = true;
        part[j] = true;
    };
    var order: std.ArrayListUnmanaged(usize) = .empty;
    for (reqs, part, 0..) |r, p, i| {
        if (p) try order.append(arena, i) else out[i] = clearOfBorders(entry, r.pref, r.span_lo, r.span_hi, clusters, obstacles);
    }
    if (order.items.len == 0) return out;
    std.mem.sort(usize, order.items, ByPref{ .reqs = reqs, .sign = sign }, ByPref.lt);

    const demands = try arena.alloc(lanes.LaneClaim, order.items.len);
    for (order.items, demands) |ri, *d| d.* = .{ .lo = @intCast(@max(0, reqs[ri].span_lo)), .hi = @intCast(@max(0, reqs[ri].span_hi)), .base = sign * reqs[ri].pref };
    const asg = try lanes.assign(arena, demands, 1);

    const lane_lo = try arena.alloc(i32, asg.lane_pos.len);
    const lane_hi = try arena.alloc(i32, asg.lane_pos.len);
    @memset(lane_lo, std.math.maxInt(i32));
    @memset(lane_hi, std.math.minInt(i32));
    for (order.items, asg.lane_of) |ri, li| {
        lane_lo[li] = @min(lane_lo[li], reqs[ri].span_lo);
        lane_hi[li] = @max(lane_hi[li], reqs[ri].span_hi);
    }
    var prev: i32 = std.math.minInt(i32);
    for (asg.lane_pos, lane_lo, lane_hi) |*pos, lo, hi| {
        const v = if (prev != std.math.minInt(i32) and pos.* <= prev) prev + 1 else pos.*;
        pos.* = sign * clearOfBorders(entry, sign * v, lo, hi, clusters, obstacles);
        prev = pos.*;
    }
    for (order.items, asg.lane_of) |ri, li| out[ri] = sign * asg.lane_pos[li];
    return out;
}

pub fn drawnFrame(clusters: []const sketch.ClusterFrame, p: sketch.NodePlacement) ?sketch.ClusterId {
    var cid = p.cluster_id;
    var guard: u32 = 0;
    while (cid) |id| : (guard += 1) {
        if (guard > 64) break;
        const f = frameById(clusters, id) orelse break;
        if (!f.synthetic) return id;
        cid = f.parent_id;
    }
    return null;
}

pub fn slide(p: *sketch.Point, side: Dir4, coord: i32) void {
    if (side.vertical()) p.x = coord else p.y = coord;
}

pub fn sideOffset(r: Rect, side: Dir4) u32 {
    return @divTrunc(if (side.vertical()) r.w else r.h, 2);
}

pub fn centre(r: Rect, side: Dir4) i32 {
    return span(r, side.vertical())[0] + @as(i32, @intCast(sideOffset(r, side)));
}

fn frameById(clusters: []const sketch.ClusterFrame, id: sketch.ClusterId) ?sketch.ClusterFrame {
    for (clusters) |c| if (c.id == id) return c;
    return null;
}

pub fn rectOf(clusters: []const sketch.ClusterFrame, id: sketch.ClusterId) ?Rect {
    return (frameById(clusters, id) orelse return null).rect;
}

pub const FaceReq = struct {
    frame: sketch.ClusterId,
    side: Dir4,
    want: i32,
    lo: i32,
    hi: i32,
    group: u64,
    run_lo: i32 = 0,
    run_hi: i32 = -1,
    skip_a: sketch.NodeId = std.math.maxInt(sketch.NodeId),
    skip_b: sketch.NodeId = std.math.maxInt(sketch.NodeId),
};

pub const Span = struct { lo: i32, hi: i32 };

const DESCENT_REACH: i32 = 512;

pub fn descentColumn(want: i32, lo: i32, hi: i32, s: Scene, from_id: sketch.NodeId, to_id: sketch.NodeId, ink: Obstacles) i32 {
    const first = sketch_clearance.clearLine(false, want, lo, hi, s.placements, from_id, to_id, .{ .margin = true });
    if (!frameBlocked(first, lo, hi, s, from_id, to_id) and !ink.blocks(false, first, lo, hi)) return first;
    var column: Outward = .{ .from = first, .sign = if (want < first) -1 else 1, .reach = DESCENT_REACH };
    while (column.next()) |c| {
        if (c < 0 or frameBlocked(c, lo, hi, s, from_id, to_id) or ink.blocks(false, c, lo, hi)) continue;
        if (!sketch_clearance.lineTouchesAny(false, c, lo, hi, s.placements, from_id, to_id)) return c;
    }
    return first;
}

fn frameBlocked(col: i32, lo: i32, hi: i32, s: Scene, from_id: sketch.NodeId, to_id: sketch.NodeId) bool {
    if (onFrameBorder(false, col, lo, hi, s.clusters)) return true;
    for (s.clusters) |c| {
        if (c.synthetic or c.rect.w == 0 or c.rect.h == 0) continue;
        if (col <= c.rect.x or col >= c.rect.right() - 1 or lo >= c.rect.bottom() or hi < c.rect.y) continue;
        if (!frameHolds(c.rect, s.placements, from_id) and !frameHolds(c.rect, s.placements, to_id)) return true;
    }
    return false;
}

pub fn holds(frame: Rect, r: Rect) bool {
    return r.x >= frame.x and r.y >= frame.y and r.right() <= frame.right() and r.bottom() <= frame.bottom();
}

fn frameHolds(frame: Rect, placements: []const sketch.NodePlacement, id: sketch.NodeId) bool {
    return holds(frame, (sketch.placementById(placements, id) orelse return false).rect);
}

pub fn approachRun(frame: Rect, rect: Rect, side: Dir4) Span {
    const a: i32, const b: i32 = switch (side) {
        .north => .{ frame.y, rect.y },
        .south => .{ rect.bottom() - 1, frame.bottom() - 1 },
        .west => .{ frame.x, rect.x },
        .east => .{ rect.right() - 1, frame.right() - 1 },
    };
    return .{ .lo = @min(a, b), .hi = @max(a, b) };
}

pub fn onCorner(frame: Rect, side: Dir4, coord: i32) bool {
    const along = span(frame, side.vertical());
    return frame.w != 0 and frame.h != 0 and (coord == along[0] or coord == along[1] - 1);
}

pub fn faceRange(rect: Rect, side: Dir4) Span {
    const along = span(rect, side.vertical());
    return .{ .lo = along[0] + 1, .hi = along[1] - 2 };
}

pub fn groupKey(node: sketch.NodeId, side: Dir4) u64 {
    return (@as(u64, node) << 2) | @intFromEnum(side);
}

pub fn portOffset(rect: Rect, side: Dir4, coord: i32) u32 {
    return @intCast(@max(0, coord - span(rect, side.vertical())[0]));
}

const Taken = struct { frame: sketch.ClusterId, side: Dir4, group: u64, coord: i32 };

pub fn resolveFaces(arena: std.mem.Allocator, reqs: []const FaceReq, s: Scene) error{OutOfMemory}![]i32 {
    const out = try arena.alloc(i32, reqs.len);
    var taken: std.ArrayListUnmanaged(Taken) = .empty;
    next: for (reqs, out) |r, *o| {
        o.* = r.want;
        const rect = rectOf(s.clusters, r.frame) orelse continue;
        for (taken.items) |t| if (t.frame == r.frame and t.side == r.side and t.group == r.group) {
            o.* = t.coord;
            continue :next;
        };
        if (!legal(rect, r, r.want, taken.items)) o.* = search(rect, r, taken.items, s.placements) orelse r.want;
        try taken.append(arena, .{ .frame = r.frame, .side = r.side, .group = r.group, .coord = o.* });
    }
    return out;
}

fn search(rect: Rect, r: FaceReq, taken: []const Taken, placements: []const sketch.NodePlacement) ?i32 {
    if (r.hi < r.lo) return null;
    var column: Outward = .{ .from = r.want, .reach = @max(r.want - r.lo, r.hi - r.want) };
    while (column.next()) |c| {
        if (c < r.lo or c > r.hi or !legal(rect, r, c, taken)) continue;
        if (r.run_hi < r.run_lo or !sketch_clearance.lineTouchesAny(!r.side.vertical(), c, r.run_lo, r.run_hi, placements, r.skip_a, r.skip_b)) return c;
    }
    return null;
}

fn legal(rect: Rect, r: FaceReq, coord: i32, taken: []const Taken) bool {
    if (onCorner(rect, r.side, coord)) return false;
    for (taken) |t| if (t.frame == r.frame and t.side == r.side and t.coord == coord) return false;
    return true;
}

pub fn sceneObstacles(arena: std.mem.Allocator, rails: []const sketch.Rail, edge_paths: []const sketch.EdgePath) error{OutOfMemory}!Obstacles {
    var ink: Ink = .{};
    for (edge_paths) |e| try ink.tips(arena, e.polyline, e.arrow_from, e.arrow_to);
    for (rails) |r| {
        var runs = r.runs();
        while (runs.next()) |run| try ink.runs.append(arena, run);
        var stem = geom.runs(r.stem);
        while (r.pivot_arrow != .none) {
            const leg = stem.next() orelse break;
            const d = Dir4.of(leg[0], leg[1]) orelse continue;
            try ink.heads.append(arena, r.stem[0].step(d));
            break;
        }
        for (r.taps) |tap| {
            const d = Dir4.of(tap.at, tap.landing) orelse continue;
            if (tap.arrow != .none and !tap.at.step(d).eql(tap.landing)) try ink.heads.append(arena, tap.landing.step(d.reverse()));
        }
    }
    return ink.seen();
}

pub fn tentInk(arena: std.mem.Allocator, ink: *Ink, p: Pending) error{OutOfMemory}!void {
    if (p.jog == null and p.start.along(p.sides.exit) != p.end.along(p.sides.exit)) return;
    var buf: [4]Pt = undefined;
    try ink.line(arena, p.elbow(&buf), p.cross.arrow_from, p.cross.arrow_to);
}

pub fn jogScore(s: Scene, p: Pending, c: i32, aug: Obstacles) u32 {
    const row = p.vertical();
    const a = xy(p.start, row);
    const b = xy(p.end, row);
    const lo = @min(a[0], b[0]);
    const hi = @max(a[0], b[0]);
    if (onFrameBorder(row, c, lo, hi, s.clusters)) return 1000;
    if (sketch_clearance.lineTouchesAny(row, c, lo, hi, s.placements, p.gf, p.gt)) return 1000;
    var score: u32 = @intFromBool(aug.blocks(row, c, lo, hi));
    for ([2][2]i32{ a, b }) |end| {
        score += @intFromBool(aug.blocks(!row, end[0], @min(end[1], c), @max(end[1], c)));
        score += @intFromBool(aug.covers(.on(row, end[0], c)));
        for (aug.heads) |h| score += @intFromBool(xy(h, row)[0] == end[0] and geom.between(xy(h, row)[1], end[1], c));
    }
    return score;
}

pub fn boxScore(s: Scene, p: Pending, poly: []const Pt) u64 {
    var score: u64 = 0;
    var legs = geom.runs(poly);
    while (legs.next()) |leg| {
        const row = leg[0].y == leg[1].y;
        const a = xy(leg[0], row);
        const b = xy(leg[1], row);
        const lo = @min(a[0], b[0]);
        const hi = @max(a[0], b[0]);
        for (s.placements) |np| {
            if (np.id == p.gf or np.id == p.gt) continue;
            const run = span(np.rect, row);
            const band = span(np.rect, !row);
            const o = @min(hi, run[1] - 1) - @max(lo, run[0]);
            if (a[1] >= band[0] and a[1] < band[1] and o >= 0) score += 2 * @as(u64, @intCast(o + 1));
        }
        if (onFrameBorder(row, a[1], lo, hi, s.clusters)) score += 2 * @as(u64, @intCast(hi - lo + 1));
    }
    return score;
}

pub fn polyScore(poly: []const Pt, ink: Obstacles) u64 {
    if (poly.len < 2) return 0;
    var score: u64 = 0;
    var legs = geom.runs(poly);
    while (legs.next()) |leg| {
        const row = leg[0].y == leg[1].y;
        const a = xy(leg[0], row);
        const b = xy(leg[1], row);
        for (ink.runs) |r| {
            const ra = xy(r[0], row);
            const rb = xy(r[1], row);
            if ((r[0].y == r[1].y) != row or a[1] != ra[1]) continue;
            const o = @min(@max(a[0], b[0]), @max(ra[0], rb[0])) - @max(@min(a[0], b[0]), @min(ra[0], rb[0]));
            if (o >= 0) score += @intCast(o + 1);
        }
        for (ink.heads) |h| score += @intFromBool(h.inSpan(leg[0], leg[1]));
    }
    for (poly[1 .. poly.len - 1]) |corner| score += @intFromBool(ink.covers(corner));
    return score;
}

pub fn portStubs(poly: []const Pt) [4]Pt {
    const n = poly.len;
    var out: [4]Pt = .{ poly[0], poly[0], poly[n - 1], poly[n - 1] };
    if (Dir4.of(poly[0], poly[1])) |d| out[0..2].* = .{ poly[0].step(d), poly[0].stepBy(d, 2) };
    if (Dir4.of(poly[n - 1], poly[n - 2])) |d| out[2..4].* = .{ poly[n - 1].step(d), poly[n - 1].stepBy(d, 2) };
    return out;
}

pub const Corridor = struct {
    src_row: i32,
    tgt_row: i32,
    column: i32,

    pub fn of(s: Scene, p: Pending, ink: Obstacles) Corridor {
        const down = p.sides.exit == .south;
        const src = if (down) p.start.y + 1 else p.start.y - 1;
        const want = clearOfBorders(if (down) .north else .south, if (down) @min(p.to_box.y - 1, p.end.y - 2) else @max(p.to_box.bottom(), p.end.y + 2), @min(p.start.x, p.end.x), @max(p.start.x, p.end.x), s.clusters, ink);
        const tgt = if (down) types.clampBetween(p.start.y, p.end.y, want) else types.clampBetween(p.end.y, p.start.y, want);
        return .{ .src_row = src, .tgt_row = tgt, .column = descentColumn(p.end.x, @min(src, tgt), @max(src, tgt), s, p.gf, p.gt, if (p.cross.private) ink else .{}) };
    }

    pub fn points(c: Corridor, arena: std.mem.Allocator, start: Pt, end: Pt) error{OutOfMemory}![]Pt {
        var out: std.ArrayListUnmanaged(Pt) = .empty;
        for ([_]Pt{ start, .{ .x = start.x, .y = c.src_row }, .{ .x = c.column, .y = c.src_row }, .{ .x = c.column, .y = c.tgt_row }, .{ .x = end.x, .y = c.tgt_row }, end }) |p| {
            if (out.items.len == 0 or !p.eql(out.items[out.items.len - 1])) try out.append(arena, p);
        }
        return out.items;
    }
};

pub fn rerouted(p: Pending, placements: []const sketch.NodePlacement) bool {
    if (!p.vertical()) return false;
    var buf: [4]Pt = undefined;
    var legs = geom.runs(p.elbow(&buf));
    while (legs.next()) |leg| {
        if (leg[0].x == leg[1].x and sketch_clearance.columnTouchesAny(leg[0].x, @min(leg[0].y, leg[1].y), @max(leg[0].y, leg[1].y), placements, p.gf, p.gt)) return true;
    }
    return false;
}
