const std = @import("std");
const sg = @import("../sem_graph.zig");
const sketch = @import("../sketch.zig");
const sketch_clearance = @import("../sketch_clearance.zig");
const route_clearance = @import("route_clearance.zig");
const fan_mod = @import("fan.zig");
const NodeGeom = @import("node_geom.zig").NodeGeom;

const Point = sketch.Point;
const Points = std.ArrayListUnmanaged(Point);
const Placements = []const sketch.NodePlacement;
const Scene = route_clearance.Scene;
const none = std.math.maxInt(sketch.NodeId);

pub const Straight = struct {
    from: bool = false,
    to: bool = false,

    pub fn forEdge(edge: sg.Edge) Straight {
        return .{ .from = edge.arrow_from != .none, .to = edge.arrow_to != .none };
    }

    fn off(decorated: bool) i32 {
        return if (decorated) 2 else 1;
    }
};

pub const Lanes = struct {
    entry: u32 = 0,
    exit: u32 = 0,
};

pub fn path(e: sg.Edge, poly: []Point, from: sketch.Port, to: sketch.Port, role: sketch.EdgeRole) sketch.EdgePath {
    return .{ .id = e.id, .from = e.from, .to = e.to, .polyline = poly, .port_from = from, .port_to = to, .arrow_from = e.arrow_from, .arrow_to = e.arrow_to, .label = e.label, .kind = e.kind, .role = role, .origin = e.answersAs() orelse sg.SENTINEL };
}

pub fn findPlacement(placements: Placements, id: sg.NodeId) sketch.NodePlacement {
    return sketch.placementById(placements, id) orelse placements[0];
}

fn run(h: bool, p: Point) i32 {
    return if (h) p.x else p.y;
}

fn line(h: bool, p: Point) i32 {
    return if (h) p.y else p.x;
}

pub fn reconcileTerminalSide(poly: []Point, to_p: sketch.NodePlacement, port_to: sketch.Port) sketch.Port {
    if (poly.len < 2) return port_to;
    const prev = poly[poly.len - 2];
    const travel = sketch.Dir4.of(prev, poly[poly.len - 1]) orelse return port_to;
    if (travel != port_to.side) return port_to;
    const r = to_p.rect;
    const outside = switch (travel) {
        .south => prev.y < r.y,
        .north => prev.y > r.bottom() - 1,
        .east => prev.x < r.x,
        .west => prev.x > r.right() - 1,
    };
    if (!outside) return port_to;
    const flipped: sketch.Port = .{ .node = port_to.node, .side = travel.reverse(), .offset = port_to.offset };
    poly[poly.len - 1] = to_p.portPoint(flipped);
    return flipped;
}

const CornerFed = struct { bi: usize, b: Point, p: Point, lx: i32, ly: i32 };

fn cornerFed(poly: []const Point) ?CornerFed {
    if (poly.len < 3) return null;
    const c = poly[poly.len - 1];
    var bi: usize = poly.len - 2;
    while (bi > 0 and poly[bi].eql(c)) : (bi -= 1) {}
    if (bi == 0) return null;
    const b = poly[bi];
    const p = poly[bi - 1];
    const lx = c.x - b.x;
    const ly = c.y - b.y;
    const dx = b.x - p.x;
    const dy = b.y - p.y;
    if ((dx == 0) == (dy == 0)) return null;
    if (!((lx != 0 and dx == 0) or (ly != 0 and dy == 0))) return null;
    return .{ .bi = bi, .b = b, .p = p, .lx = lx, .ly = ly };
}

const Span = struct { h: bool, c: i32, lo: i32, hi: i32 };

fn spanOf(p: Point, q: Point) Span {
    const h = p.y == q.y;
    return .{ .h = h, .c = line(h, p), .lo = @min(run(h, p), run(h, q)), .hi = @max(run(h, p), run(h, q)) };
}

pub fn ensureBaseStub(poly: []Point, placements: Placements, from_id: sketch.NodeId, to_id: sketch.NodeId) bool {
    const fed = cornerFed(poly) orelse return false;
    if (@abs(fed.lx) + @abs(fed.ly) != 1) return false;
    const nb = fed.b.moved(-fed.lx, -fed.ly);
    const np = fed.p.moved(-fed.lx, -fed.ly);
    const s = spanOf(np, nb);
    if (sketch_clearance.lineTouchesAny(s.h, s.c, s.lo, s.hi, placements, from_id, to_id)) return false;
    poly[fed.bi] = nb;
    poly[fed.bi - 1] = np;
    return true;
}

