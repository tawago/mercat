const std = @import("std");
const sketch = @import("../sketch.zig");
const sketch_clearance = @import("../sketch_clearance.zig");
const clearance = @import("bridge_clearance.zig");
const corridors = @import("corridors.zig");
const types = @import("bridge_types.zig");
const prim = @import("prim");

const Pt = sketch.Point;

pub fn sceneObstacles(
    arena: std.mem.Allocator,
    rails: []const sketch.Rail,
    edge_paths: []const sketch.EdgePath,
) error{OutOfMemory}!clearance.Obstacles {
    var heads: std.ArrayListUnmanaged(Pt) = .empty;
    var runs: std.ArrayListUnmanaged([2]Pt) = .empty;
    for (edge_paths) |e| try appendHeads(arena, &heads, e.polyline, e.arrow_from != .none, e.arrow_to != .none);
    for (rails) |r| {
        try runs.append(arena, r.crossbar);
        try appendRuns(arena, &runs, r.stem);
        if (r.pivot_arrow != .none and r.stem.len >= 2) {
            for (r.stem[0 .. r.stem.len - 1], r.stem[1..]) |a, b| {
                if (stepDir(a, b)) |d| {
                    try heads.append(arena, stepPt(r.stem[0], d));
                    break;
                }
            }
        }
        for (r.taps) |tap| {
            try runs.append(arena, .{ tap.at, tap.landing });
            if (tap.arrow == .none) continue;
            const d = stepDir(tap.at, tap.landing) orelse continue;
            const first = stepPt(tap.at, d);
            if (first.x == tap.landing.x and first.y == tap.landing.y) continue;
            try heads.append(arena, stepPt(tap.landing, .{ .x = -d.x, .y = -d.y }));
        }
    }
    return .{ .heads = try heads.toOwnedSlice(arena), .runs = try runs.toOwnedSlice(arena) };
}

pub fn appendRuns(arena: std.mem.Allocator, runs: *std.ArrayListUnmanaged([2]Pt), poly: []const Pt) error{OutOfMemory}!void {
    if (poly.len < 2) return;
    for (poly[0 .. poly.len - 1], poly[1..]) |a, b| try runs.append(arena, .{ a, b });
}

fn appendHeads(
    arena: std.mem.Allocator,
    heads: *std.ArrayListUnmanaged(Pt),
    poly: []const Pt,
    arrow_from: bool,
    arrow_to: bool,
) error{OutOfMemory}!void {
    const n = poly.len;
    if (n < 2) return;
    if (arrow_to) {
        if (stepDir(poly[n - 1], poly[n - 2])) |d| try heads.append(arena, stepPt(poly[n - 1], d));
    }
    if (arrow_from) {
        if (stepDir(poly[0], poly[1])) |d| try heads.append(arena, stepPt(poly[0], d));
    }
}

pub fn commitPoly(
    arena: std.mem.Allocator,
    heads: *std.ArrayListUnmanaged(Pt),
    runs: *std.ArrayListUnmanaged([2]Pt),
    poly: []const Pt,
    arrow_from: bool,
    arrow_to: bool,
) error{OutOfMemory}!void {
    try appendRuns(arena, runs, poly);
    try appendHeads(arena, heads, poly, arrow_from, arrow_to);
}

pub fn tentInk(
    arena: std.mem.Allocator,
    heads: *std.ArrayListUnmanaged(Pt),
    runs: *std.ArrayListUnmanaged([2]Pt),
    p: types.Pending,
) error{OutOfMemory}!void {
    if (p.jog == null and (if (p.vertical()) p.start.x != p.end.x else p.start.y != p.end.y)) return;
    const e = p.elbow();
    try commitPoly(arena, heads, runs, e.slice(), p.cross.arrow_from != .none, p.cross.arrow_to != .none);
}

