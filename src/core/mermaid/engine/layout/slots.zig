const std = @import("std");
const prim = @import("prim");
const sg = @import("../sem_graph.zig");
const sketch = @import("../sketch.zig");
const rp = @import("routing_polyline.zig");
const border = @import("slots_border.zig");

const Slot = sketch.Slot;

pub fn claim(
    a: std.mem.Allocator,
    graph: sg.SemGraph,
    placements: []const sketch.NodePlacement,
    plan: anytype,
    flip: bool,
) error{OutOfMemory}![]const Slot {
    if (graph.end_labels.len == 0) return &.{};
    var out: std.ArrayListUnmanaged(Slot) = .empty;
    for (graph.edges) |e| {
        if (e.isStandIn()) continue;
        const id = e.answersAs() orelse continue;
        const ep = plan.forEdge(e.id) orelse continue;
        var pair: [2]?Slot = .{ null, null };
        var points: [2]sketch.Point = .{ .{ .x = 0, .y = 0 }, .{ .x = 0, .y = 0 } };
        var placed = true;
        for ([2]sketch.Port{ ep.source, ep.target }, &points) |port, *pt| {
            const np = sketch.placementById(placements, port.node) orelse {
                placed = false;
                continue;
            };
            pt.* = rp.portPoint(np, port);
        }
        for (e.endLabelsOf(graph.end_labels), 0..) |maybe, k| {
            const el = maybe orelse continue;
            const at_source = if (e.from == e.to) el.at_source else el.node == e.from;
            const port = if (at_source) ep.source else ep.target;
            if (sketch.placementById(placements, port.node) == null) continue;
            const decorated = (if (at_source) e.arrow_from else e.arrow_to) != .none;
            pair[k] = place(id, @intCast(k), el, points[@intFromBool(!at_source)], port.side, decorated, flip);
        }
        if (e.from != e.to and placed) try underTips(a, &pair, points, e.id, placements, plan, flip);
        for (pair) |maybe| if (maybe) |sl| try out.append(a, sl);
    }
    return out.toOwnedSlice(a);
}

fn underTips(a: std.mem.Allocator, pair: *[2]?Slot, points: [2]sketch.Point, edge: sg.EdgeId, placements: []const sketch.NodePlacement, plan: anytype, flip: bool) error{OutOfMemory}!void {
    if (points[0].y != points[1].y) return;
    const length: i32 = @intCast(@abs(points[1].x - points[0].x));
    const run = [2]sketch.Point{ points[0], points[1] };
    for (pair) |*maybe| if (maybe.*) |sl| {
        if (!facing(sl, points)) return;
        if (2 * @as(i32, @intCast(sl.last_host)) >= length) maybe.* = try tryBorder(a, sl, edge, placements, plan, flip);
    };
    for (0..2) |_| {
        const s = pair[0] orelse return;
        const t = pair[1] orelse return;
        if (apart(s, t, &run)) return;
        const k: usize = if (s.place == .ordinary) 0 else if (t.place == .ordinary) 1 else return;
        const next = try tryBorder(a, pair[k].?, edge, placements, plan, flip);
        if (next.place == .ordinary) return;
        pair[k] = next;
    }
}

fn facing(sl: Slot, points: [2]sketch.Point) bool {
    if (sl.vertical()) return false;
    const other = if (sl.port.x == points[0].x) points[1] else points[0];
    return (other.x - sl.port.x) * sl.step.x > 0;
}

fn tryBorder(a: std.mem.Allocator, sl: Slot, edge: sg.EdgeId, placements: []const sketch.NodePlacement, plan: anytype, flip: bool) error{OutOfMemory}!Slot {
    const np = sketch.placementById(placements, sl.node) orelse return sl;
    var ports: std.ArrayListUnmanaged(sketch.Point) = .empty;
    defer ports.deinit(a);
    for (plan.edges) |other| {
        if (other.edge == edge) continue;
        for ([2]sketch.Port{ other.source, other.target }) |port| if (port.node == sl.node) try ports.append(a, rp.portPoint(np, port));
    }
    const b = border.place(sl, flip);
    return if (border.fits(b, np, ports.items, flip)) b else sl;
}

pub fn place(edge: sg.EdgeId, end: u1, el: prim.EndLabel, port: sketch.Point, side: sketch.Dir4, decorated: bool, flip: bool) Slot {
    const step: sketch.Point = switch (side) {
        .north => .{ .x = 0, .y = -1 },
        .south => .{ .x = 0, .y = 1 },
        .west => .{ .x = -1, .y = 0 },
        .east => .{ .x = 1, .y = 0 },
    };
    const s: Slot = .{
        .edge = edge,
        .end = end,
        .node = el.node,
        .text = el.text,
        .port = port,
        .step = step,
        .first_host = 0,
        .last_host = 0,
        .row = 0,
        .first = 0,
        .last = 0,
        .decorated = decorated,
    };
    return hostedAt(s, firstHost(decorated), flip);
}

