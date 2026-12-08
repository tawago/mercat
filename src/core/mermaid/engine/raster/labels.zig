const std = @import("std");
const sketch = @import("../sketch.zig");
const lattice = @import("../lattice.zig");
const text = @import("text.zig");

const Point = sketch.Point;

pub const Omission = enum { unrouted_host, no_room, no_faithful_place };
pub const EndDefect = Defect;
pub const Form = enum { on_run, beside_run };

pub const EdgeLabel = struct {
    origin: sketch.EdgeId,
    form: ?Form = null,
    first_choice: bool = false,
    omitted: ?Omission = null,
};

pub const LabelPlan = struct {
    edges: []const EdgeLabel = &.{},
    ends: []const EndPlacement = &.{},
    node_dropped: u32 = 0,
    cluster_dropped: u32 = 0,

    pub fn omittedRouted(self: LabelPlan) u32 {
        var n: u32 = 0;
        for (self.edges) |e| n += @intFromBool(e.omitted != null and e.omitted != .unrouted_host);
        return n;
    }

    pub fn dropped(self: LabelPlan) u32 {
        var n: u32 = self.node_dropped + self.cluster_dropped;
        for (self.edges) |e| n += @intFromBool(e.omitted != null);
        for (self.ends) |e| n += @intFromBool(e.omitted != null);
        return n;
    }

    pub fn displaced(self: LabelPlan) u32 {
        var n: u32 = 0;
        for (self.edges) |e| n += @intFromBool(e.form != null and !e.first_choice);
        return n;
    }
};

pub fn rasterizeLabels(allocator: std.mem.Allocator, lat: *lattice.Lattice, s: sketch.Sketch) error{OutOfMemory}!LabelPlan {
    std.debug.assert(lat.glyphs.len == 0);
    var glyphs: text.GlyphTable = .{ .allocator = allocator };
    var plan: LabelPlan = .{};
    var edges: std.ArrayList(EdgeLabel) = .empty;
    var ends: std.ArrayList(EndPlacement) = .empty;

    for (s.nodes) |np| {
        if (np.lines.len != 0 and !try nodeLabel(lat, np, &glyphs)) plan.node_dropped += 1;
    }
    try writeSlots(allocator, lat, s, &glyphs, &ends);
    const kept: Kept = .{ .slots = s.slots, .ends = try readings(allocator, s) };

    for (s.edges) |ep| {
        const lbl = ep.label orelse continue;
        if (lbl.len == 0) continue;
        const run = try glyphs.run(lbl);
        const unrouted: EdgeLabel = .{ .origin = ep.origin, .omitted = .unrouted_host };
        try edges.append(allocator, if (ep.routed()) try midLabel(allocator, lat, ep.id, ep.origin, .{ ep.from, ep.to }, ep.polyline, run, ep.label_left_of_run, kept) else unrouted);
    }
    for (s.rails) |rail| for (rail.taps) |tap| {
        const lbl = tap.label orelse continue;
        if (lbl.len == 0) continue;
        const run = try glyphs.run(lbl);
        const dropper = [2]Point{ tap.at, tap.landing };
        try edges.append(allocator, try midLabel(allocator, lat, tap.edge, tap.origin, .{ rail.pivot, tap.node }, &dropper, run, false, kept));
    };
    for (s.clusters) |cf| {
        if (cf.label.len != 0 and !try frameLabel(lat, cf, &glyphs)) plan.cluster_dropped += 1;
    }
    try placeEnds(allocator, lat, s, &glyphs, &ends);

    plan.ends = ends.items;
    plan.edges = edges.items;
    lat.glyphs = glyphs.entries.items;
    return plan;
}

fn nodeLabel(lat: *lattice.Lattice, np: sketch.NodePlacement, glyphs: *text.GlyphTable) error{OutOfMemory}!bool {
    var wrote: u32 = 0;
    for (np.lines, 0..) |_, k| {
        const tl = np.textLine(k, false) orelse break;
        const row = np.rect.y + @as(i32, @intCast(tl.off));
        if (row < 0 or row >= lat.height or tl.first < 0) continue;
        wrote += (try text.typeset(lat, glyphs, tl.fit, @intCast(tl.first), @intCast(row), np.id)).wrote;
    }
    return wrote > 0;
}