pub fn jogScore(
    start: Pt,
    end: Pt,
    c: i32,
    vertical: bool,
    placements: []const sketch.NodePlacement,
    gf: sketch.NodeId,
    gt: sketch.NodeId,
    clusters: []const sketch.ClusterFrame,
    aug: clearance.Obstacles,
) u32 {
    const lo = if (vertical) @min(start.x, end.x) else @min(start.y, end.y);
    const hi = if (vertical) @max(start.x, end.x) else @max(start.y, end.y);
    if (clearance.onFrameBorder(vertical, c, lo, hi, clusters)) return 1000;
    for (placements) |p| {
        if (p.id == gf or p.id == gt) continue;
        const r = p.rect;
        const in_band = if (vertical) c >= r.y and c < r.bottom() else c >= r.x and c < r.right();
        const overlaps = if (vertical) lo < r.right() and hi >= r.x else lo < r.bottom() and hi >= r.y;
        if (in_band and overlaps) return 1000;
    }
    var score: u32 = 0;
    if (aug.blocks(vertical, c, lo, hi)) score += 1;
    if (vertical) {
        if (aug.blocks(false, start.x, @min(start.y, c), @max(start.y, c))) score += 1;
        if (aug.blocks(false, end.x, @min(c, end.y), @max(c, end.y))) score += 1;
    } else {
        if (aug.blocks(true, start.y, @min(start.x, c), @max(start.x, c))) score += 1;
        if (aug.blocks(true, end.y, @min(end.x, c), @max(end.x, c))) score += 1;
    }
    const corners = if (vertical)
        [2]Pt{ .{ .x = start.x, .y = c }, .{ .x = end.x, .y = c } }
    else
        [2]Pt{ .{ .x = c, .y = start.y }, .{ .x = c, .y = end.y } };
    for (corners) |corner| {
        if (aug.covers(corner)) score += 1;
    }
    for (aug.heads) |h| {
        if (vertical) {
            if (h.x == start.x and between(h.y, start.y, c)) score += 1;
            if (h.x == end.x and between(h.y, c, end.y)) score += 1;
        } else {
            if (h.y == start.y and between(h.x, start.x, c)) score += 1;
            if (h.y == end.y and between(h.x, c, end.x)) score += 1;
        }
    }
    return score;
}

pub fn boxScore(
    poly: []const Pt,
    gf: sketch.NodeId,
    gt: sketch.NodeId,
    placements: []const sketch.NodePlacement,
    clusters: []const sketch.ClusterFrame,
) u64 {
    var score: u64 = 0;
    if (poly.len < 2) return 0;
    var i: usize = 0;
    while (i + 1 < poly.len) : (i += 1) {
        const a = poly[i];
        const b = poly[i + 1];
        const horizontal = a.y == b.y;
        const lo = if (horizontal) @min(a.x, b.x) else @min(a.y, b.y);
        const hi = if (horizontal) @max(a.x, b.x) else @max(a.y, b.y);
        const c = if (horizontal) a.y else a.x;
        for (placements) |p| {
            if (p.id == gf or p.id == gt) continue;
            const r = p.rect;
            const in_band = if (horizontal) c >= r.y and c < r.bottom() else c >= r.x and c < r.right();
            const o = if (horizontal)
                @min(hi, r.right() - 1) - @max(lo, r.x)
            else
                @min(hi, r.bottom() - 1) - @max(lo, r.y);
            if (in_band and o >= 0) score += 2 * @as(u64, @intCast(o + 1));
        }
        if (clearance.onFrameBorder(horizontal, c, lo, hi, clusters)) score += 2 * @as(u64, @intCast(hi - lo + 1));
    }
    return score;
}