pub fn satisfyApproach(a: std.mem.Allocator, poly: []Point, placements: Placements) error{OutOfMemory}![]Point {
    const fed = cornerFed(poly) orelse return poly;
    const bi = fed.bi;
    if (bi < 2 or (fed.lx != 0 and fed.ly != 0) or @abs(fed.lx) + @abs(fed.ly) != 2) return poly;
    const q = poly[bi - 2];
    const ux = std.math.sign(fed.lx);
    const uy = std.math.sign(fed.ly);
    const h = ux != 0;
    if (line(h, q) != line(h, fed.p)) return poly;
    const q_base = run(h, q);
    const p_base = run(h, fed.p);
    const np_base = p_base - (if (h) ux else uy);
    if (np_base == q_base or (p_base > q_base) != (np_base > q_base)) return poly;
    const nb = fed.b.moved(-ux, -uy);
    const np = fed.p.moved(-ux, -uy);
    var lo = run(h, poly[0]);
    var hi = lo;
    for (poly) |pt| {
        lo = @min(lo, run(h, pt));
        hi = @max(hi, run(h, pt));
    }
    if (run(h, nb) < lo or run(h, nb) > hi) return poly;
    const s = spanOf(np, nb);
    for (placements) |pl| if (pl.rect.lineTouches(s.h, s.c, s.lo, s.hi)) return poly;
    const grown = try a.dupe(Point, poly);
    grown[bi] = nb;
    grown[bi - 1] = np;
    return grown;
}

pub fn terminalsStraight(poly: []const Point, rule: Straight) bool {
    return !(rule.from and distanceToFirstTurn(poly, false) < 2) and !(rule.to and distanceToFirstTurn(poly, true) < 2);
}

fn distanceToFirstTurn(poly: []const Point, from_end: bool) i32 {
    var heading: ?Point = null;
    var walked: i32 = 0;
    var i: usize = 0;
    while (i + 1 < poly.len) : (i += 1) {
        const p = if (from_end) poly[poly.len - 1 - i] else poly[i];
        const q = if (from_end) poly[poly.len - 2 - i] else poly[i + 1];
        const step = p.unit(q);
        if (step.x == 0 and step.y == 0) continue;
        if (heading) |h| {
            if (!h.eql(step)) return walked;
        } else heading = step;
        walked += q.dist(p);
    }
    return walked;
}

pub fn routePolyline(a: std.mem.Allocator, dir: sg.Direction, from_p: sketch.NodePlacement, to_p: sketch.NodePlacement, port_from: sketch.Port, port_to: sketch.Port, virtuals: []const u32, geom: []const NodeGeom, placements: Placements, lanes: Lanes, straight: Straight) error{OutOfMemory}![]Point {
    const start = from_p.portPoint(port_from);
    const end = to_p.portPoint(port_to);
    const h = dir == .LR or dir == .RL;
    const forward = !h or end.x > start.x;
    if (virtuals.len > 0 and forward) {
        const g = geom[virtuals[0]];
        const centre: Point = .{ .x = g.x + @divTrunc(@as(i32, @intCast(g.w)), 2), .y = g.y + @divTrunc(@as(i32, @intCast(g.h)), 2) };
        return corridorRoute(a, h, start, end, line(h, centre), run(h, .{ .x = g.x, .y = g.y }), lanes, straight, placements, from_p.id, to_p.id);
    }
    const plain = try plainRoute(a, h, start, end, virtuals, geom, port_to.side, lanes.exit, straight);
    if (virtuals.len == 0 and forward) for (placements) |p| {
        if (p.id == from_p.id or p.id == to_p.id or !route_clearance.touchesForeignNode(plain, &.{p}, from_p.id, to_p.id)) continue;
        return corridorRoute(a, h, start, end, line(h, end), run(h, .{ .x = p.rect.x, .y = p.rect.y }), lanes, straight, placements, from_p.id, to_p.id);
    };
    return plain;
}