fn frameLabel(lat: *lattice.Lattice, cf: sketch.ClusterFrame, glyphs: *text.GlyphTable) error{OutOfMemory}!bool {
    if (cf.rect.w < 6 or cf.rect.h < 2 or cf.rect.y < 0 or cf.rect.y >= lat.height or cf.rect.x + 2 < 0) return false;
    const row: u32 = @intCast(cf.rect.y);
    const lead: u32 = @intCast(cf.rect.x + 2);
    if (lead < lat.width) text.writeGlyph(lat, lead, row, ' ');
    const set = try text.typeset(lat, glyphs, sketch.fitToWidth(cf.label, cf.rect.w - 5), lead + 1, row, null);
    if (set.end < lat.width) text.writeGlyph(lat, set.end, row, ' ');
    return lead < lat.width or set.wrote > 0;
}

pub const Host = struct {
    edge: lattice.EdgeId,
    ends: [2]lattice.NodeId,
    horizontal: bool,
    lo: Point,
    hi: Point,

    pub fn of(edge: lattice.EdgeId, ends: [2]lattice.NodeId, p: Point, q: Point) Host {
        return .{ .edge = edge, .ends = ends, .horizontal = p.x != q.x, .lo = .{ .x = @min(p.x, q.x), .y = @min(p.y, q.y) }, .hi = .{ .x = @max(p.x, q.x), .y = @max(p.y, q.y) } };
    }

    fn endsAt(self: Host, node: lattice.NodeId) bool {
        return node == self.ends[0] or node == self.ends[1];
    }

    fn longerFirst(_: void, a: Host, b: Host) bool {
        return a.lo.dist(a.hi) > b.lo.dist(b.hi);
    }
};

// test: "the longest own run hosts the label first; a short own run that takes it on the run beats a place beside the long one, and counts as displaced"
fn midLabel(allocator: std.mem.Allocator, lat: *lattice.Lattice, edge: lattice.EdgeId, origin: sketch.EdgeId, ends: [2]lattice.NodeId, polyline: []const Point, run: text.Run, left_of_run: bool, kept: Kept) error{OutOfMemory}!EdgeLabel {
    var hosts: std.ArrayList(Host) = .empty;
    var it = sketch.geom.runs(polyline);
    while (it.next()) |r| {
        if ((r[0].x == r[1].x) != (r[0].y == r[1].y)) try hosts.append(allocator, Host.of(edge, ends, r[0], r[1]));
    }
    std.sort.insertion(Host, hosts.items, {}, Host.longerFirst);

    var label: EdgeLabel = .{ .origin = origin };
    for (hosts.items, 0..) |h, i| if (onRun(lat, h, run, kept)) {
        label.form = .on_run;
        label.first_choice = i == 0;
        return label;
    };
    label.omitted = beside(lat, hosts.items, run, left_of_run, kept);
    if (label.omitted == null) label.form = .beside_run;
    return label;
}

const MiddleOut = struct {
    lo: i32,
    hi: i32,
    mid: i32,
    d: i32 = 0,
    upper: bool = false,

    fn init(lo: i32, hi: i32) MiddleOut {
        return .{ .lo = lo, .hi = hi, .mid = @divTrunc(lo + hi, 2) };
    }

    fn next(self: *MiddleOut) ?i32 {
        while (self.mid - self.d >= self.lo or self.mid + self.d <= self.hi) {
            self.upper = !self.upper;
            if (self.upper) {
                if (self.mid - self.d >= self.lo) return self.mid - self.d;
            } else {
                const t = self.mid + self.d;
                self.d += 1;
                if (t - 1 >= self.mid and t <= self.hi) return t;
            }
        }
        return null;
    }
};

pub const Kept = struct {
    slots: []const sketch.Slot = &.{},
    ends: []const Reading = &.{},

    fn holds(kept: Kept, lx: i32, row: i32, cc: i32) bool {
        for (kept.slots) |s| {
            var x = lx;
            while (x < lx + cc) : (x += 1) if (s.inClearing(.{ .x = x, .y = row })) return true;
        }
        return false;
    }
};

