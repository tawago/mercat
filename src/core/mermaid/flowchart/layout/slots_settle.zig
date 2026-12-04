const std = @import("std");
const sketch = @import("../sketch.zig");
const rp = @import("routing_polyline.zig");
const slots = @import("slots.zig");
const border = @import("slots_border.zig");

const Slot = sketch.Slot;
const Point = sketch.Point;

const Ink = struct {
    edges: []const sketch.EdgePath,
    rails: []const sketch.Rail,
    nodes: []const sketch.NodePlacement,
};

/// Each claim checked against the routes drawn. A claim the routes do not keep is claimed again on
/// its end's drawn run: an ordinary place further along it, else the border place under a
/// horizontal tip. When neither is lawful the claim takes the blank place closest to the tip,
/// marked unlawful; with no blank place the claim is omitted, and its end label has no slot.
pub fn settle(
    a: std.mem.Allocator,
    claimed: []const Slot,
    edges: []const sketch.EdgePath,
    rails: []const sketch.Rail,
    nodes: []const sketch.NodePlacement,
    flip: bool,
) error{OutOfMemory}![]Slot {
    const out = try a.dupe(Slot, claimed);
    const none = try a.alloc(bool, out.len);
    @memset(none, false);
    const open = try a.alloc(bool, out.len);
    const ink: Ink = .{ .edges = edges, .rails = rails, .nodes = nodes };
    for (out, open, 0..) |s, *o, i| o.* = !held(s, out, none, i, ink);
    for (out, open, 0..) |*s, *o, i| if (o.*) {
        if (try again(a, s.*, out, open, i, ink, flip)) |t| {
            s.* = t;
            o.* = false;
        }
    };
    var n: usize = 0;
    for (out, open) |s, o| if (!o) {
        out[n] = s;
        n += 1;
    };
    return out[0..n];
}

/// The claims still standing once every route and cluster frame is drawn: a claim whose text
/// cells another route or a frame now takes is omitted; one whose clearing such ink touches is
/// marked unlawful.
pub fn standing(
    a: std.mem.Allocator,
    claimed: []const Slot,
    edges: []const sketch.EdgePath,
    rails: []const sketch.Rail,
    nodes: []const sketch.NodePlacement,
    clusters: []const sketch.ClusterFrame,
) error{OutOfMemory}![]const Slot {
    if (claimed.len == 0) return claimed;
    const ink: Ink = .{ .edges = edges, .rails = rails, .nodes = nodes };
    var out: std.ArrayListUnmanaged(Slot) = .empty;
    for (claimed) |s| {
        if (!blank(s, &.{}, &.{}, 0, ink, .{ .apart = false }) or framed(s, clusters, false)) continue;
        var kept = s;
        if (framed(s, clusters, true) or !held(s, &.{}, &.{}, 0, ink)) kept.lawful = false;
        try out.append(a, kept);
    }
    return out.items;
}

fn framed(s: Slot, clusters: []const sketch.ClusterFrame, clearing: bool) bool {
    const m: i32 = @intFromBool(clearing);
    for (clusters) |cf| {
        const r = cf.rect;
        var y = s.row - m;
        while (y <= s.row + m) : (y += 1) {
            var x = s.first - m;
            while (x <= s.last + m) : (x += 1) {
                if (!r.contains(.{ .x = x, .y = y })) continue;
                if (x == r.x or x == r.right() - 1 or y == r.y or y == r.bottom() - 1) return true;
            }
        }
    }
    return false;
}

/// The claims whose edge is still drawn.
pub fn drawnOnly(claimed: []Slot, edges: []const sketch.EdgePath) []Slot {
    var n: usize = 0;
    for (claimed) |s| {
        var drawn = false;
        for (edges) |ep| drawn = drawn or (declared(ep) == s.edge and ep.polyline.len >= 2);
        if (!drawn) continue;
        claimed[n] = s;
        n += 1;
    }
    return claimed[0..n];
}