pub fn hostedAt(base: Slot, first_host: u32, flip: bool) Slot {
    const w: u32 = @intCast(@max(prim.displayWidth(base.text), 1));
    var s = base;
    s.place = .ordinary;
    s.first_host = first_host;
    s.last_host = first_host;
    const host = s.along(first_host);
    if (s.vertical()) {
        s.row = host.y;
        s.first = host.x + 1;
    } else {
        s.last_host = first_host + w - 1;
        s.row = if (flip) host.y - 1 else host.y + 1;
        s.first = @min(host.x, s.along(s.last_host).x);
    }
    s.last = s.first + @as(i32, @intCast(w)) - 1;
    return s;
}

pub fn firstHost(decorated: bool) u32 {
    return 1 + @as(u32, @intFromBool(decorated));
}

pub fn lastHost(decorated: bool, width: u32, vertical: bool) u32 {
    return firstHost(decorated) + if (vertical) 0 else @max(width, 1) - 1;
}

pub fn pastClearing(decorated: bool, width: u32, vertical: bool) u32 {
    return lastHost(decorated, width, vertical) + 2;
}

pub fn nearerHalf(decorated: bool, width: u32, vertical: bool) u32 {
    return 2 * lastHost(decorated, width, vertical) + 1;
}

pub fn faceRoom(width: u32, vertical: bool) u32 {
    return if (vertical) width + 4 else 3;
}

pub fn kept(slots: []const Slot, edge: ?sg.EdgeId, poly: []const sketch.Point) bool {
    if (slots.len == 0) return true;
    for (slots, 0..) |s, i| {
        const own = edge != null and s.edge == edge.?;
        if (own and !beginsWith(s, poly)) return false;
        if (own) for (slots[i + 1 ..]) |t| if (t.edge == s.edge and !apart(s, t, poly)) return false;
        if (poly.len < 2) continue;
        for (poly[0 .. poly.len - 1], poly[1..]) |p, q| if (entersClearing(s, own, p, q)) return false;
    }
    return true;
}

pub fn relaxed(a: std.mem.Allocator, slots: []const Slot, keep: []const Slot, edge: ?sg.EdgeId) error{OutOfMemory}!?[]const Slot {
    if (keep.len == 0) return null;
    if (keep.ptr != slots.ptr or edge == null) return &.{};
    var foreign: std.ArrayListUnmanaged(Slot) = .empty;
    for (slots) |s| if (s.edge != edge.?) try foreign.append(a, s);
    if (foreign.items.len == slots.len) return &.{};
    return try foreign.toOwnedSlice(a);
}

pub fn apart(s: Slot, t: Slot, poly: []const sketch.Point) bool {
    const rs = s.reach(poly) orelse return false;
    const rt = t.reach(poly) orelse return false;
    const ls: i32 = @intCast(s.last_host);
    const lt: i32 = @intCast(t.last_host);
    if (s.distance(t.along(t.last_host))) |d| return d - ls - 1 >= 2;
    const shared = @intFromBool(eq(s.along(@intCast(rs)), t.along(@intCast(rt))));
    return (rs - ls) + (rt - lt) - shared >= 2;
}

fn beginsWith(s: Slot, poly: []const sketch.Point) bool {
    return s.holds(s.reach(poly) orelse return false);
}

fn entersClearing(s: Slot, own: bool, p: sketch.Point, q: sketch.Point) bool {
    var y = s.row - 1;
    while (y <= s.row + 1) : (y += 1) {
        var x = s.first - 1;
        while (x <= s.last + 1) : (x += 1) {
            const c: sketch.Point = .{ .x = x, .y = y };
            if (!onSegment(p, q, c)) continue;
            if (own and s.onStretch(c)) continue;
            return true;
        }
    }
    return false;
}

fn onSegment(p: sketch.Point, q: sketch.Point, c: sketch.Point) bool {
    if (p.x == q.x) return c.x == p.x and c.y >= @min(p.y, q.y) and c.y <= @max(p.y, q.y);
    if (p.y == q.y) return c.y == p.y and c.x >= @min(p.x, q.x) and c.x <= @max(p.x, q.x);
    return false;
}

fn eq(p: sketch.Point, q: sketch.Point) bool {
    return p.x == q.x and p.y == q.y;
}

pub fn allKept(s: sketch.Sketch) bool {
    if (s.slots_omitted > 0) return false;
    for (s.slots) |sl| {
        if (!sl.lawful) return false;
        if (sl.place == .border) continue;
        if (2 * @as(i64, sl.last_host) >= sketch.inkLength(s, sl.edge)) return false;
    }
    return true;
}

pub fn of(slots: []const Slot, edge: sg.EdgeId) bool {
    for (slots) |s| if (s.edge == edge) return true;
    return false;
}

pub fn at(slots: []const Slot, edge: sg.EdgeId, node: sg.NodeId) bool {
    for (slots) |s| if (s.edge == edge and s.node == node) return true;
    return false;
}

pub fn lastHostAt(slots: []const Slot, edge: sg.EdgeId, node: sg.NodeId) u32 {
    for (slots) |s| if (s.edge == edge and s.node == node) return s.last_host;
    return 0;
}

test {
    _ = @import("slots_test.zig");
    _ = @import("slots_border.zig");
    _ = @import("slots_settle.zig");
}