pub const Relation = enum { none, private, piercing, joined, rail_interior, foreign_run, own_box, foreign_box, frame, decoration, label };

pub fn relationAt(lat: *const lattice.Lattice, h: Host, x: i32, y: i32) Relation {
    const cell = lat.cell(.{ .x = x, .y = y }) orelse return .none;
    return switch (cell.occupant) {
        .empty => .none,
        .label_char, .label_cont => .label,
        .arrowhead => .decoration,
        .cluster_border => .frame,
        .node_border => |b| if (h.endsAt(b.node)) .own_box else .foreign_box,
        .node_interior => |n| if (h.endsAt(n)) .own_box else .foreign_box,
        .edge_segment => |seg| if (seg.edge == h.edge) switch (seg.cohabit) {
            .crossed => .piercing,
            .joined => .joined,
            .alone => if (seg.role == .fan_out_rail or seg.role == .fan_in_rail) .rail_interior else .private,
        } else if ((if (h.horizontal) y == h.lo.y else x == h.lo.x) and cell.neighbours.along(!h.horizontal))
            .piercing
        else
            .foreign_run,
    };
}

fn alongAt(lat: *const lattice.Lattice, x: i32, y: i32, horizontal: bool) bool {
    const cell = lat.cell(.{ .x = x, .y = y }) orelse return false;
    return cell.neighbours.along(horizontal);
}

pub fn free(lat: *const lattice.Lattice, lx: i32, ly: i32, cc: i32) bool {
    if (lx < 0 or ly < 0 or lx + cc > lat.width or ly >= lat.height) return false;
    var x = lx;
    while (x < lx + cc) : (x += 1) if (lat.atConst(@intCast(x), @intCast(ly)).occupant != .empty) return false;
    return true;
}

fn beside(lat: *lattice.Lattice, hosts: []const Host, run: text.Run, left_of_run: bool, kept: Kept) ?Omission {
    const cc: i32 = @intCast(run.cell_count);
    var why: Omission = .no_room;
    for (hosts) |h| {
        const left: i32 = h.lo.x - 1 - @as(i32, @intCast(run.width));
        const lines: [2]i32 = if (h.horizontal) .{ h.lo.y - 1, h.lo.y + 1 } else if (left_of_run) .{ left, h.lo.x + 2 } else .{ h.lo.x + 2, left };
        for (lines) |line| {
            var it = if (h.horizontal) MiddleOut.init(h.lo.x, h.hi.x) else MiddleOut.init(h.lo.y, h.hi.y);
            while (it.next()) |t| {
                const at = Point.on(h.horizontal, t, line);
                const refused = besideAt(lat, h, at.x, at.y, cc, kept) orelse {
                    text.writeRun(lat, @intCast(at.x), @intCast(at.y), run);
                    return null;
                };
                if (refused == .no_faithful_place) why = refused;
            }
        }
    }
    return why;
}

fn besideAt(lat: *const lattice.Lattice, h: Host, lx: i32, ly: i32, cc: i32, kept: Kept) ?Omission {
    if (!free(lat, lx, ly, cc) or kept.holds(lx, ly, cc)) return .no_room;
    if (!h.horizontal and relationAt(lat, h, if (lx > h.lo.x) h.lo.x + 1 else h.lo.x - 1, ly) != .none) return .no_room;
    for ([_]i32{ lx - 2, lx - 1, lx + cc, lx + cc + 1 }) |sx| {
        if (relationAt(lat, h, sx, ly) == .label) return .no_room;
    }
    return if (reads(kept.ends, lx, ly, cc) or !faithful(lat, h, lx, ly, cc)) .no_faithful_place else null;
}