/// Cells where a row run passes through a frame's side wall.
pub fn wallCrossings(poly: []const Pt, clusters: []const sketch.ClusterFrame) u64 {
    var n: u64 = 0;
    for (poly[0..poly.len -| 1], poly[@min(1, poly.len)..]) |a, b| {
        if (a.y != b.y) continue;
        for (clusters) |c| {
            if (c.synthetic or c.rect.w == 0 or c.rect.h == 0) continue;
            if (a.y < c.rect.y or a.y >= c.rect.bottom()) continue;
            for ([2]i32{ c.rect.x, c.rect.right() - 1 }) |x| {
                if (x > @min(a.x, b.x) and x < @max(a.x, b.x)) n += 1;
            }
        }
    }
    return n;
}

/// Cells where a vertical run of `poly` pierces a frame's title: its name, and the blank on each
/// side of it.
pub const TitlePierces = struct { name: u64 = 0, blank: u64 = 0 };

pub fn titlePierces(poly: []const Pt, clusters: []const sketch.ClusterFrame) TitlePierces {
    var n: TitlePierces = .{};
    for (poly[0..poly.len -| 1], poly[@min(1, poly.len)..]) |a, b| {
        if (a.x != b.x) continue;
        for (clusters) |c| {
            if (c.synthetic or c.rect.w < 6 or c.rect.h < 2) continue;
            const y = c.rect.y;
            if (y <= @min(a.y, b.y) or y >= @max(a.y, b.y)) continue;
            const lead = c.rect.x + 2;
            const width: i32 = @intCast(@min(prim.displayWidth(c.label), c.rect.w - 5));
            if (a.x == lead or a.x == lead + width + 1) n.blank += 1;
            if (a.x > lead and a.x <= lead + width) n.name += 1;
        }
    }
    return n;
}

/// The cells a crossing keeps clear next to each of its ports: two cells out from the box.
pub fn portStubs(poly: []const Pt) [4]Pt {
    const n = poly.len;
    return stubs(poly[0], stepDir(poly[0], poly[1]), poly[n - 1], stepDir(poly[n - 1], poly[n - 2]));
}

pub fn stubs(start: Pt, out_start: ?Step, end: Pt, out_end: ?Step) [4]Pt {
    const s0 = out_start orelse Step{ .x = 0, .y = 0 };
    const s1 = out_end orelse Step{ .x = 0, .y = 0 };
    return .{ stepPt(start, s0), stepPt(stepPt(start, s0), s0), stepPt(end, s1), stepPt(stepPt(end, s1), s1) };
}

/// Crossings `poly` makes that a reader cannot follow: two side by side along one run (other ink
/// or a frame side), or one within two cells of its own port.
pub fn crowdedCrossings(poly: []const Pt, ink: clearance.Obstacles, clusters: []const sketch.ClusterFrame) u64 {
    if (poly.len < 2) return 0;
    var n: u64 = 0;
    var index: usize = 0;
    var total: usize = 1;
    for (poly[0 .. poly.len - 1], poly[1..]) |a, b| total += @intCast(@abs(b.x - a.x) + @abs(b.y - a.y));
    var prev = false;
    for (poly[0 .. poly.len - 1], poly[1..]) |a, b| {
        const d = stepDir(a, b) orelse continue;
        var cell = a;
        while (true) {
            const next = stepPt(cell, d);
            const last = next.x == b.x and next.y == b.y;
            index += 1;
            if (last) {
                prev = false;
                break;
            }
            const by_ink = crossesInk(next, d.x == 0, ink);
            const crossed = by_ink or crossesFrame(next, d.x == 0, clusters);
            if ((crossed and prev) or (by_ink and (index <= 2 or total - 1 - index <= 2))) n += 1;
            prev = crossed;
            cell = next;
        }
    }
    return n;
}

fn crossesInk(p: Pt, vertical: bool, ink: clearance.Obstacles) bool {
    for (ink.runs) |r| {
        const rv = r[0].x == r[1].x;
        if (rv == vertical) continue;
        if (between(p.x, r[0].x, r[1].x) and between(p.y, r[0].y, r[1].y)) return true;
    }
    return false;
}