fn corridorRoute(a: std.mem.Allocator, h: bool, start: Point, end: Point, want: i32, top: i32, lanes: Lanes, straight: Straight, placements: Placements, from_id: sketch.NodeId, to_id: sketch.NodeId) error{OutOfMemory}![]Point {
    const s = run(h, start);
    const e = run(h, end);
    const lane: i32 = @intCast(lanes.exit);
    const enter = @max(top - 2 - @as(i32, @intCast(lanes.entry)), s + Straight.off(straight.from));
    const aligned = if (e - 2 - lane > enter) e - 2 - lane else if (straight.to) @max(e - 2, enter) else e - 1;
    const corridor = sketch_clearance.clearLine(h, want, @min(enter, aligned), @max(enter, aligned), placements, from_id, to_id, .{ .margin = true });
    var poly: Points = .empty;
    try poly.append(a, start);
    if (enter != s) try poly.append(a, Point.on(h, enter, line(h, start)));
    if (corridor != line(h, start)) try poly.append(a, Point.on(h, enter, corridor));
    if (aligned != enter) try poly.append(a, Point.on(h, aligned, corridor));
    if (line(h, end) != corridor) try poly.append(a, Point.on(h, aligned, line(h, end)));
    try poly.append(a, end);
    return poly.toOwnedSlice(a);
}

fn plainRoute(a: std.mem.Allocator, h: bool, start: Point, end: Point, virtuals: []const u32, geom: []const NodeGeom, to_side: sketch.Dir4, route_lane: u32, straight: Straight) error{OutOfMemory}![]Point {
    var poly: Points = .empty;
    try poly.append(a, start);
    var prev = start;
    for (virtuals) |idx| {
        const g = geom[idx];
        const c: Point = .{ .x = g.x + @divTrunc(@as(i32, @intCast(g.w)), 2), .y = g.y + @divTrunc(@as(i32, @intCast(g.h)), 2) };
        if (run(h, c) != run(h, prev)) try poly.append(a, Point.on(h, run(h, c), line(h, prev)));
        if (line(h, c) != line(h, prev)) try poly.append(a, c);
        prev = c;
    }
    if (virtuals.len != 0) {
        if (run(h, end) != run(h, prev)) try poly.append(a, Point.on(h, run(h, end), line(h, prev)));
    } else if (line(h, end) != line(h, prev)) {
        const span: i32 = @intCast(@abs(run(h, end) - run(h, prev)));
        const want: i32 = (if (span >= 2) @as(i32, 2) else 1) + @as(i32, @intCast(route_lane));
        const jog = run(h, end.stepBy(to_side, jogPad(want, span, straight)));
        try poly.append(a, Point.on(h, jog, line(h, prev)));
        try poly.append(a, Point.on(h, jog, line(h, end)));
    }
    try poly.append(a, end);
    return poly.toOwnedSlice(a);
}

pub fn jogPad(want: i32, span: i32, straight: Straight) i32 {
    const lo = Straight.off(straight.to);
    const hi = span - Straight.off(straight.from);
    if (lo > hi) return @max(@min(want, span - 1), 1);
    return @max(@min(want, hi), lo);
}

pub fn detourLimit(routed: usize) u32 {
    return @intCast(@min(2 * @as(u64, routed) + 2, 64));
}

fn offSideClearLine(horizontal: bool, want: i32, lo: i32, hi: i32, placements: Placements, outward: i32) i32 {
    const found = sketch_clearance.clearLine(horizontal, want, lo, hi, placements, none, none, .{});
    return if ((found - want) * outward >= 0) found else want;
}

pub const ROW_REACH: u32 = 2;

pub const Rows = struct { source_extra: u32 = 0, target_extra: u32 = 0 };

pub fn outsideDetour(a: std.mem.Allocator, direction: sg.Direction, from: sketch.NodePlacement, to: sketch.NodePlacement, port_from: sketch.Port, port_to: sketch.Port, placements: Placements, distance: u32, straight: Straight, rows: Rows) error{OutOfMemory}!?[]Point {
    const h = direction == .TD or direction == .BT;
    const start = from.portPoint(port_from);
    const end = to.portPoint(port_to);
    var lo = @min(run(h, start), run(h, end));
    var hi = @max(run(h, start), run(h, end));
    for (placements) |p| {
        lo = @min(lo, if (h) p.rect.x else p.rect.y);
        hi = @max(hi, (if (h) p.rect.right() else p.rect.bottom()) - 1);
    }
    const offset: i32 = @intCast(distance + 2);
    const outside = if (distance % 2 == 0) lo - offset else hi + offset;
    const src_out: i32 = if (port_from.side == @as(sketch.Dir4, if (h) .south else .east)) 1 else -1;
    const tgt_out: i32 = if (port_to.side == @as(sketch.Dir4, if (h) .north else .west)) -1 else 1;
    const source = offSideClearLine(h, line(h, start) + src_out * (Straight.off(straight.from) + @as(i32, @intCast(rows.source_extra))), @min(outside, run(h, start)), @max(outside, run(h, start)), placements, src_out);
    const target = offSideClearLine(h, line(h, end) + tgt_out * (Straight.off(straight.to) + @as(i32, @intCast(rows.target_extra))), @min(outside, run(h, end)), @max(outside, run(h, end)), placements, tgt_out);
    if (rows.source_extra != 0 and !pushedRunClear(h, start, src_out, source, outside, placements)) return null;
    if (rows.target_extra != 0 and !pushedRunClear(h, end, tgt_out, target, outside, placements)) return null;
    const poly = [_]Point{ start, Point.on(h, run(h, start), source), Point.on(h, outside, source), Point.on(h, outside, target), Point.on(h, run(h, end), target), end };
    return try a.dupe(Point, &poly);
}

