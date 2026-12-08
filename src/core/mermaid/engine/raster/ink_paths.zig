const std = @import("std");
const prim = @import("prim");
const sketch = @import("../sketch.zig");
const lattice = @import("../lattice.zig");
const ledger = @import("../base/ledger.zig");
const rail_star = @import("../base/rail_star.zig");
const sharing_mod = @import("../base/sharing.zig");
const colour_mod = @import("colour.zig");

const Dir4 = lattice.Dir4;
const Point = sketch.Point;
const Arms = lattice.Neighbours;
const EdgeId = ledger.EdgeId;

pub const CrossingCounts = struct {
    foreign_junction_violation: u32 = 0,
    arrowhead_transit_violation: u32 = 0,
    crossing_edge: ?EdgeId = null,
};

pub const Report = struct {
    cells_lost: u32 = 0,
    heads_lost: u32 = 0,
    crossings: CrossingCounts = .{},
};

const Head = struct { cell: Point, dir: Dir4 };

fn isLegalCrossing(existing: Arms, incoming: Arms) bool {
    return existing.straight() and incoming.straight() and existing.e != incoming.e;
}

const Ctx = struct {
    sharing: sharing_mod.Sharing,
    counts: *CrossingCounts,
    mode: prim.SubgraphEdges,

    fn segmentOverlap(self: Ctx, existing_edge: EdgeId, existing: Arms, incoming_edge: EdgeId, incoming: Arms, at: Point) bool {
        if (self.sharing.sameBundle(existing_edge, incoming_edge, at)) {
            if (existing_edge != incoming_edge and isLegalCrossing(existing, incoming) and self.counts.crossing_edge == null) self.counts.crossing_edge = incoming_edge;
            return false;
        }
        if (!isLegalCrossing(existing, incoming)) self.counts.foreign_junction_violation += 1;
        return true;
    }

    fn arrowheadTransit(self: Ctx, arrow_edge: EdgeId, incoming_edge: EdgeId, at: Point) bool {
        if (self.sharing.sameBundle(arrow_edge, incoming_edge, at)) return false;
        self.counts.arrowhead_transit_violation += 1;
        return true;
    }
};

pub fn mergeRole(existing: lattice.EdgeRole, incoming: lattice.EdgeRole) lattice.EdgeRole {
    return if (priority(incoming) > priority(existing)) incoming else existing;
}

fn priority(r: lattice.EdgeRole) u8 {
    return switch (r) {
        .fan_out_rail, .fan_in_rail => 3,
        .fan_out_dropper, .fan_in_dropper => 2,
        .back_edge, .self_loop => 1,
        .forward, .member_stroke => 0,
    };
}

const Attach = struct { border: Point, gap: ?Point };

fn attachment(lat: *const lattice.Lattice, p: Point, travel: Dir4) ?Attach {
    var at: Attach = .{ .border = p, .gap = null };
    var cell = lat.cell(p) orelse return null;
    if (cell.occupant == .empty) {
        at = .{ .border = p.step(travel), .gap = p };
        cell = lat.cell(at.border) orelse return null;
    }
    if (cell.occupant != .node_border) return null;
    return switch (cell.occupant.node_border.role) {
        .corner_nw, .corner_ne, .corner_se, .corner_sw => null,
        else => at,
    };
}

fn slide(lat: *const lattice.Lattice, endpoint: Point, head: Head) Head {
    const at = attachment(lat, endpoint, head.dir) orelse return head;
    const gap = at.gap orelse return head;
    return if (head.cell.step(head.dir).eql(gap)) .{ .cell = gap, .dir = head.dir } else head;
}

