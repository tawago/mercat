const std = @import("std");
const sketch = @import("../sketch.zig");
const lattice = @import("../lattice.zig");
const lw = @import("labels_write.zig");
const ink = @import("labels_ink.zig");
const labels_edge = @import("labels_edge.zig");
const geo = @import("geometry.zig");

pub const Omission = labels_edge.Omission;

pub const EndPlacement = struct {
    origin: sketch.EdgeId,
    /// Which of the edge's end labels, as `EndLabels` indexes them.
    end: u1,
    omitted: ?Omission,
};

/// Each end label sits beside its own end run, past the port and any decoration with its base,
/// right of a vertical run and below a horizontal one, strictly within the half of the edge's
/// ink nearer that end; when no such place is faithful it is omitted.
pub fn place(
    allocator: std.mem.Allocator,
    lat: *lattice.Lattice,
    s: sketch.Sketch,
    glyphs: *lw.GlyphTable,
    out: *std.ArrayList(EndPlacement),
) error{OutOfMemory}!void {
    const first = out.items.len;
    for (s.end_labels, 0..) |pair, origin| for (pair, 0..) |maybe, k| {
        const el = maybe orelse continue;
        const slot = slotOf(s.slots, @intCast(origin), @intCast(k)) orelse {
            try out.append(allocator, .{ .origin = @intCast(origin), .end = @intCast(k), .omitted = .no_room });
            continue;
        };
        const run = try lw.prepare(allocator, glyphs, el.text);
        try out.append(allocator, .{ .origin = @intCast(origin), .end = @intCast(k), .omitted = writeSlot(lat, s, slot, run) });
    };
    for (out.items[first..]) |*p| {
        if (p.omitted == null) continue;
        const el = s.end_labels[p.origin][p.end] orelse unreachable;
        const run = try lw.prepare(allocator, glyphs, el.text);
        p.omitted = placeOne(lat, s, p.origin, el.node, run);
    }
}

fn slotOf(slots: []const sketch.Slot, origin: sketch.EdgeId, end: u1) ?sketch.Slot {
    for (slots) |slot| if (slot.edge == origin and slot.end == end) return slot;
    return null;
}

/// The label goes into the cells its slot claims, touching its end run, once the drawn run is
/// checked to begin with the slot's stretch.
fn writeSlot(lat: *lattice.Lattice, s: sketch.Sketch, slot: sketch.Slot, run: lw.Run) ?Omission {
    const path = slotPath(s, slot) orelse return .no_room;
    if (2 * @as(i32, @intCast(slot.last_host)) >= inkLength(s, slot.edge)) return .no_room;
    const vertical = slot.vertical();
    const far = slot.along(slot.last_host + 1);
    const host: ink.Host = .{
        .edge = path.id,
        .ends = .{ path.from, path.to },
        .axis = if (vertical) .vertical else .horizontal,
        .lo = .{ .x = @min(slot.port.x, far.x), .y = @min(slot.port.y, far.y) },
        .hi = .{ .x = @max(slot.port.x, far.x), .y = @max(slot.port.y, far.y) },
    };
    const cc: i32 = @intCast(run.cell_count);
    if (foreignNear(lat, s, slot.edge, slot.first, slot.row, cc)) return .no_faithful_place;
    return switch (tryWrite(lat, host, run, slot.first, slot.row)) {
        .placed => null,
        .no_room => .no_room,
        .no_faithful_place => .no_faithful_place,
    };
}

fn slotPath(s: sketch.Sketch, slot: sketch.Slot) ?sketch.EdgePath {
    for (s.edges) |ep| {
        if (declared(ep) != slot.edge) continue;
        if (slot.holds(slot.reach(ep.polyline) orelse continue)) return ep;
    }
    return null;
}

fn declared(ep: sketch.EdgePath) sketch.EdgeId {
    return if (ep.origin == std.math.maxInt(sketch.EdgeId)) ep.id else ep.origin;
}

fn inkLength(s: sketch.Sketch, origin: sketch.EdgeId) i32 {
    var total: i32 = 0;
    for (s.edges) |ep| {
        if (declared(ep) != origin or ep.polyline.len < 2) continue;
        for (ep.polyline[0 .. ep.polyline.len - 1], ep.polyline[1..]) |p, q| total += @intCast(@abs(p.x - q.x) + @abs(p.y - q.y));
    }
    return total;
}

fn rectGap(r: sketch.Rect, p: sketch.Point) i32 {
    const dx = @max(r.x - p.x, p.x - (r.right() - 1), 0);
    const dy = @max(r.y - p.y, p.y - (r.bottom() - 1), 0);
    return @max(dx, dy);
}

const EndRun = struct { path: sketch.EdgePath, at: sketch.Point, toward: sketch.Point, bends: bool };

fn endRun(s: sketch.Sketch, origin: sketch.EdgeId, node: sketch.NodeId) ?EndRun {
    const np = sketch.placementById(s.nodes, node) orelse return null;
    for (s.edges) |ep| {
        if (declared(ep) != origin or ep.polyline.len < 2) continue;
        if (ep.from == ep.to or (ep.from != node and ep.to != node)) continue;
        const pts = ep.polyline;
        const first = rectGap(np.rect, pts[0]) <= rectGap(np.rect, pts[pts.len - 1]);
        if (first) return .{ .path = ep, .at = pts[0], .toward = pts[1], .bends = pts.len > 2 };
        return .{ .path = ep, .at = pts[pts.len - 1], .toward = pts[pts.len - 2], .bends = pts.len > 2 };
    }
    return null;
}