pub fn faithful(lat: *const lattice.Lattice, h: Host, sx: i32, row: i32, cc: i32) bool {
    const ex = sx + cc - 1;
    var owned = false;
    var x = if (h.horizontal) sx else h.lo.x;
    while (x <= if (h.horizontal) ex else h.lo.x) : (x += 1) {
        const y = if (h.horizontal) h.lo.y else row;
        switch (relationAt(lat, h, x, y)) {
            .joined, .foreign_run, .rail_interior => return false,
            .private => owned = owned or alongAt(lat, x, y, h.horizontal),
            else => {},
        }
    }
    if (!owned) return false;

    x = sx;
    while (x <= ex) : (x += 1) {
        if (touches(lat, h, x, row - 1) or touches(lat, h, x, row + 1)) return false;
    }
    if (touches(lat, h, sx - 1, row) or touches(lat, h, ex + 1, row)) return false;

    var k: i32 = 1;
    while (k <= @as(i32, if (h.horizontal) 1 else 2)) : (k += 1) {
        var ring = @max(pull(lat, h, sx - k, row, false), pull(lat, h, ex + k, row, false));
        x = sx;
        while (x <= ex) : (x += 1) ring = @max(ring, pull(lat, h, x, row - k, true), pull(lat, h, x, row + k, true));
        if (ring != 0) return ring == 1;
    }
    return true;
}

fn pull(lat: *const lattice.Lattice, h: Host, x: i32, y: i32, horizontal: bool) u2 {
    const m = (lat.cell(.{ .x = x, .y = y }) orelse return 0).neighbours;
    return switch (relationAt(lat, h, x, y)) {
        .private => @intFromBool(m.along(horizontal)),
        .foreign_run, .joined => if (m.along(horizontal) or m.toMask() == 0b1111) 2 else 0,
        else => 0,
    };
}

fn touches(lat: *const lattice.Lattice, h: Host, x: i32, y: i32) bool {
    const rel = relationAt(lat, h, x, y);
    return rel == .foreign_box or rel == .rail_interior;
}

fn onRun(lat: *lattice.Lattice, h: Host, run: text.Run, kept: Kept) bool {
    const cc: i32 = @intCast(run.cell_count);
    const lo = if (h.horizontal) h.lo.x + 2 else h.lo.y + 1;
    const hi = if (h.horizontal) h.hi.x - 1 - cc else h.hi.y - 1;
    if (cc == 0 or lo > hi) return false;
    var it = MiddleOut.init(lo, hi);
    while (it.next()) |t| {
        const start = if (h.horizontal) t else h.lo.x - @divTrunc(cc - 1, 2);
        const row = if (h.horizontal) h.lo.y else t;
        if (!onRunAt(lat, h, t, start, cc) or kept.holds(start, row, cc) or reads(kept.ends, start, row, cc) or boxed(lat, h, start, row, cc)) continue;
        text.writeRun(lat, @intCast(start), @intCast(row), run);
        return true;
    }
    return false;
}

fn onRunAt(lat: *const lattice.Lattice, h: Host, t: i32, start: i32, cc: i32) bool {
    if (h.horizontal) {
        const y = h.lo.y;
        if (t < 1 or t + cc >= lat.width) return false;
        var cx = t - 1;
        while (cx <= t + cc) : (cx += 1) if (!privateRun(lat, h, cx, y)) return false;
        return stretchClear(lat, h, .{ .x = t - 1, .y = y }, .west) and stretchClear(lat, h, .{ .x = t + cc, .y = y }, .east);
    }
    const x = h.lo.x;
    if (!privateRun(lat, h, x, t) or !privateRun(lat, h, x, t - 1) or !privateRun(lat, h, x, t + 1)) return false;
    if (start < 0 or start + cc > lat.width) return false;
    var cx = start;
    while (cx < start + cc) : (cx += 1) {
        if (cx != x and lat.atConst(@intCast(cx), @intCast(t)).occupant != .empty) return false;
    }
    return stretchClear(lat, h, .{ .x = x, .y = t - 1 }, .north) and stretchClear(lat, h, .{ .x = x, .y = t + 1 }, .south);
}

fn boxed(lat: *const lattice.Lattice, h: Host, start: i32, row: i32, cc: i32) bool {
    var cx = start;
    while (cx < start + cc) : (cx += 1) {
        if (touchesBox(lat, h, cx, row - 1) or touchesBox(lat, h, cx, row + 1)) return true;
    }
    for ([_]i32{ start - 3, start - 2, start - 1, start + cc, start + cc + 1, start + cc + 2 }, 0..) |lx, i| {
        if (touchesBox(lat, h, lx, row)) return true;
        if (i != 0 and i != 5 and relationAt(lat, h, lx, row) == .label) return true;
    }
    return false;
}