fn pushedRunClear(h: bool, port: Point, outward: i32, at: i32, outside: i32, placements: Placements) bool {
    const along = run(h, port);
    if (sketch_clearance.lineTouchesAny(h, at, @min(outside, along), @max(outside, along), placements, none, none)) return false;
    const leg = line(h, port) + outward;
    return !sketch_clearance.lineTouchesAny(!h, along, @min(leg, at), @max(leg, at), placements, none, none);
}

pub fn shiftInteriorRun(a: std.mem.Allocator, polyline: []const Point, direction: sg.Direction, distance: u32) error{OutOfMemory}![]Point {
    const shifted = try a.dupe(Point, polyline);
    if (shifted.len < 4) return shifted;
    const delta: i32 = @intCast(distance);
    for (1..shifted.len - 2) |i| {
        const horizontal = shifted[i].y == shifted[i + 1].y;
        if ((direction == .TD or direction == .BT) != horizontal) continue;
        const d = if (direction == .TD or direction == .LR) delta else -delta;
        for (shifted[i .. i + 2]) |*p| p.* = if (horizontal) p.moved(0, d) else p.moved(d, 0);
        break;
    }
    return shifted;
}

pub fn clearInvisiblePath(sc: Scene, edge: sketch.EdgeId, from: sketch.NodePlacement, to: sketch.NodePlacement, port_from: sketch.Port, port_to: sketch.Port) error{OutOfMemory}![]Point {
    const start = from.portPoint(port_from);
    const end = to.portPoint(port_to);
    for ([_]bool{ false, true }) |h| {
        const first = sc.placements[0].rect;
        var lo = if (h) first.y else first.x;
        var hi = (if (h) first.bottom() else first.right()) - 1;
        for (sc.placements[1..]) |p| {
            lo = @min(lo, if (h) p.rect.y else p.rect.x);
            hi = @max(hi, (if (h) p.rect.bottom() else p.rect.right()) - 1);
        }
        var via = lo;
        while (via <= hi) : (via += 1) {
            const dogleg = [_]Point{ start, Point.on(h, run(h, start), via), Point.on(h, run(h, end), via), end };
            const poly = try sc.a.dupe(Point, &dogleg);
            if (!try sc.blocked(.{ .edge = edge, .from = from.id, .to = to.id }, poly)) return poly;
        }
    }
    return &.{};
}

fn emitDodgedDescent(a: std.mem.Allocator, pts: *Points, sx: i32, tx: i32, jog_y: i32, rail_y: i32, corridor: i32) error{OutOfMemory}!void {
    try pts.append(a, .{ .x = sx, .y = jog_y });
    if (corridor != sx) try pts.append(a, .{ .x = corridor, .y = jog_y });
    if (rail_y != jog_y) try pts.append(a, .{ .x = corridor, .y = rail_y });
    if (tx != corridor) try pts.append(a, .{ .x = tx, .y = rail_y });
}

fn endRailRunAt(a: std.mem.Allocator, pts: *Points, corridor: i32, rail_y: i32) error{OutOfMemory}!void {
    const n = pts.items.len;
    const prev = pts.items[n - 2];
    if (prev.y != rail_y) {
        try pts.append(a, .{ .x = corridor, .y = rail_y });
    } else if (prev.x == corridor) {
        _ = pts.pop();
    } else pts.items[n - 1] = .{ .x = corridor, .y = rail_y };
}