fn again(a: std.mem.Allocator, s: Slot, all: []const Slot, open: []const bool, i: usize, ink: Ink, flip: bool) error{OutOfMemory}!?Slot {
    const run = drawnRun(s, ink.edges) orelse return null;
    var base = s;
    if (run.step.x != s.step.x or run.step.y != s.step.y) base.step = run.step;
    base = slots.hostedAt(base, slots.firstHost(s.decorated), flip);
    const total = inkLength(s.edge, ink.edges);
    var fh = base.first_host;
    while (true) : (fh += 1) {
        const next = slots.hostedAt(base, fh, flip);
        if (!next.holds(run.length) or 2 * @as(i32, @intCast(next.last_host)) >= total) break;
        if (held(next, all, open, i, ink)) return next;
    }
    const np = sketch.placementById(ink.nodes, s.node);
    const ports = if (np) |p| try portsAt(a, s, ink.edges, p) else &.{};
    const under = if (base.vertical()) null else border.place(base, flip);
    if (under) |u| if (np) |p| if (border.fits(u, p, ports, flip) and held(u, all, open, i, ink)) return u;
    for ([2]Keep{ .{ .apart = true }, .{ .apart = false } }) |keep| {
        if (closest(base, under, run, np, ports, all, open, i, ink, flip, keep)) |c| return unlawful(c);
    }
    for ([2]Keep{ .{ .apart = true }, .{ .apart = false } }) |keep| {
        var d: u32 = 1;
        while (d < base.first_host) : (d += 1) {
            const here = slots.hostedAt(base, d, flip);
            if (blank(here, all, open, i, ink, keep)) return unlawful(here);
        }
    }
    return null;
}

/// What a blank place must also keep: `apart`, no other claim in its clearing.
const Keep = struct { apart: bool };

/// With no lawful place, the place closest to the tip whose cells stand blank, counted in cells
/// from the port: along the end run, under a horizontal tip over its own box's plain outline or
/// padding, past a turn. Each touches the end's own ink. Beside the decoration comes only after.
fn closest(base: Slot, under: ?Slot, run: Run, np: ?sketch.NodePlacement, ports: []const Point, all: []const Slot, open: []const bool, i: usize, ink: Ink, flip: bool, keep: Keep) ?Slot {
    const length: u32 = @intCast(run.length);
    var d: u32 = 1;
    while (d <= length) : (d += 1) {
        const here = slots.hostedAt(base, d, flip);
        if (d >= base.first_host and d < length and blank(here, all, open, i, ink, keep)) return here;
        if (d == 1) if (under) |u| if (np) |p| if (border.covers(u, p, ports, flip) and blank(u, all, open, i, ink, keep)) return u;
        if (d == length) if (run.turn) |t| {
            var past = base;
            past.step = t.step;
            past.port = .{ .x = t.at.x - t.step.x, .y = t.at.y - t.step.y };
            const next = slots.hostedAt(past, 1, flip);
            if (blank(next, all, open, i, ink, keep)) return next;
        };
    }
    return null;
}

/// Whether no ink, no box but the end's own under a tip, and no other claim stands in the text's
/// cells, and its clearing keeps what `keep` asks.
fn blank(s: Slot, all: []const Slot, open: []const bool, i: usize, ink: Ink, keep: Keep) bool {
    var x = s.first;
    while (x <= s.last) : (x += 1) {
        const c: Point = .{ .x = x, .y = s.row };
        for (ink.nodes) |np| if (np.rect.contains(c) and (s.place == .ordinary or np.id != s.node)) return false;
        if (onInk(c, ink, null)) return false;
    }
    const m: i32 = @intFromBool(keep.apart);
    for (all, open, 0..) |t, o, k| {
        if (k == i or o or t.row < s.row - m or t.row > s.row + m) continue;
        if (t.last >= s.first - m and t.first <= s.last + m) return false;
    }
    return true;
}

fn unlawful(s: Slot) Slot {
    var out = s;
    out.lawful = false;
    return out;
}

const Turn = struct { at: Point, step: Point };
const Run = struct { step: Point, length: i32, turn: ?Turn };

/// The drawn run of `s`'s edge that leaves its port, and the run after its first turn. A route
/// may end at the port or at the tip; one ending at the tip runs on from it or turns there.
fn drawnRun(s: Slot, edges: []const sketch.EdgePath) ?Run {
    const tip = s.tip();
    for (edges) |ep| {
        if (declared(ep) != s.edge or ep.polyline.len < 2) continue;
        const pts = ep.polyline;
        const n = pts.len;
        const ends = [2][3]?Point{
            .{ pts[0], pts[1], if (n > 2) pts[2] else null },
            .{ pts[n - 1], pts[n - 2], if (n > 2) pts[n - 3] else null },
        };
        for (ends) |seg| {
            const p = seg[0].?;
            const q = seg[1].?;
            const step = unit(p, q) orelse continue;
            const len: i32 = @intCast(@abs(q.x - p.x) + @abs(q.y - p.y));
            const turn: ?Turn = if (seg[2]) |r| if (unit(q, r)) |st| .{ .at = q, .step = st } else null else null;
            if (p.x == s.port.x and p.y == s.port.y) return .{ .step = step, .length = len, .turn = turn };
            if (p.x != tip.x or p.y != tip.y) continue;
            if (step.x == s.step.x and step.y == s.step.y) return .{ .step = step, .length = len + 1, .turn = turn };
            if (step.x * s.step.x + step.y * s.step.y == 0) return .{ .step = s.step, .length = 1, .turn = .{ .at = tip, .step = step } };
        }
    }
    return null;
}