fn placeOne(lat: *lattice.Lattice, s: sketch.Sketch, origin: sketch.EdgeId, node: sketch.NodeId, run: lw.Run) ?Omission {
    const er = endRun(s, origin, node) orelse return .no_faithful_place;
    const vertical = er.at.x == er.toward.x;
    if (!vertical and er.at.y != er.toward.y) return .no_faithful_place;
    const step: sketch.Point = .{ .x = std.math.sign(er.toward.x - er.at.x), .y = std.math.sign(er.toward.y - er.at.y) };
    const len: i32 = @intCast(@abs(er.toward.x - er.at.x) + @abs(er.toward.y - er.at.y));
    const total = inkLength(s, origin);
    const cc: i32 = @intCast(run.cell_count);
    const host: ink.Host = .{
        .edge = er.path.id,
        .ends = .{ er.path.from, er.path.to },
        .axis = if (vertical) .vertical else .horizontal,
        .lo = .{ .x = @min(er.at.x, er.toward.x), .y = @min(er.at.y, er.toward.y) },
        .hi = .{ .x = @max(er.at.x, er.toward.x), .y = @max(er.at.y, er.toward.y) },
    };

    var d: i32 = 0;
    while (d <= len and ownBox(lat, node, er.at, step, d)) d += 1;
    if (d <= len and isHead(lat, er.at, step, d)) d += 2;
    const last = if (er.bends) len - 1 else len;
    const span = if (vertical) 1 else cc;
    var verdict: Omission = .no_room;
    while (d + span - 1 <= last and 2 * (d + span - 1) < total) : (d += 1) {
        const near: sketch.Point = .{ .x = er.at.x + step.x * d, .y = er.at.y + step.y * d };
        if (labelBeside(lat, near, vertical)) break;
        const lx = if (vertical) near.x + 1 else if (step.x < 0) near.x - (cc - 1) else near.x;
        const ly = if (vertical) near.y else near.y + 1;
        if (foreignNear(lat, s, origin, lx, ly, cc)) {
            verdict = .no_faithful_place;
            continue;
        }
        switch (tryWrite(lat, host, run, lx, ly)) {
            .placed => return null,
            .no_faithful_place => verdict = .no_faithful_place,
            .no_room => {},
        }
    }
    return verdict;
}

fn isLabel(lat: *const lattice.Lattice, x: i32, y: i32) bool {
    const cell = geo.cellAt(lat, x, y) orelse return false;
    return cell.occupant == .label_char or cell.occupant == .label_cont;
}

fn labelBeside(lat: *const lattice.Lattice, p: sketch.Point, vertical: bool) bool {
    if (isLabel(lat, p.x, p.y)) return true;
    return if (vertical) isLabel(lat, p.x + 1, p.y) else isLabel(lat, p.x, p.y + 1);
}

fn ownPath(s: sketch.Sketch, origin: sketch.EdgeId, id: sketch.EdgeId) bool {
    for (s.edges) |ep| if (ep.id == id) return declared(ep) == origin;
    return false;
}

fn foreignInk(lat: *const lattice.Lattice, s: sketch.Sketch, origin: sketch.EdgeId, x: i32, y: i32) bool {
    const cell = geo.cellAt(lat, x, y) orelse return false;
    return switch (cell.occupant) {
        .edge_segment => |seg| seg.cohabit != .alone or seg.role == .fan_out_rail or seg.role == .fan_in_rail or
            !ownPath(s, origin, seg.edge),
        .arrowhead => |a| !ownPath(s, origin, a.edge),
        else => false,
    };
}

/// Foreign ink in any cell touching the label, so no other line is as near as its own.
fn foreignNear(lat: *const lattice.Lattice, s: sketch.Sketch, origin: sketch.EdgeId, lx: i32, ly: i32, cc: i32) bool {
    var y = ly - 1;
    while (y <= ly + 1) : (y += 1) {
        var x = lx - 1;
        while (x <= lx + cc) : (x += 1) if (foreignInk(lat, s, origin, x, y)) return true;
    }
    return false;
}

fn cellOn(lat: *const lattice.Lattice, at: sketch.Point, step: sketch.Point, d: i32) ?*const lattice.Cell {
    return geo.cellAt(lat, at.x + step.x * d, at.y + step.y * d);
}

fn ownBox(lat: *const lattice.Lattice, node: sketch.NodeId, at: sketch.Point, step: sketch.Point, d: i32) bool {
    const cell = cellOn(lat, at, step, d) orelse return false;
    return switch (cell.occupant) {
        .node_border => |b| b.node == node,
        .node_interior => |n| n == node,
        else => false,
    };
}

fn isHead(lat: *const lattice.Lattice, at: sketch.Point, step: sketch.Point, d: i32) bool {
    const cell = cellOn(lat, at, step, d) orelse return false;
    return cell.occupant == .arrowhead;
}

fn tryWrite(lat: *lattice.Lattice, h: ink.Host, run: lw.Run, lx: i32, ly: i32) labels_edge.Verdict {
    const cc: i32 = @intCast(run.cell_count);
    if (lx < 0 or ly < 0 or @as(i64, lx) + cc > lat.width or @as(i64, ly) >= lat.height) return .no_room;
    var x = lx;
    while (x < lx + cc) : (x += 1) {
        if (lat.atConst(@intCast(x), @intCast(ly)).occupant != .empty) return .no_room;
    }
    var y = ly - 1;
    while (y <= ly + 1) : (y += 1) {
        x = lx - 1;
        while (x <= lx + cc) : (x += 1) switch (ink.relationAt(lat, h, x, y)) {
            .label => return .no_room,
            .frame, .foreign_box => return .no_faithful_place,
            else => {},
        };
    }
    if (!labels_edge.faithful(lat, h, lx, ly, cc)) return .no_faithful_place;
    lw.writeRun(lat, @intCast(lx), @intCast(ly), run);
    return .placed;
}