fn privateRun(lat: *const lattice.Lattice, h: Host, x: i32, y: i32) bool {
    return relationAt(lat, h, x, y) == .private and alongAt(lat, x, y, h.horizontal);
}

fn touchesBox(lat: *const lattice.Lattice, h: Host, x: i32, y: i32) bool {
    const rel = relationAt(lat, h, x, y);
    return rel == .foreign_box or rel == .frame;
}

fn stretchClear(lat: *const lattice.Lattice, h: Host, from: Point, d: sketch.Dir4) bool {
    var p = from;
    while (lat.cell(p)) |cell| : (p = p.step(d)) {
        if (cell.occupant != .edge_segment) return true;
        const rel = relationAt(lat, h, p.x, p.y);
        if (rel == .piercing) continue;
        if (rel == .rail_interior) return true;
        if (@popCount(cell.neighbours.toMask()) >= 3 or !cell.neighbours.along(h.horizontal)) return true;
        if (rel != .private) return false;
    }
    return true;
}

pub const Reading = struct {
    port: Point,
    step: Point,
    first_host: i32,
    last_host: i32,
};

pub fn readings(a: std.mem.Allocator, s: sketch.Sketch) error{OutOfMemory}![]const Reading {
    var out: std.ArrayListUnmanaged(Reading) = .empty;
    for (s.edges) |ep| {
        const origin = ep.declaredId();
        if (!sided(s, origin) or ep.polyline.len < 2) continue;
        const total = sketch.inkLength(s, origin);
        const n = ep.polyline.len;
        try add(a, &out, s, ep.from, ep.polyline[0], runEnd(ep.polyline, false), ep.arrow_from != .none, total);
        try add(a, &out, s, ep.to, ep.polyline[n - 1], runEnd(ep.polyline, true), ep.arrow_to != .none, total);
    }
    for (s.rails) |rail| for (rail.taps) |tap| {
        const origin = tap.declaredId();
        if (!sided(s, origin) or rail.stem.len < 2) continue;
        const total = sketch.inkLength(s, origin);
        try add(a, &out, s, rail.pivot, rail.stem[0], runEnd(rail.stem, false), rail.pivot_arrow != .none, total);
        if (!tap.continues) try add(a, &out, s, tap.node, tap.landing, tap.at, tap.arrow != .none, total);
    };
    return out.items;
}

fn sided(s: sketch.Sketch, origin: sketch.EdgeId) bool {
    return origin < s.end_side.len and s.end_side[origin];
}

fn runEnd(points: []const Point, reverse: bool) Point {
    const n = points.len;
    const at = if (reverse) points[n - 1] else points[0];
    var far = if (reverse) points[n - 2] else points[1];
    var k: usize = 2;
    while (k < n) : (k += 1) {
        const next = if (reverse) points[n - 1 - k] else points[k];
        if (!((at.x == far.x and far.x == next.x) or (at.y == far.y and far.y == next.y))) break;
        far = next;
    }
    return far;
}

fn add(a: std.mem.Allocator, out: *std.ArrayListUnmanaged(Reading), s: sketch.Sketch, node: sketch.NodeId, at: Point, toward: Point, decorated: bool, total: i32) error{OutOfMemory}!void {
    const np = sketch.placementById(s.nodes, node) orelse return;
    if ((at.x == toward.x) == (at.y == toward.y)) return;
    const step = at.unit(toward);
    const port: Point = if (np.rect.contains(at)) at else at.moved(-step.x, -step.y);
    if (!np.rect.contains(port)) return;
    try out.append(a, .{ .port = port, .step = step, .first_host = 1 + @as(i32, @intFromBool(decorated)), .last_host = @min(toward.dist(port), @divTrunc(total - 1, 2)) });
}

pub fn reads(all: []const Reading, lx: i32, row: i32, cc: i32) bool {
    for (all) |e| {
        if (e.step.x == 0) {
            const d = (row - e.port.y) * e.step.y;
            if (lx == e.port.x + 1 and d >= e.first_host and d <= e.last_host) return true;
            continue;
        }
        if (row != e.port.y + 1) continue;
        const near = e.port.x + e.step.x * e.first_host;
        const far = e.port.x + e.step.x * e.last_host;
        if (e.first_host <= e.last_host and lx <= @max(near, far) and lx + cc - 1 >= @min(near, far)) return true;
        const tip = e.port.x + e.step.x;
        if (if (e.step.x < 0) lx == tip else lx + cc - 1 == tip) return true;
    }
    return false;
}

