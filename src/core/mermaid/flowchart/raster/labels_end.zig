const std = @import("std");
const sketch = @import("../sketch.zig");
const lattice = @import("../lattice.zig");
const lw = @import("labels_write.zig");
const ink = @import("labels_ink.zig");
const labels_edge = @import("labels_edge.zig");
const geo = @import("geometry.zig");

pub const Omission = labels_edge.Omission;

/// Why a claimed slot fails its check on the Grid: a defect of the layout stage or of routing.
pub const Defect = enum {
    /// Its edge's drawn run does not begin with the slot's stretch, or no tip of its own is drawn.
    off_run,
    /// Its host cells pass the half of the edge's ink nearer its end.
    far_half,
    /// Another edge's ink touches it.
    crowded,
    /// Its own edge's ink past the stretch touches it.
    own_ink,
    /// A cell it takes holds ink or text already.
    taken,
    /// Another label touches it, so the two may read as one text.
    beside_label,
    /// It runs past the Grid and is cut there.
    clipped,
    /// A box, a cluster boundary or another text stands in its clearing, or its text reads at
    /// another end too.
    unfaithful,
    /// Under a tip, it covers more than its own box's plain outline and padding.
    off_box,
    /// Layout found no lawful place for it and claimed the blank place closest to its tip.
    unlawful,
};

pub const EndPlacement = struct {
    origin: sketch.EdgeId,
    /// Which of the edge's end labels, as `EndLabels` indexes them.
    end: u1,
    /// Only an end label with no slot is ever omitted.
    omitted: ?Omission = null,
    defect: ?Defect = null,
    /// It runs past the Grid and is cut there, whatever its defect.
    clipped: bool = false,
};

/// Each claimed slot's label written into the slot's cells, once, and checked. A failed check is
/// a defect; the label is written all the same.
pub fn writeSlots(
    allocator: std.mem.Allocator,
    lat: *lattice.Lattice,
    s: sketch.Sketch,
    glyphs: *lw.GlyphTable,
    out: *std.ArrayList(EndPlacement),
) error{OutOfMemory}!void {
    for (s.slots) |slot| {
        if (slot.edge >= s.end_labels.len or s.end_labels[slot.edge][slot.end] == null) continue;
        const run = try lw.prepare(allocator, glyphs, slot.text);
        const checked = takenCells(lat, slot, run) orelse switch (slot.place) {
            .ordinary => checkOrdinary(lat, s, slot, run),
            .border => checkBorder(lat, s, slot, run),
        };
        const defect = checked orelse if (slot.lawful) null else Defect.unlawful;
        const clipped = writeAnyway(lat, slot.first, slot.row, run);
        try out.append(allocator, .{ .origin = slot.edge, .end = slot.end, .defect = defect orelse if (clipped) Defect.clipped else null, .clipped = clipped });
    }
}

/// Each end label with no slot, beside its own end run, past the port and any decoration, from
/// its base on, right of a vertical run and below a horizontal one, strictly within the half of the
/// edge's ink nearer that end; when no such place is faithful it is omitted.
pub fn place(
    allocator: std.mem.Allocator,
    lat: *lattice.Lattice,
    s: sketch.Sketch,
    glyphs: *lw.GlyphTable,
    out: *std.ArrayList(EndPlacement),
) error{OutOfMemory}!void {
    for (s.end_labels, 0..) |pair, origin| for (pair, 0..) |maybe, k| {
        const el = maybe orelse continue;
        if (slotOf(s.slots, @intCast(origin), @intCast(k)) != null) continue;
        const run = try lw.prepare(allocator, glyphs, el.text);
        try out.append(allocator, .{ .origin = @intCast(origin), .end = @intCast(k), .omitted = placeOne(lat, s, @intCast(origin), el.node, run) });
    };
}

fn slotOf(slots: []const sketch.Slot, origin: sketch.EdgeId, end: u1) ?sketch.Slot {
    for (slots) |slot| if (slot.edge == origin and slot.end == end) return slot;
    return null;
}

/// The cells first: each holds nothing yet, but under a tip, where all but the tip's own cell may
/// be the box's plain outline or padding.
fn takenCells(lat: *const lattice.Lattice, slot: sketch.Slot, run: lw.Run) ?Defect {
    const tip_x = if (slot.place == .border) slot.tip().x else null;
    const cc: i32 = @intCast(run.cell_count);
    var x = slot.first;
    while (x < slot.first + cc) : (x += 1) {
        const cell = geo.cellAt(lat, x, slot.row) orelse continue;
        if (cell.occupant == .empty) continue;
        if (tip_x) |t| if (x != t and plainBox(cell.*, slot.node)) continue;
        return if (tip_x != null and x != tip_x.?) .off_box else .taken;
    }
    return null;
}

fn checkOrdinary(lat: *const lattice.Lattice, s: sketch.Sketch, slot: sketch.Slot, run: lw.Run) ?Defect {
    const path = slotPath(s, slot) orelse return .off_run;
    const cc: i32 = @intCast(run.cell_count);
    if (labelNear(lat, s, slot.first, slot.row, cc)) return .beside_label;
    if (2 * @as(i32, @intCast(slot.last_host)) >= inkLength(s, slot.edge)) return .far_half;
    const vertical = slot.vertical();
    const far = slot.along(slot.last_host + 1);
    const host: ink.Host = .{
        .edge = path.id,
        .ends = .{ path.from, path.to },
        .axis = if (vertical) .vertical else .horizontal,
        .lo = .{ .x = @min(slot.port.x, far.x), .y = @min(slot.port.y, far.y) },
        .hi = .{ .x = @max(slot.port.x, far.x), .y = @max(slot.port.y, far.y) },
    };
    if (foreignNear(lat, s, slot.edge, slot.first, slot.row, cc)) return .crowded;
    if (ownPastStretch(lat, s, slot)) return .own_ink;
    return switch (verdict(lat, host, run, slot.first, slot.row)) {
        .placed, .no_room => null,
        .no_faithful_place => .unfaithful,
    };
}