const Writer = struct {
    lat: *lattice.Lattice,
    lost: *u32,
    edge: EdgeId,
    kind: lattice.EdgeKind,
    role: lattice.EdgeRole,
    colour: u8,

    fn as(writer: Writer, edge: EdgeId, role: lattice.EdgeRole, colour: u8) Writer {
        var out = writer;
        out.edge = edge;
        out.role = role;
        out.colour = colour;
        return out;
    }

    fn stroke(writer: Writer, p: Point, arms: Arms) void {
        if (writer.lat.cell(p)) |cell| writer.ink(cell, arms);
    }

    fn ink(writer: Writer, cell: *lattice.Cell, arms: Arms) void {
        switch (cell.occupant) {
            .empty, .cluster_border => {
                cell.occupant = .{ .edge_segment = .{ .edge = writer.edge, .kind = writer.kind, .role = writer.role } };
                cell.stroke_kind = writer.kind;
                cell.colour = writer.colour;
            },
            .edge_segment => |*seg| {
                seg.role = mergeRole(seg.role, writer.role);
                if (seg.edge != writer.edge) seg.cohabit = .joined;
                cell.colour = colour_mod.merge(cell.colour, writer.colour);
            },
            .arrowhead => |tip| {
                if (tip.edge != writer.edge and arms.without(Arms.line(tip.dir)).toMask() != 0) {
                    writer.lost.* += 1;
                    return;
                }
                cell.colour = colour_mod.merge(cell.colour, writer.colour);
            },
            .node_interior, .node_border, .label_char, .label_cont => {
                writer.lost.* += 1;
                return;
            },
        }
        cell.neighbours = cell.neighbours.with(arms);
    }

    fn head(writer: Writer, maybe: ?Head, arrow: lattice.ArrowKind, ctx: ?Ctx) bool {
        const h = maybe orelse return false;
        const cell = writer.lat.cell(h.cell) orelse return false;
        const along = Arms.line(h.dir);
        switch (cell.occupant) {
            .empty, .edge_segment, .cluster_border => {
                const transit = if (ctx) |c| cell.occupant == .edge_segment and c.arrowheadTransit(cell.occupant.edge_segment.edge, writer.edge, h.cell) else false;
                cell.neighbours = if (transit) along else cell.neighbours.with(along);
                cell.occupant = .{ .arrowhead = .{ .dir = h.dir, .edge = writer.edge, .arrow = arrow } };
                cell.stroke_kind = writer.kind;
                cell.colour = writer.colour;
            },
            .arrowhead => |tip| {
                if (tip.edge != writer.edge and tip.dir != h.dir) {
                    writer.lost.* += 1;
                    return false;
                }
                cell.neighbours = cell.neighbours.with(along);
                cell.colour = colour_mod.merge(cell.colour, writer.colour);
            },
            .node_interior, .node_border, .label_char, .label_cont => {
                writer.lost.* += 1;
                return false;
            },
        }
        return cell.occupant.arrowhead.dir == h.dir;
    }

    fn port(writer: Writer, p: Point, arm: ?Dir4, facing: ?Head) void {
        const d = arm orelse return;
        if (writer.kind == .invisible) return;
        const at = attachment(writer.lat, p, d.reverse()) orelse return;
        if (facing) |h| if (h.cell.step(h.dir).eql(at.border)) return;
        const wall = writer.lat.cell(at.border).?;
        wall.neighbours = wall.neighbours.with(Arms.arm(d));
        if (writer.kind != .solid and wall.stroke_kind == .solid) wall.stroke_kind = writer.kind;
        if (at.gap) |gap| writer.stroke(gap, Arms.line(d));
    }
};

const Place = enum { through, corner, terminal };

const Walk = struct {
    writer: Writer,
    ctx: Ctx,
    first: ?Head = null,
    last: ?Head = null,

    fn visit(w: *Walk, at: Point, arms: Arms, lead: Dir4, trail: Dir4, place: Place) void {
        const cell = w.writer.lat.cell(at) orelse return;
        if (w.first == null) w.first = .{ .cell = at, .dir = lead };
        w.last = .{ .cell = at, .dir = trail };
        if (cell.occupant == .cluster_border) {
            if (w.ctx.mode == .bridge and place != .terminal) return;
            if (place == .corner) cell.neighbours = .{};
        }
        if (w.keepsFirstWriter(cell, arms, at, place == .corner)) return;
        w.writer.ink(cell, arms);
        markShared(cell, w.writer.edge, w.writer.role);
    }

    // test: "a joined cell stays joined under a later legal crossing; a crossed cell a later writer joins becomes joined"
    fn keepsFirstWriter(w: *Walk, cell: *lattice.Cell, arms: Arms, at: Point, corner: bool) bool {
        switch (cell.occupant) {
            .edge_segment => |*seg| {
                if (!w.ctx.segmentOverlap(seg.edge, cell.neighbours, w.writer.edge, arms, at)) return false;
                cell.colour = colour_mod.merge(cell.colour, w.writer.colour);
                if (corner or !isLegalCrossing(cell.neighbours, arms)) seg.cohabit = .joined else if (seg.cohabit != .joined) seg.cohabit = .crossed;
                return true;
            },
            .arrowhead => |tip| {
                const transit = w.ctx.arrowheadTransit(tip.edge, w.writer.edge, at);
                return transit or arms.without(Arms.line(tip.dir)).toMask() != 0;
            },
            else => return false,
        }
    }
};