pub const Defect = enum { off_run, far_half, crowded, own_ink, taken, beside_label, clipped, unfaithful, off_box, unlawful };

pub const EndPlacement = struct {
    origin: sketch.EdgeId,
    end: u1,
    omitted: ?Omission = null,
    defect: ?Defect = null,
    clipped: bool = false,
};

const Placements = std.ArrayList(EndPlacement);

fn writeSlots(a: std.mem.Allocator, lat: *lattice.Lattice, s: sketch.Sketch, glyphs: *text.GlyphTable, out: *Placements) error{OutOfMemory}!void {
    for (s.slots) |slot| {
        if (slot.edge >= s.end_labels.len or s.end_labels[slot.edge][slot.end] == null) continue;
        const run = try glyphs.run(slot.text);
        const checked = takenCells(lat, slot, run) orelse switch (slot.place) {
            .ordinary => checkOrdinary(lat, s, slot, run),
            .border => checkBorder(lat, s, slot, run),
        };
        const defect = checked orelse if (slot.lawful) null else Defect.unlawful;
        const clipped = writeAnyway(lat, slot.first, slot.row, run);
        try out.append(a, .{ .origin = slot.edge, .end = slot.end, .defect = defect orelse if (clipped) Defect.clipped else null, .clipped = clipped });
    }
}

fn placeEnds(a: std.mem.Allocator, lat: *lattice.Lattice, s: sketch.Sketch, glyphs: *text.GlyphTable, out: *Placements) error{OutOfMemory}!void {
    for (s.end_labels, 0..) |pair, origin| for (pair, 0..) |maybe, k| {
        const el = maybe orelse continue;
        for (s.slots) |slot| {
            if (slot.edge == origin and slot.end == k) break;
        } else try out.append(a, .{ .origin = @intCast(origin), .end = @intCast(k), .omitted = placeOne(lat, s, @intCast(origin), el.node, try glyphs.run(el.text)) });
    };
}

const Halo = struct {
    lx: i32,
    ly: i32,
    cc: i32,
    i: i32 = 0,

    fn next(h: *Halo) ?Point {
        if (h.i >= 3 * (h.cc + 2)) return null;
        defer h.i += 1;
        return .{ .x = h.lx - 1 + @mod(h.i, h.cc + 2), .y = h.ly - 1 + @divTrunc(h.i, h.cc + 2) };
    }
};

fn takenCells(lat: *const lattice.Lattice, slot: sketch.Slot, run: text.Run) ?Defect {
    const tip_x = if (slot.place == .border) slot.tip().x else null;
    var x = slot.first;
    while (x < slot.first + @as(i32, @intCast(run.cell_count))) : (x += 1) {
        const cell = lat.cell(.{ .x = x, .y = slot.row }) orelse continue;
        if (cell.occupant == .empty) continue;
        if (tip_x) |t| if (x != t and plainBox(cell.*, slot.node)) continue;
        return if (tip_x != null and x != tip_x.?) .off_box else .taken;
    }
    return null;
}

fn checkOrdinary(lat: *const lattice.Lattice, s: sketch.Sketch, slot: sketch.Slot, run: text.Run) ?Defect {
    const path = slotPath(s, slot) orelse return .off_run;
    const cc: i32 = @intCast(run.cell_count);
    if (labelNear(lat, s, slot.first, slot.row, cc)) return .beside_label;
    if (2 * @as(i32, @intCast(slot.last_host)) >= sketch.inkLength(s, slot.edge)) return .far_half;
    if (foreignNear(lat, s, slot.edge, slot.first, slot.row, cc)) return .crowded;
    if (ownPastStretch(lat, s, slot)) return .own_ink;
    const host = Host.of(path.id, .{ path.from, path.to }, slot.port, slot.along(slot.last_host + 1));
    return if (verdict(lat, host, run, slot.first, slot.row) == .no_faithful_place) .unfaithful else null;
}