fn crossesFrame(p: Pt, vertical: bool, clusters: []const sketch.ClusterFrame) bool {
    for (clusters) |c| {
        if (c.synthetic or c.rect.w == 0 or c.rect.h == 0) continue;
        if (vertical) {
            if ((p.y == c.rect.y or p.y == c.rect.bottom() - 1) and p.x > c.rect.x and p.x < c.rect.right() - 1) return true;
        } else if ((p.x == c.rect.x or p.x == c.rect.right() - 1) and p.y > c.rect.y and p.y < c.rect.bottom() - 1) return true;
    }
    return false;
}

pub fn polyScore(poly: []const Pt, dyn: clearance.Obstacles) u64 {
    var score: u64 = 0;
    if (poly.len < 2) return 0;
    var i: usize = 0;
    while (i + 1 < poly.len) : (i += 1) {
        const a = poly[i];
        const b = poly[i + 1];
        const horizontal = a.y == b.y;
        for (dyn.runs) |r| {
            const rh = r[0].y == r[1].y;
            if (horizontal and rh and a.y == r[0].y) {
                const o = @min(@max(a.x, b.x), @max(r[0].x, r[1].x)) - @max(@min(a.x, b.x), @min(r[0].x, r[1].x));
                if (o >= 0) score += @as(u64, @intCast(o + 1));
            } else if (!horizontal and !rh and a.x == r[0].x) {
                const o = @min(@max(a.y, b.y), @max(r[0].y, r[1].y)) - @max(@min(a.y, b.y), @min(r[0].y, r[1].y));
                if (o >= 0) score += @as(u64, @intCast(o + 1));
            }
        }
        for (dyn.heads) |h| {
            if (between(h.x, a.x, b.x) and between(h.y, a.y, b.y)) score += 1;
        }
    }
    for (poly[1 .. poly.len - 1]) |corner| {
        if (dyn.covers(corner)) score += 1;
    }
    return score;
}

pub const Step = struct { x: i32, y: i32 };

pub fn stepDir(a: Pt, b: Pt) ?Step {
    const dx = b.x - a.x;
    const dy = b.y - a.y;
    if ((dx == 0) == (dy == 0)) return null;
    return .{ .x = std.math.sign(dx), .y = std.math.sign(dy) };
}

pub fn stepPt(p: Pt, d: Step) Pt {
    return .{ .x = p.x + d.x, .y = p.y + d.y };
}

pub fn cellIn(cells: []const Pt, p: Pt) bool {
    for (cells) |c| {
        if (c.x == p.x and c.y == p.y) return true;
    }
    return false;
}

pub fn between(v: i32, a: i32, b: i32) bool {
    return v >= @min(a, b) and v <= @max(a, b);
}

const Corridor = struct {
    src_jog_y: i32,
    tgt_jog_y: i32,
    run_col: i32,

    fn points(c: Corridor, start: Pt, end: Pt, buf: *[6]Pt) []const Pt {
        const pts = [_]Pt{
            .{ .x = start.x, .y = c.src_jog_y },
            .{ .x = c.run_col, .y = c.src_jog_y },
            .{ .x = c.run_col, .y = c.tgt_jog_y },
            .{ .x = end.x, .y = c.tgt_jog_y },
            end,
        };
        buf[0] = start;
        var n: usize = 1;
        for (pts) |p| {
            if (p.x == buf[n - 1].x and p.y == buf[n - 1].y) continue;
            buf[n] = p;
            n += 1;
        }
        return buf[0..n];
    }
};