pub fn fanPolyline(a: std.mem.Allocator, dir: sg.Direction, fan: fan_mod.Fan, pivot_p: sketch.NodePlacement, peer_p: sketch.NodePlacement, source_port: sketch.Port, target_port: sketch.Port, role: fan_mod.ChildRole, member_lane: u32, dodge_y: ?i32, placements: Placements, straight: Straight) error{OutOfMemory}![]Point {
    const off_source = Straight.off(straight.from);
    const out = fan.direction == .out;
    const source_p = if (out) pivot_p else peer_p;
    const target_p = if (out) peer_p else pivot_p;
    const sid = source_p.id;
    const tid = target_p.id;
    const south_flow = dir == .TD;
    const s = source_p.portPoint(source_port);
    const t = target_p.portPoint(target_port);
    const lane: i32 = @intCast(member_lane);
    var pts: Points = .empty;
    try pts.append(a, s);

    if (out and fan.rows > 1 and south_flow) {
        const rail = @max(peer_p.rect.y - 2 - lane, s.y + off_source);
        if (sketch_clearance.columnTouchesAny(s.x, s.y + 1, rail, placements, sid, tid)) {
            const jog_y = @max(dodge_y orelse s.y + off_source, s.y + off_source);
            try emitDodgedDescent(a, &pts, s.x, t.x, jog_y, rail, sketch_clearance.clearLine(false, t.x, jog_y, rail, placements, sid, tid, .{}));
        } else {
            try pts.append(a, .{ .x = s.x, .y = rail });
            if (t.x != s.x) try pts.append(a, .{ .x = t.x, .y = rail });
        }
        try pts.append(a, .{ .x = t.x, .y = peer_p.rect.y });
        return pts.toOwnedSlice(a);
    }
    if (!out and fan.rows > 1 and south_flow) {
        const rail = s.y + 2;
        try pts.append(a, .{ .x = s.x, .y = rail });
        if (sketch_clearance.columnTouchesAny(t.x, rail, t.y - 1, placements, sid, tid)) {
            const land_y = t.y - 2;
            const corridor = sketch_clearance.clearLine(false, t.x, rail, land_y, placements, sid, tid, .{});
            if (corridor != s.x) try pts.append(a, .{ .x = corridor, .y = rail });
            if (land_y != rail) try pts.append(a, .{ .x = corridor, .y = land_y });
            if (t.x != corridor) try pts.append(a, .{ .x = t.x, .y = land_y });
        } else if (t.x != s.x) try pts.append(a, .{ .x = t.x, .y = rail });
        try pts.append(a, t);
        return pts.toOwnedSlice(a);
    }
    var rail_y: i32 = if (south_flow) @max(t.y - 2 - lane, s.y + off_source) else @min(t.y + 2 + lane, s.y - off_source);
    if (out and fan.labeled and south_flow) {
        const rise = if (fan.end_only) fan.end_rise else fan_mod.LABEL_RUN_EXTRA_ROWS - 1 + fan.end_rise;
        const raised = rail_y - @as(i32, @intCast(rise));
        if (raised > s.y) rail_y = raised;
    }
    if (role != .center) {
        if (sketch_clearance.columnTouchesAny(s.x, s.y + 1, rail_y, placements, sid, tid)) {
            const jog_y = @max(dodge_y orelse s.y + off_source, s.y + off_source);
            try emitDodgedDescent(a, &pts, s.x, t.x, jog_y, rail_y, sketch_clearance.clearLine(false, s.x, jog_y, rail_y, placements, sid, tid, .{ .margin = true }));
        } else {
            try pts.append(a, .{ .x = s.x, .y = rail_y });
            if (t.x != s.x) try pts.append(a, .{ .x = t.x, .y = rail_y });
        }
        const land_y = t.y - 2;
        if (land_y > rail_y and sketch_clearance.columnTouchesAny(t.x, rail_y + 1, t.y - 1, placements, sid, tid)) {
            const corridor = sketch_clearance.clearLine(false, t.x, rail_y, land_y, placements, sid, tid, .{ .margin = true });
            if (corridor != t.x) {
                try endRailRunAt(a, &pts, corridor, rail_y);
                try pts.append(a, .{ .x = corridor, .y = land_y });
                try pts.append(a, .{ .x = t.x, .y = land_y });
            }
        }
    }
    try pts.append(a, t);
    return pts.toOwnedSlice(a);
}