fn checkBorder(lat: *const lattice.Lattice, s: sketch.Sketch, slot: sketch.Slot, run: text.Run) ?Defect {
    const tip = slot.tip();
    if (!ownInk(lat, s, slot.edge, tip)) return .off_run;
    const cc: i32 = @intCast(run.cell_count);
    var x = slot.first;
    while (x < slot.first + cc) : (x += 1) {
        const cell = lat.cell(.{ .x = x, .y = slot.row }) orelse return .taken;
        if (x != tip.x and !plainBox(cell.*, slot.node)) return .off_box;
        if (x == tip.x and cell.occupant != .empty) return .taken;
    }
    if (labelNear(lat, s, slot.first, slot.row, cc)) return .beside_label;
    if (foreignNear(lat, s, slot.edge, slot.first, slot.row, cc)) return .crowded;
    if (ownPastStretch(lat, s, slot)) return .own_ink;
    return null;
}

fn ownPastStretch(lat: *const lattice.Lattice, s: sketch.Sketch, slot: sketch.Slot) bool {
    var it: Halo = .{ .lx = slot.first, .ly = slot.row, .cc = slot.last - slot.first + 1 };
    while (it.next()) |p| if (!slot.onStretch(p) and ownInk(lat, s, slot.edge, p)) return true;
    return false;
}

fn plainBox(cell: lattice.Cell, node: sketch.NodeId) bool {
    return switch (cell.occupant) {
        .node_interior => |n| n == node,
        .node_border => |b| b.node == node and switch (b.role) {
            .rule => false,
            .edge_n, .edge_s => !cell.neighbours.n and !cell.neighbours.s,
            .edge_e, .edge_w => !cell.neighbours.e and !cell.neighbours.w,
            else => true,
        },
        else => false,
    };
}

fn writeAnyway(lat: *lattice.Lattice, lx: i32, ly: i32, run: text.Run) bool {
    const row_in = ly >= 0 and ly < lat.height;
    var clipped = false;
    var x = lx;
    for (run.cells) |cell| {
        if (x < 0 or !row_in or x + cell.span > lat.width) clipped = true else text.writeSpan(lat, @intCast(x), @intCast(ly), cell.value, cell.span);
        x += cell.span;
    }
    if (x > lat.width and row_in and lat.width > 0 and lx < lat.width) text.writeGlyph(lat, lat.width - 1, @intCast(ly), lattice.OVERFLOW_MARKER);
    return clipped;
}

fn slotPath(s: sketch.Sketch, slot: sketch.Slot) ?sketch.EdgePath {
    for (s.edges) |ep| {
        if (ep.declaredId() != slot.edge) continue;
        if (slot.holds(slot.reach(ep.polyline) orelse continue)) return ep;
    }
    return null;
}

fn rectGap(r: sketch.Rect, p: Point) i32 {
    return @max(r.x - p.x, p.x - (r.right() - 1), r.y - p.y, p.y - (r.bottom() - 1), 0);
}

fn placeOne(lat: *lattice.Lattice, s: sketch.Sketch, origin: sketch.EdgeId, node: sketch.NodeId, run: text.Run) ?Omission {
    const np = sketch.placementById(s.nodes, node) orelse return .no_faithful_place;
    const path = for (s.edges) |ep| {
        if (ep.declaredId() == origin and ep.polyline.len >= 2 and ep.from != ep.to and (ep.from == node or ep.to == node)) break ep;
    } else return .no_faithful_place;
    const pts = path.polyline;
    const n = pts.len;
    const first = rectGap(np.rect, pts[0]) <= rectGap(np.rect, pts[n - 1]);
    const at = if (first) pts[0] else pts[n - 1];
    const toward = if (first) pts[1] else pts[n - 2];
    const vertical = at.x == toward.x;
    if (!vertical and at.y != toward.y) return .no_faithful_place;
    const step = at.unit(toward);
    const len = toward.dist(at);
    const total = sketch.inkLength(s, origin);
    const cc: i32 = @intCast(run.cell_count);
    const host = Host.of(path.id, .{ path.from, path.to }, at, toward);

    var d: i32 = 0;
    while (d <= len and ownBox(lat, node, at.moved(step.x * d, step.y * d))) d += 1;
    if (d <= len) if (lat.cell(at.moved(step.x * d, step.y * d))) |cell| {
        d += @intFromBool(cell.occupant == .arrowhead);
    };
    const last = if (n > 2) len - 1 else len;
    const span = if (vertical) 1 else cc;
    var why: Omission = .no_room;
    while (d + span - 1 <= last and 2 * (d + span - 1) < total) : (d += 1) {
        const near = at.moved(step.x * d, step.y * d);
        if (isLabel(lat, near) or isLabel(lat, if (vertical) near.moved(1, 0) else near.moved(0, 1))) break;
        const lx = if (vertical) near.x + 1 else if (step.x < 0) near.x - (cc - 1) else near.x;
        const ly = if (vertical) near.y else near.y + 1;
        if (foreignNear(lat, s, origin, lx, ly, cc)) {
            why = .no_faithful_place;
            continue;
        }
        const refused = verdict(lat, host, run, lx, ly) orelse {
            text.writeRun(lat, @intCast(lx), @intCast(ly), run);
            return null;
        };
        if (refused == .no_faithful_place) why = refused;
    }
    return why;
}