fn railEnds(s: sketch.Sketch, edge: sketch.EdgePath) [2]bool {
    var ends = [2]bool{ false, false };
    if (edge.role != .member_stroke) return ends;
    for (s.rails) |rail| for (rail.taps) |tap| {
        if (tap.edge == edge.id and tap.continues) ends[@intFromBool(fanIn(rail))] = true;
    };
    return ends;
}

fn fanIn(rail: sketch.Rail) bool {
    return rail.role == .fan_in_dropper or rail.role == .fan_in_rail;
}

fn walkEdge(writer: Writer, edge: sketch.EdgePath, on_rail: [2]bool, ctx: Ctx) [2]?Head {
    const pts = edge.polyline;
    var legs: usize = 0;
    var it = sketch.geom.runs(pts);
    while (it.next()) |run| legs += @intFromBool(Dir4.of(run[0], run[1]) != null);
    var heads = [2]?Head{ null, null };
    if (legs == 0) return heads;

    var w: Walk = .{ .writer = writer, .ctx = ctx };
    var first_dir: ?Dir4 = null;
    var prev: ?Dir4 = null;
    var seen: usize = 0;
    it = sketch.geom.runs(pts);
    while (it.next()) |run| {
        const dir = Dir4.of(run[0], run[1]) orelse continue;
        seen += 1;
        const is_last = seen == legs;
        if (prev) |p| w.visit(run[0], Arms.arm(p.reverse()).with(Arms.arm(dir)), dir, if (is_last) dir else p, .corner);
        var c = run[0].step(dir);
        while (!c.eql(run[1])) : (c = c.step(dir)) w.visit(c, Arms.line(dir), dir, dir, if (is_last and c.step(dir).eql(run[1])) .terminal else .through);
        if (first_dir == null) first_dir = dir;
        prev = dir;
    }

    const far = pts[pts.len - 1];
    if (!on_rail[0] and edge.arrow_from != .none) if (w.first) |f| {
        heads[0] = slide(writer.lat, pts[0], .{ .cell = f.cell, .dir = f.dir.reverse() });
    };
    if (!on_rail[1] and edge.arrow_to != .none) if (w.last) |l| {
        heads[1] = slide(writer.lat, far, l);
    };
    if (!on_rail[0]) writer.port(pts[0], first_dir, heads[0]);
    if (!on_rail[1]) writer.port(far, prev.?.reverse(), heads[1]);
    return heads;
}

pub fn edges(lat: *lattice.Lattice, s: sketch.Sketch, subgraph_edges: prim.SubgraphEdges) Report {
    var out: Report = .{};
    const ctx: Ctx = .{ .sharing = s.sharing, .counts = &out.crossings, .mode = subgraph_edges };
    for (s.edges) |edge| {
        const on_rail = railEnds(s, edge);
        const writer: Writer = .{ .lat = lat, .lost = &out.cells_lost, .edge = edge.id, .kind = edge.kind, .role = edge.role, .colour = colour_mod.ofOrigin(lat, edge.origin) };
        const heads = walkEdge(writer, edge, on_rail, ctx);
        for ([2]usize{ 1, 0 }, [2]lattice.ArrowKind{ edge.arrow_to, edge.arrow_from }) |end, arrow| {
            if (!writer.head(heads[end], arrow, ctx) and arrow != .none and !on_rail[end]) out.heads_lost += 1;
        }
    }
    resolveMasks(lat, s);
    return out;
}