fn corridor(
    start: sketch.Point,
    end: sketch.Point,
    to_box: sketch.Rect,
    exit: sketch.Dir4,
    placements: []const sketch.NodePlacement,
    from_id: sketch.NodeId,
    to_id: sketch.NodeId,
    clusters: []const sketch.ClusterFrame,
    obstacles: clearance.Obstacles,
    private: bool,
    search: bool,
) Corridor {
    const descending = (exit == .south);
    const src_jog_y = if (descending) start.y + 1 else start.y - 1;
    const entry: sketch.Dir4 = if (descending) .north else .south;
    const tgt_want = clearance.clearOfBorders(
        entry,
        if (descending) @min(to_box.y - 1, end.y - 2) else @max(to_box.bottom(), end.y + 2),
        @min(start.x, end.x),
        @max(start.x, end.x),
        clusters,
        obstacles,
    );
    const tgt_jog_y = if (descending)
        types.clampBetween(start.y, end.y, tgt_want)
    else
        types.clampBetween(end.y, start.y, tgt_want);
    if (!private or !search) return at(end, src_jog_y, tgt_jog_y, placements, from_id, to_id, clusters, if (private) obstacles else .{});
    return privateCorridor(start, end, src_jog_y, tgt_jog_y, if (descending) 1 else -1, placements, from_id, to_id, clusters, obstacles);
}

/// A private crossing's corridor: among the jog rows nearest the wanted one and the columns nearest
/// the clear one whose path crosses no box, the first with the least ink run along, then crowded
/// crossings, frame side walls pierced, frame title names pierced, cells run along the inside of a
/// frame side and title blanks pierced.
fn privateCorridor(
    start: Pt,
    end: Pt,
    src_jog_y: i32,
    tgt_jog_y: i32,
    step: i32,
    placements: []const sketch.NodePlacement,
    from_id: sketch.NodeId,
    to_id: sketch.NodeId,
    clusters: []const sketch.ClusterFrame,
    ink: clearance.Obstacles,
) Corridor {
    var best: ?Corridor = null;
    var best_key: [6]u64 = undefined;
    var k: i32 = 0;
    while (k <= SOURCE_REACH) : (k += 1) {
        const src = src_jog_y + step * k;
        if (k > 0 and legBlocked(start, src, placements, from_id, to_id)) break;
        const reach: i32 = @intCast(@abs(end.y - src));
        var tried: i32 = 0;
        var d: i32 = 0;
        while (d <= reach and tried < ROW_TRIES) : (d += 1) for ([2]i32{ tgt_jog_y + d, tgt_jog_y - d }, 0..) |r, i| {
            if (d == 0 and i == 1) continue;
            if ((r - src) * step < 0 or (end.y - r) * step < 3) continue;
            if (legBlocked(end, r, placements, from_id, to_id)) continue;
            tried += 1;
            const first = at(end, src, r, placements, from_id, to_id, clusters, ink);
            var e: i32 = 0;
            while (e <= COLUMN_REACH) : (e += 1) for ([2]i32{ first.run_col + e, first.run_col - e }, 0..) |col, j| {
                if ((e == 0 and j == 1) or col < 0) continue;
                if (!corridors.columnClear(col, @min(src, r), @max(src, r), placements, from_id, to_id, clusters)) continue;
                const c: Corridor = .{ .src_jog_y = src, .tgt_jog_y = r, .run_col = col };
                var buf: [6]Pt = undefined;
                const poly = c.points(start, end, &buf);
                if (boxScore(poly, from_id, to_id, placements, clusters) != 0) continue;
                const title = titlePierces(poly, clusters);
                const key = [6]u64{ polyScore(poly, ink), crowdedCrossings(poly, ink, clusters), wallCrossings(poly, clusters), title.name, wallHugs(poly, clusters), title.blank };
                if (std.mem.allEqual(u64, &key, 0)) return c;
                if (best == null or std.mem.order(u64, &key, &best_key) == .lt) {
                    best = c;
                    best_key = key;
                }
            };
        };
    }
    return best orelse at(end, src_jog_y, tgt_jog_y, placements, from_id, to_id, clusters, ink);
}

