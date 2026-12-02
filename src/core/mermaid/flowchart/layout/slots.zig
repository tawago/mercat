const std = @import("std");
const prim = @import("prim");
const sg = @import("../sem_graph.zig");
const sketch = @import("../sketch.zig");
const rp = @import("routing_polyline.zig");

const Slot = sketch.Slot;

/// One slot for each end label of an edge inside this part, from the port the plan gives that end:
/// past the decoration and its base, right of a vertical end run and below a horizontal one. With
/// `flip` the drawing is turned upside down afterwards, so the row goes above here.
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
        if (e.isStandIn() or e.from == e.to) continue;
        const id = e.answersAs() orelse continue;
        const ep = plan.forEdge(e.id) orelse continue;
        for (e.endLabelsOf(graph.end_labels), 0..) |maybe, k| {
            const el = maybe orelse continue;
            const at_source = el.node == e.from;
            const port = if (at_source) ep.source else ep.target;
            const np = sketch.placementById(placements, port.node) orelse continue;
            const decorated = (if (at_source) e.arrow_from else e.arrow_to) != .none;
            try out.append(a, place(id, @intCast(k), el, rp.portPoint(np, port), port.side, decorated, flip));
        }
    }
    return out.toOwnedSlice(a);
}

pub fn place(edge: sg.EdgeId, end: u1, el: prim.EndLabel, port: sketch.Point, side: sketch.Dir4, decorated: bool, flip: bool) Slot {
    const step: sketch.Point = switch (side) {
        .north => .{ .x = 0, .y = -1 },
        .south => .{ .x = 0, .y = 1 },
        .west => .{ .x = -1, .y = 0 },
        .east => .{ .x = 1, .y = 0 },
    };
    const w: u32 = @intCast(@max(prim.displayWidth(el.text), 1));
    const first_host = firstHost(decorated);
    var s: Slot = .{
        .edge = edge,
        .end = end,
        .node = el.node,
        .text = el.text,
        .port = port,
        .step = step,
        .first_host = first_host,
        .last_host = first_host,
        .row = 0,
        .first = 0,
        .last = 0,
    };
    const host = s.along(first_host);
    if (s.vertical()) {
        s.row = host.y;
        s.first = host.x + 1;
    } else {
        s.last_host = lastHost(decorated, w, false);
        s.row = if (flip) host.y - 1 else host.y + 1;
        s.first = @min(host.x, s.along(s.last_host).x);
    }
    s.last = s.first + @as(i32, @intCast(w)) - 1;
    return s;
}

/// Cells from the port to an end label's first host cell: past the decoration and its base.
pub fn firstHost(decorated: bool) u32 {
    return 1 + 2 * @as(u32, @intFromBool(decorated));
}

/// Cells from the port to its last host cell: one beside a vertical end run, its width under a
/// horizontal one.
pub fn lastHost(decorated: bool, width: u32, vertical: bool) u32 {
    return firstHost(decorated) + if (vertical) 0 else @max(width, 1) - 1;
}

/// Cells from the port to the first cell past the clearing along the end run: a turn there keeps
/// out of the clearing on either side.
pub fn pastClearing(decorated: bool, width: u32, vertical: bool) u32 {
    return lastHost(decorated, width, vertical) + 2;
}

/// Ink an edge needs, port to port, so this end's host cells lie in the half nearer it.
pub fn nearerHalf(decorated: bool, width: u32, vertical: bool) u32 {
    return 2 * lastHost(decorated, width, vertical) + 1;
}

/// Offset to the next port on a face, past this end's slot and its clearing: right of a vertical
/// end run the text, then the clearing past it and two spare cells; below a horizontal one the
/// slot row and the clearing.
pub fn faceRoom(width: u32, vertical: bool) u32 {
    return if (vertical) width + 4 else 3;
}

/// Whether a route keeps the slots: the edge's own end runs begin with their stretch, and no ink
/// but a stretch enters a clearing.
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

/// The slots the next routing attempt keeps once a route keeping `keep` is not found: first the
/// other edges' slots, then none; null when nothing is left to give up.
pub fn relaxed(a: std.mem.Allocator, slots: []const Slot, keep: []const Slot, edge: ?sg.EdgeId) error{OutOfMemory}!?[]const Slot {
    if (keep.len == 0) return null;
    if (keep.ptr != slots.ptr or edge == null) return &.{};
    var foreign: std.ArrayListUnmanaged(Slot) = .empty;
    for (slots) |s| if (s.edge != edge.?) try foreign.append(a, s);
    if (foreign.items.len == slots.len) return &.{};
    return try foreign.toOwnedSlice(a);
}

/// Whether a relation's two end labels keep two blank cells between them, counted along the end
/// runs of a route that begins with both stretches.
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

/// Whether `edge` has a slot at `node`.
pub fn at(slots: []const Slot, edge: sg.EdgeId, node: sg.NodeId) bool {
    for (slots) |s| if (s.edge == edge and s.node == node) return true;
    return false;
}

/// Cells from the port to the last host cell of `edge`'s slot at `node`; 0 without one.
pub fn lastHostAt(slots: []const Slot, edge: sg.EdgeId, node: sg.NodeId) u32 {
    for (slots) |s| if (s.edge == edge and s.node == node) return s.last_host;
    return 0;
}

test {
    _ = @import("slots_test.zig");
}