pub fn rails(lat: *lattice.Lattice, s: sketch.Sketch) u32 {
    var lost: u32 = 0;
    for (s.rails) |rail| {
        const fan_in = fanIn(rail);
        const bar_role: lattice.EdgeRole = if (fan_in) .fan_in_rail else .fan_out_rail;
        const drop_role: lattice.EdgeRole = if (fan_in) .fan_in_dropper else .fan_out_dropper;
        const bar: Writer = .{ .lat = lat, .lost = &lost, .edge = rail.taps[0].edge, .kind = rail.kind, .role = bar_role, .colour = colour_mod.ofRail(lat, rail) };

        const x0 = rail.crossbar[0].x;
        const x1 = rail.crossbar[1].x;
        var x = x0;
        while (x <= x1) : (x += 1) {
            bar.as(bar.edge, bar_role, colour_mod.ofCrossbarCell(lat, rail, x)).stroke(.{ .x = x, .y = rail.crossbar[0].y }, .{ .e = x < x1, .w = x > x0 });
        }

        const pts = rail.stem;
        const pivot_head = pivotHead(rail);
        if (!fan_in) bar.port(pts[0], firstDir(pts), pivot_head) else if (pts.len >= 2) bar.port(pts[0], Dir4.of(pts[0], pts[1]), pivot_head);
        var prev: ?Dir4 = null;
        var it = sketch.geom.runs(pts);
        while (it.next()) |run| {
            const dir = Dir4.of(run[0], run[1]) orelse continue;
            if (prev) |p| bar.stroke(run[0], Arms.arm(p.reverse()).with(Arms.arm(dir)));
            var c = run[0].step(dir);
            while (!c.eql(run[1])) : (c = c.step(dir)) bar.stroke(c, Arms.line(dir));
            prev = dir;
        }
        if (prev) |dir| bar.stroke(pts[pts.len - 1], Arms.arm(dir.reverse()));
        _ = bar.head(pivot_head, rail.pivot_arrow, null);

        for (rail.taps) |t| {
            const drop = bar.as(t.edge, drop_role, colour_mod.ofOrigin(lat, t.origin));
            const tap_head = if (t.continues) null else tapHead(t);
            if (!t.continues) drop.port(t.landing, Dir4.of(t.landing, t.at), tap_head);
            const dir = Dir4.of(t.at, t.landing) orelse continue;
            bar.as(t.edge, bar_role, colour_mod.ofCrossbarCell(lat, rail, t.at.x)).stroke(t.at, Arms.arm(dir));
            var c = t.at.step(dir);
            while (!c.eql(t.landing)) : (c = c.step(dir)) drop.stroke(c, Arms.line(dir));
            _ = drop.head(tap_head, t.arrow, null);
        }
    }
    return lost;
}

fn firstDir(pts: []const Point) ?Dir4 {
    var it = sketch.geom.runs(pts);
    while (it.next()) |run| if (Dir4.of(run[0], run[1])) |d| return d;
    return null;
}

fn pivotHead(rail: sketch.Rail) ?Head {
    if (rail.pivot_arrow == .none) return null;
    const dir = firstDir(rail.stem) orelse return null;
    return .{ .cell = rail.stem[0].step(dir), .dir = dir.reverse() };
}

fn tapHead(tap: sketch.Tap) ?Head {
    if (tap.arrow == .none) return null;
    const dir = Dir4.of(tap.at, tap.landing) orelse return null;
    if (tap.at.step(dir).eql(tap.landing)) return null;
    return .{ .cell = tap.landing.step(dir.reverse()), .dir = dir };
}

fn railRole(role: lattice.EdgeRole) ?lattice.EdgeRole {
    return switch (role) {
        .fan_out_rail, .fan_out_dropper => .fan_out_rail,
        .fan_in_rail, .fan_in_dropper => .fan_in_rail,
        else => null,
    };
}