/// Under a tip: the tip is its own edge's, the cell under it is blank, every other cell is its
/// own box's plain outline or padding, and no other edge's ink touches the text.
fn checkBorder(lat: *const lattice.Lattice, s: sketch.Sketch, slot: sketch.Slot, run: lw.Run) ?Defect {
    const tip = slot.tip();
    const own_tip = if (geo.cellAt(lat, tip.x, tip.y)) |cell| switch (cell.occupant) {
        .edge_segment => |seg| ownPath(s, slot.edge, seg.edge),
        .arrowhead => |a| ownPath(s, slot.edge, a.edge),
        else => false,
    } else false;
    if (!own_tip) return .off_run;
    const cc: i32 = @intCast(run.cell_count);
    var x = slot.first;
    while (x < slot.first + cc) : (x += 1) {
        const cell = geo.cellAt(lat, x, slot.row) orelse return .taken;
        if (x == tip.x) {
            if (cell.occupant != .empty) return .taken;
            continue;
        }
        if (!plainBox(cell.*, slot.node)) return .off_box;
    }
    if (labelNear(lat, s, slot.first, slot.row, cc)) return .beside_label;
    if (foreignNear(lat, s, slot.edge, slot.first, slot.row, cc)) return .crowded;
    if (ownPastStretch(lat, s, slot)) return .own_ink;
    return null;
}

/// Whether the slot's own edge draws ink in its clearing beyond the stretch.
fn ownPastStretch(lat: *const lattice.Lattice, s: sketch.Sketch, slot: sketch.Slot) bool {
    var y = slot.row - 1;
    while (y <= slot.row + 1) : (y += 1) {
        var x = slot.first - 1;
        while (x <= slot.last + 1) : (x += 1) {
            if (slot.onStretch(.{ .x = x, .y = y })) continue;
            const cell = geo.cellAt(lat, x, y) orelse continue;
            const own = switch (cell.occupant) {
                .edge_segment => |seg| ownPath(s, slot.edge, seg.edge),
                .arrowhead => |a| ownPath(s, slot.edge, a.edge),
                else => false,
            };
            if (own) return true;
        }
    }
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

/// Writes the text whatever stands there; true when a cell lies off the Grid. Text cut at the
/// Grid's right edge ends in the clip marker.
fn writeAnyway(lat: *lattice.Lattice, lx: i32, ly: i32, run: lw.Run) bool {
    var clipped = false;
    var x = lx;
    for (run.cells) |cell| {
        const span: i32 = cell.span;
        if (x < 0 or ly < 0 or @as(i64, x) + span > lat.width or @as(i64, ly) >= lat.height) {
            clipped = true;
        } else lw.writeSpan(lat, @intCast(x), @intCast(ly), cell.value, cell.span);
        x += span;
    }
    if (x > lat.width and ly >= 0 and @as(i64, ly) < lat.height and lat.width > 0 and lx < lat.width) lw.writeGlyph(lat, lat.width - 1, @intCast(ly), lattice.OVERFLOW_MARKER);
    return clipped;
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
    if (d <= len and isHead(lat, er.at, step, d)) d += 1;
    const last = if (er.bends) len - 1 else len;
    const span = if (vertical) 1 else cc;
    var why: Omission = .no_room;
    while (d + span - 1 <= last and 2 * (d + span - 1) < total) : (d += 1) {
        const near: sketch.Point = .{ .x = er.at.x + step.x * d, .y = er.at.y + step.y * d };
        if (labelBeside(lat, near, vertical)) break;
        const lx = if (vertical) near.x + 1 else if (step.x < 0) near.x - (cc - 1) else near.x;
        const ly = if (vertical) near.y else near.y + 1;
        if (foreignNear(lat, s, origin, lx, ly, cc)) {
            why = .no_faithful_place;
            continue;
        }
        switch (tryWrite(lat, host, run, lx, ly)) {
            .placed => return null,
            .no_faithful_place => why = .no_faithful_place,
            .no_room => {},
        }
    }
    return why;
}

fn isLabel(lat: *const lattice.Lattice, x: i32, y: i32) bool {
    const cell = geo.cellAt(lat, x, y) orelse return false;
    return cell.occupant == .label_char or cell.occupant == .label_cont;
}

/// Another label, outside every box, in any cell touching the text's cells.
fn labelNear(lat: *const lattice.Lattice, s: sketch.Sketch, lx: i32, ly: i32, cc: i32) bool {
    var y = ly - 1;
    while (y <= ly + 1) : (y += 1) {
        var x = lx - 1;
        while (x <= lx + cc) : (x += 1) {
            if (y == ly and x >= lx and x < lx + cc) continue;
            if (isLabel(lat, x, y) and !inBox(s, .{ .x = x, .y = y })) return true;
        }
    }
    return false;
}

fn inBox(s: sketch.Sketch, p: sketch.Point) bool {
    for (s.nodes) |np| if (np.rect.contains(p)) return true;
    return false;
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
    const v = verdict(lat, h, run, lx, ly);
    if (v == .placed) lw.writeRun(lat, @intCast(lx), @intCast(ly), run);
    return v;
}

fn verdict(lat: *const lattice.Lattice, h: ink.Host, run: lw.Run, lx: i32, ly: i32) labels_edge.Verdict {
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
    return .placed;
}