fn unit(p: Point, q: Point) ?Point {
    const dx = std.math.sign(q.x - p.x);
    const dy = std.math.sign(q.y - p.y);
    if ((dx == 0) == (dy == 0)) return null;
    return .{ .x = dx, .y = dy };
}

/// Whether the drawn routes keep `s`: its edge's run begins with the stretch, its hosts lie in
/// the nearer half, and nothing but that stretch, its own box, or no box at all stands in the
/// clearing. A claim still to be claimed again stands nowhere yet.
fn held(s: Slot, all: []const Slot, open: []const bool, i: usize, ink: Ink) bool {
    var begins = false;
    for (ink.edges) |ep| if (declared(ep) == s.edge) {
        if (s.reach(ep.polyline)) |d| begins = begins or s.holds(d);
    };
    if (!begins) return false;
    if (s.place == .ordinary and 2 * @as(i32, @intCast(s.last_host)) >= inkLength(s.edge, ink.edges)) return false;
    var y = s.row - 1;
    while (y <= s.row + 1) : (y += 1) {
        var x = s.first - 1;
        while (x <= s.last + 1) : (x += 1) {
            const c: Point = .{ .x = x, .y = y };
            if (inked(s, c, ink)) return false;
            for (all, open, 0..) |t, o, k| if (k != i and !o and y == t.row and x >= t.first and x <= t.last) return false;
        }
    }
    return true;
}

fn inked(s: Slot, c: Point, ink: Ink) bool {
    for (ink.nodes) |np| if (np.id != s.node and np.rect.contains(c)) return true;
    return onInk(c, ink, s);
}

/// Whether a route or a rail runs through `c`; with `own`, that slot's stretch does not count.
fn onInk(c: Point, ink: Ink, own: ?Slot) bool {
    for (ink.edges) |ep| {
        if (ep.polyline.len < 2) continue;
        if (own) |s| if (declared(ep) == s.edge and s.onStretch(c)) continue;
        for (ep.polyline[0 .. ep.polyline.len - 1], ep.polyline[1..]) |p, q| if (onSegment(p, q, c)) return true;
    }
    return onRail(c, ink.rails);
}

fn onRail(c: Point, rails: []const sketch.Rail) bool {
    for (rails) |rail| {
        if (rail.stem.len >= 2) for (rail.stem[0 .. rail.stem.len - 1], rail.stem[1..]) |p, q| if (onSegment(p, q, c)) return true;
        if (onSegment(rail.crossbar[0], rail.crossbar[1], c)) return true;
        for (rail.taps) |t| if (onSegment(t.at, t.landing, c)) return true;
    }
    return false;
}

fn portsAt(a: std.mem.Allocator, s: Slot, edges: []const sketch.EdgePath, np: sketch.NodePlacement) error{OutOfMemory}![]const Point {
    var out: std.ArrayListUnmanaged(Point) = .empty;
    for (edges) |ep| {
        if (declared(ep) == s.edge) continue;
        for ([2]sketch.Port{ ep.port_from, ep.port_to }) |port| if (port.node == np.id) try out.append(a, rp.portPoint(np, port));
    }
    return out.items;
}

fn inkLength(edge: sketch.EdgeId, edges: []const sketch.EdgePath) i32 {
    var total: i32 = 0;
    for (edges) |ep| {
        if (declared(ep) != edge or ep.polyline.len < 2) continue;
        for (ep.polyline[0 .. ep.polyline.len - 1], ep.polyline[1..]) |p, q| total += @intCast(@abs(p.x - q.x) + @abs(p.y - q.y));
    }
    return total;
}

fn declared(ep: sketch.EdgePath) sketch.EdgeId {
    return if (ep.origin == std.math.maxInt(sketch.EdgeId)) ep.id else ep.origin;
}

fn onSegment(p: Point, q: Point, c: Point) bool {
    if (p.x == q.x) return c.x == p.x and c.y >= @min(p.y, q.y) and c.y <= @max(p.y, q.y);
    if (p.y == q.y) return c.y == p.y and c.x >= @min(p.x, q.x) and c.x <= @max(p.x, q.x);
    return false;
}

test {
    _ = @import("slots_settle_test.zig");
}