pub fn markShared(cell: *lattice.Cell, edge_id: EdgeId, role: lattice.EdgeRole) void {
    const rail = railRole(role) orelse return;
    if (cell.occupant != .edge_segment) return;
    const seg = &cell.occupant.edge_segment;
    if (seg.edge != edge_id and railRole(seg.role) == rail) seg.role = rail;
}

pub fn resolveMasks(lat: *lattice.Lattice, s: sketch.Sketch) void {
    if (s.direction == .LR or s.direction == .RL) return;
    for (lat.cells, 0..) |*cell, i| {
        if (cell.occupant != .edge_segment or cell.occupant.edge_segment.role != .fan_out_rail) continue;
        const nb = cell.neighbours;
        if (!(nb.n and nb.s) or !(nb.e or nb.w)) continue;
        const at: Point = .{ .x = @intCast(i % lat.width), .y = @intCast(i / lat.width) };
        if (onRail(s, at) or continuesColumn(lat, at)) continue;
        const rect = pivotRect(s, cell.occupant.edge_segment.edge) orelse continue;
        const drop: Dir4 = if (rect.bottom() <= at.y) .south else if (rect.y > at.y) .north else continue;
        if (!armIsAnswered(lat, at.step(drop), drop)) cell.neighbours = nb.without(Arms.arm(drop));
    }
}

fn continuesColumn(lat: *const lattice.Lattice, at: Point) bool {
    for ([2]Dir4{ .north, .south }) |d| {
        const c = lat.cell(at.step(d)) orelse continue;
        if (c.occupant != .edge_segment or railRole(c.occupant.edge_segment.role) == null) continue;
        if (c.neighbours.e or c.neighbours.w) return true;
    }
    return false;
}

fn armIsAnswered(lat: *const lattice.Lattice, next: Point, d: Dir4) bool {
    const c = lat.cell(next) orelse return false;
    return switch (c.occupant) {
        .arrowhead => |head| head.dir == d,
        .edge_segment => c.neighbours.has(d.reverse()),
        else => false,
    };
}

fn pivotRect(s: sketch.Sketch, edge_id: EdgeId) ?sketch.Rect {
    var found: ?ledger.NodeId = null;
    for (s.sharing.claims) |claim| {
        if (claim.polarity != .out or !claimHasEdge(claim, edge_id)) continue;
        const checked = rail_star.check(claim);
        if (checked.star_law.wrong_polarity_end) return null;
        const pivot = checked.derived_pivot orelse return null;
        if (found != null and found.? != pivot) return null;
        found = pivot;
    }
    const np = sketch.placementById(s.nodes, found orelse return null) orelse return null;
    return np.rect;
}

fn claimHasEdge(claim: rail_star.RailClaim, edge_id: EdgeId) bool {
    for (claim.members) |member| if (member.edge == edge_id) return true;
    return false;
}

fn onRail(s: sketch.Sketch, c: Point) bool {
    for (s.rails) |rail| {
        if (c.y == rail.crossbar[0].y and c.x >= rail.crossbar[0].x and c.x <= rail.crossbar[1].x) return true;
        var stem = sketch.geom.runs(rail.stem);
        while (stem.next()) |run| if (c.onRun(run[0], run[1])) return true;
    }
    return false;
}

fn bitIsPhantom(lat: *const lattice.Lattice, at: Point, d: Dir4) bool {
    const near = lat.cell(at.step(d)) orelse return true;
    if (near.occupant != .empty) return false;
    const far = lat.cell(at.stepBy(d, 2)) orelse return true;
    return switch (far.occupant) {
        .empty => true,
        .arrowhead => false,
        else => !far.neighbours.has(d.reverse()),
    };
}

pub fn reconcile(lat: *lattice.Lattice) void {
    for (lat.cells, 0..) |*cell, i| {
        if (cell.occupant != .edge_segment and cell.occupant != .cluster_border) continue;
        const at: Point = .{ .x = @intCast(i % lat.width), .y = @intCast(i / lat.width) };
        for (std.enums.values(Dir4)) |d| {
            if (cell.neighbours.has(d) and bitIsPhantom(lat, at, d)) cell.neighbours = cell.neighbours.without(Arms.arm(d));
        }
    }
}

test {
    _ = @import("ink_paths_test.zig");
}