/// Cells of `poly` that run along the inside of a frame side, one cell in from it.
pub fn wallHugs(poly: []const Pt, clusters: []const sketch.ClusterFrame) u64 {
    var n: u64 = 0;
    for (poly[0..poly.len -| 1], poly[@min(1, poly.len)..]) |a, b| {
        const vertical = a.x == b.x;
        for (clusters) |c| {
            if (c.synthetic or c.rect.w < 3 or c.rect.h < 3) continue;
            const line = if (vertical) a.x else a.y;
            const first = if (vertical) c.rect.x + 1 else c.rect.y + 1;
            const last = if (vertical) c.rect.right() - 2 else c.rect.bottom() - 2;
            if (line != first and line != last) continue;
            const lo = @max(if (vertical) c.rect.y + 1 else c.rect.x + 1, if (vertical) @min(a.y, b.y) else @min(a.x, b.x));
            const hi = @min(if (vertical) c.rect.bottom() - 2 else c.rect.right() - 2, if (vertical) @max(a.y, b.y) else @max(a.x, b.x));
            if (hi > lo) n += @intCast(hi - lo);
        }
    }
    return n;
}

const SOURCE_REACH: i32 = 3;
const COLUMN_REACH: i32 = 32;
const ROW_TRIES: i32 = 8;

fn at(end: Pt, src_jog_y: i32, tgt_jog_y: i32, placements: []const sketch.NodePlacement, from_id: sketch.NodeId, to_id: sketch.NodeId, clusters: []const sketch.ClusterFrame, ink: clearance.Obstacles) Corridor {
    const lo = @min(src_jog_y, tgt_jog_y);
    const hi = @max(src_jog_y, tgt_jog_y);
    return .{ .src_jog_y = src_jog_y, .tgt_jog_y = tgt_jog_y, .run_col = corridors.descentColumn(end.x, lo, hi, placements, from_id, to_id, clusters, ink) };
}

fn legBlocked(end: sketch.Point, jog_y: i32, placements: []const sketch.NodePlacement, from_id: sketch.NodeId, to_id: sketch.NodeId) bool {
    return sketch_clearance.columnTouchesAny(end.x, @min(jog_y, end.y), @max(jog_y, end.y), placements, from_id, to_id);
}

/// The column a re-routed crossing descends.
pub fn corridorColumn(p: types.Pending, placements: []const sketch.NodePlacement, clusters: []const sketch.ClusterFrame, obstacles: clearance.Obstacles) i32 {
    return corridor(p.start, p.end, p.to_box, p.sides.exit, placements, p.gf, p.gt, clusters, obstacles, p.cross.private, false).run_col;
}

pub fn verticalCorridor(
    arena: std.mem.Allocator,
    start: sketch.Point,
    end: sketch.Point,
    to_box: sketch.Rect,
    exit: sketch.Dir4,
    placements: []const sketch.NodePlacement,
    from_id: sketch.NodeId,
    to_id: sketch.NodeId,
    clusters: []const sketch.ClusterFrame,
    obstacles: clearance.Obstacles,
    private: bool,
) error{OutOfMemory}![]sketch.Point {
    const c = corridor(start, end, to_box, exit, placements, from_id, to_id, clusters, obstacles, private, true);
    var buf: [6]Pt = undefined;
    return arena.dupe(Pt, c.points(start, end, &buf));
}

pub fn polyIntrudes(
    poly: []const sketch.Point,
    placements: []const sketch.NodePlacement,
    from_id: sketch.NodeId,
    to_id: sketch.NodeId,
) bool {
    if (poly.len < 2) return false;
    var i: usize = 0;
    while (i + 1 < poly.len) : (i += 1) {
        const a = poly[i];
        const b = poly[i + 1];
        if (a.x == b.x) {
            const y0 = @min(a.y, b.y);
            const y1 = @max(a.y, b.y);
            if (sketch_clearance.columnTouchesAny(a.x, y0, y1, placements, from_id, to_id)) return true;
        }
    }
    return false;
}

pub fn rerouted(p: types.Pending, placements: []const sketch.NodePlacement) bool {
    if (!p.vertical()) return false;
    const e = p.elbow();
    return polyIntrudes(e.slice(), placements, p.gf, p.gt);
}