fn isLabel(lat: *const lattice.Lattice, p: Point) bool {
    const cell = lat.cell(p) orelse return false;
    return cell.occupant == .label_char or cell.occupant == .label_cont;
}

fn labelNear(lat: *const lattice.Lattice, s: sketch.Sketch, lx: i32, ly: i32, cc: i32) bool {
    var it: Halo = .{ .lx = lx, .ly = ly, .cc = cc };
    while (it.next()) |p| {
        if (p.y == ly and p.x >= lx and p.x < lx + cc) continue;
        if (!isLabel(lat, p)) continue;
        for (s.nodes) |np| {
            if (np.rect.contains(p)) break;
        } else return true;
    }
    return false;
}

fn ownPath(s: sketch.Sketch, origin: sketch.EdgeId, id: sketch.EdgeId) bool {
    for (s.edges) |ep| if (ep.id == id) return ep.declaredId() == origin;
    return false;
}

fn ownInk(lat: *const lattice.Lattice, s: sketch.Sketch, origin: sketch.EdgeId, p: Point) bool {
    const cell = lat.cell(p) orelse return false;
    return switch (cell.occupant) {
        .edge_segment => |seg| ownPath(s, origin, seg.edge),
        .arrowhead => |a| ownPath(s, origin, a.edge),
        else => false,
    };
}

fn foreignNear(lat: *const lattice.Lattice, s: sketch.Sketch, origin: sketch.EdgeId, lx: i32, ly: i32, cc: i32) bool {
    var it: Halo = .{ .lx = lx, .ly = ly, .cc = cc };
    while (it.next()) |p| {
        const cell = lat.cell(p) orelse continue;
        const foreign = switch (cell.occupant) {
            .edge_segment => |seg| seg.cohabit != .alone or seg.role == .fan_out_rail or seg.role == .fan_in_rail or !ownPath(s, origin, seg.edge),
            .arrowhead => |a| !ownPath(s, origin, a.edge),
            else => false,
        };
        if (foreign) return true;
    }
    return false;
}

fn ownBox(lat: *const lattice.Lattice, node: sketch.NodeId, p: Point) bool {
    const cell = lat.cell(p) orelse return false;
    return switch (cell.occupant) {
        .node_border => |b| b.node == node,
        .node_interior => |n| n == node,
        else => false,
    };
}

fn verdict(lat: *const lattice.Lattice, h: Host, run: text.Run, lx: i32, ly: i32) ?Omission {
    const cc: i32 = @intCast(run.cell_count);
    if (!free(lat, lx, ly, cc)) return .no_room;
    var it: Halo = .{ .lx = lx, .ly = ly, .cc = cc };
    while (it.next()) |p| switch (relationAt(lat, h, p.x, p.y)) {
        .label => return .no_room,
        .frame, .foreign_box => return .no_faithful_place,
        else => {},
    };
    return if (faithful(lat, h, lx, ly, cc)) null else .no_faithful_place;
}

test {
    _ = @import("labels_test.zig");
    _ = @import("end_reading_test.zig");
}
