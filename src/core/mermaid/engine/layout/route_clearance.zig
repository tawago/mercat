const std = @import("std");
const pb = @import("../base/ledger.zig");
const sk = @import("../sketch.zig");
const sketch_clearance = @import("../sketch_clearance.zig");
const EdgePorts = @import("port_plan.zig").EdgePorts;

const Cell = sk.Point;
const Pass = packed struct(u7) {
    horizontal: bool = false,
    vertical: bool = false,
    bend: bool = false,
    north: bool = false,
    south: bool = false,
    east: bool = false,
    west: bool = false,

    fn toward(self: *Pass, from: Cell, to: Cell) void {
        if (to.x > from.x) self.east = true;
        if (to.x < from.x) self.west = true;
        if (to.y > from.y) self.south = true;
        if (to.y < from.y) self.north = true;
    }
};
const CellMap = std.AutoArrayHashMapUnmanaged(Cell, Pass);
const End = struct { port: sk.Port, decorated: bool };

pub const Run = struct { edge: pb.EdgeId, from: pb.NodeId, to: pb.NodeId };

pub const Scene = struct {
    a: std.mem.Allocator,
    direction: sk.Direction = .TD,
    placements: []const sk.NodePlacement,
    existing: []const sk.EdgePath = &.{},
    rails: []const sk.Rail = &.{},
    ports: []const EdgePorts = &.{},
    bundles: pb.RealizedBundles = .{},
    slots: []const sk.Slot = &.{},
    unshared: bool = false,

    pub fn conflicts(sc: Scene, edge: pb.EdgeId, polyline: []const sk.Point) error{OutOfMemory}!bool {
        var candidate = try cells(sc.a, polyline);
        defer candidate.deinit(sc.a);
        for (sc.existing) |other| {
            if (other.kind == .invisible or sameBundle(edge, other.id, sc.bundles)) continue;
            var occupied = try cells(sc.a, other.polyline);
            defer occupied.deinit(sc.a);
            for (candidate.keys(), candidate.values()) |cell, mine| {
                const theirs = occupied.get(cell) orelse continue;
                if (arrowPoint(other.polyline, cell, other.arrow_from != .none, other.arrow_to != .none) or !transversal(mine, theirs)) return true;
            }
        }
        return false;
    }

    pub fn railArrows(sc: Scene, polyline: []const sk.Point, from: pb.NodeId, to: pb.NodeId) error{OutOfMemory}!bool {
        var candidate = try cells(sc.a, polyline);
        defer candidate.deinit(sc.a);
        for (sc.rails) |rail| for (candidate.keys()) |cell| {
            if ((rail.pivot == from or rail.pivot == to) and rail.pivot_arrow != .none and arrowPoint(rail.stem, cell, true, false)) return true;
            for (rail.taps) |tap| {
                if ((tap.node != from and tap.node != to) or tap.continues) continue;
                if (tap.arrow != .none and arrowPoint(&.{ tap.at, tap.landing }, cell, false, true)) return true;
            }
        };
        return false;
    }

    pub fn ridesRail(sc: Scene, polyline: []const sk.Point) error{OutOfMemory}!bool {
        var ink: CellMap = .empty;
        defer ink.deinit(sc.a);
        for (sc.rails) |rail| try railCells(sc.a, &ink, rail);
        if (ink.count() == 0) return false;
        var legs = sk.geom.runs(polyline);
        while (legs.next()) |leg| {
            if (leg[0].eql(leg[1])) continue;
            var run: u32 = 0;
            var walk = sk.geom.cells(leg[0], leg[1]);
            while (walk.next()) |c| {
                run = if (ink.contains(c)) run + 1 else 0;
                if (run >= 2) return true;
            }
        }
        return false;
    }

    fn railJunctions(sc: Scene, polyline: []const sk.Point) error{OutOfMemory}!bool {
        var candidate = try cells(sc.a, polyline);
        defer candidate.deinit(sc.a);
        for (sc.rails) |rail| {
            if (rail.stem.len != 0 and candidate.contains(rail.junction())) return true;
            for (rail.taps) |tap| if (candidate.contains(tap.at)) return true;
        }
        return false;
    }

    pub fn reserved(sc: Scene, edge: pb.EdgeId, polyline: []const sk.Point) error{OutOfMemory}!bool {
        var candidate = try cells(sc.a, polyline);
        defer candidate.deinit(sc.a);
        var own: ?[2]sk.Port = null;
        for (sc.ports) |item| if (item.edge == edge) {
            own = .{ item.source, item.target };
        };
        for (sc.ports) |item| {
            if (item.edge == edge or sc.exempt(edge, item.edge)) continue;
            for (ends(item)) |end| {
                if (own) |ports| if (ports[0].eql(end.port) or ports[1].eql(end.port)) continue;
                const at = (sk.placementById(sc.placements, end.port.node) orelse continue).portPoint(end.port);
                if (reservedConflict(candidate, at.step(end.port.side), end.port.side, end.decorated)) return true;
                if (item.unshared and end.decorated and candidate.contains(at.stepBy(end.port.side, 2))) return true;
            }
        }
        return false;
    }

    pub fn railReserved(sc: Scene, rail: sk.Rail) error{OutOfMemory}!bool {
        var candidate: CellMap = .empty;
        defer candidate.deinit(sc.a);
        try railCells(sc.a, &candidate, rail);
        for (sc.ports) |item| {
            if (railMember(rail, item.edge, sc.bundles) or contains(sc.bundles.discharged, item.edge)) continue;
            for (ends(item)) |end| {
                const at = (sk.placementById(sc.placements, end.port.node) orelse continue).portPoint(end.port);
                if (railLandsOn(rail, at)) continue;
                if (reservedConflict(candidate, at.step(end.port.side), end.port.side, end.decorated)) return true;
            }
        }
        return false;
    }

    pub fn guarded(sc: Scene, edge: pb.EdgeId) error{OutOfMemory}![]const sk.NodePlacement {
        var out: std.ArrayListUnmanaged(sk.NodePlacement) = .empty;
        try out.appendSlice(sc.a, sc.placements);
        var sentinel: pb.NodeId = std.math.maxInt(pb.NodeId);
        for (sc.ports) |item| {
            if (item.edge == edge or sc.exempt(edge, item.edge)) continue;
            for (ends(item)) |end| {
                if (!end.decorated) continue;
                const cell = (sk.placementById(sc.placements, end.port.node) orelse continue).portPoint(end.port).step(end.port.side);
                const rect: sk.Rect = if (end.port.side.vertical()) .{ .x = cell.x - 1, .y = cell.y, .w = 3, .h = 1 } else .{ .x = cell.x, .y = cell.y - 1, .w = 1, .h = 3 };
                try out.append(sc.a, .{ .id = sentinel, .rect = rect, .shape = .rect, .lines = &.{}, .cluster_id = null });
                sentinel -= 1;
            }
        }
        return out.toOwnedSlice(sc.a);
    }

    fn exempt(sc: Scene, edge: pb.EdgeId, other: pb.EdgeId) bool {
        return sameBundle(edge, other, sc.bundles) or contains(sc.bundles.discharged, other);
    }

    pub fn blocked(sc: Scene, run: Run, polyline: []const sk.Point) error{OutOfMemory}!bool {
        return touchesForeignNode(polyline, sc.placements, run.from, run.to) or try sc.conflicts(run.edge, polyline);
    }

    pub fn clears(sc: Scene, run: Run, polyline: []const sk.Point) error{OutOfMemory}!bool {
        if (try sc.reserved(run.edge, polyline) or try sc.ridesRail(polyline)) return false;
        if (touchesForeignNode(polyline, sc.placements, run.from, run.to)) return false;
        var unshared = false;
        for (sc.ports) |item| if (item.edge == run.edge) {
            unshared = item.unshared;
            break;
        };
        if (unshared and legTouchesForeignNode(polyline, sc.placements, run.from, run.to)) return false;
        if (sc.bundles.memberships.len == 0) return true;
        return !try sc.blocked(run, polyline) and !try sc.railJunctions(polyline) and !try sc.railArrows(polyline, run.from, run.to);
    }
};

fn ends(item: EdgePorts) [2]End {
    return .{ .{ .port = item.source, .decorated = item.source_decorated }, .{ .port = item.target, .decorated = item.target_decorated } };
}

fn reservedConflict(candidate: CellMap, cell: sk.Point, side: sk.Dir4, decorated: bool) bool {
    const vertical = side.vertical();
    if (candidate.get(cell)) |theirs| {
        if (decorated or !transversal(theirs, if (vertical) .{ .vertical = true } else .{ .horizontal = true })) return true;
    }
    if (!decorated) return false;
    inline for ([_]sk.Dir4{ .west, .east, .north, .south }) |d| {
        if (d.vertical() != vertical) if (candidate.get(cell.step(d))) |p| if (@field(p, @tagName(d.reverse()))) return true;
    }
    return false;
}

fn railCells(a: std.mem.Allocator, out: *CellMap, rail: sk.Rail) error{OutOfMemory}!void {
    try cellsInto(a, out, rail.stem);
    try cellsInto(a, out, &rail.crossbar);
    for (rail.taps) |tap| try cellsInto(a, out, &.{ tap.at, tap.landing });
}

fn railLandsOn(rail: sk.Rail, point: sk.Point) bool {
    if (rail.stem.len != 0 and rail.stem[0].eql(point)) return true;
    for (rail.taps) |tap| if (tap.landing.eql(point)) return true;
    return false;
}

fn railMember(rail: sk.Rail, edge: pb.EdgeId, bundles: pb.RealizedBundles) bool {
    for (rail.taps) |tap| if (tap.edge == edge or sameBundle(tap.edge, edge, bundles)) return true;
    return false;
}

pub fn isIndependent(edge: pb.EdgeId, bundles: pb.RealizedBundles) bool {
    for (bundles.memberships) |membership| {
        if (membership.edge != edge) continue;
        inline for ([2]?pb.MembershipDisposition{ membership.source, membership.target }) |disposition| {
            if (disposition) |value| if (value == .independent) return true;
        }
        return false;
    }
    return false;
}

pub fn touchesForeignNode(polyline: []const sk.Point, placements: []const sk.NodePlacement, from: pb.NodeId, to: pb.NodeId) bool {
    return touches(polyline, placements, from, to, true);
}

pub fn legTouchesForeignNode(polyline: []const sk.Point, placements: []const sk.NodePlacement, from: pb.NodeId, to: pb.NodeId) bool {
    return touches(polyline, placements, from, to, false);
}

fn touches(polyline: []const sk.Point, placements: []const sk.NodePlacement, from: pb.NodeId, to: pb.NodeId, spare_ends: bool) bool {
    if (polyline.len < 2) return false;
    for (polyline[1..], 0..) |point, i| {
        const prev = polyline[i];
        if (spare_ends and i == 0 and perpendicularEndpointLeg(prev, point, placements, from)) continue;
        if (spare_ends and i + 2 == polyline.len and perpendicularEndpointLeg(point, prev, placements, to)) continue;
        const horizontal = prev.y == point.y;
        const lo = if (horizontal) @min(prev.x, point.x) else @min(prev.y, point.y);
        const hi = if (horizontal) @max(prev.x, point.x) else @max(prev.y, point.y);
        if (sketch_clearance.lineTouchesAny(horizontal, if (horizontal) prev.y else prev.x, lo, hi, placements, from, to)) return true;
    }
    return false;
}

fn perpendicularEndpointLeg(endpoint: sk.Point, adjacent: sk.Point, placements: []const sk.NodePlacement, id: pb.NodeId) bool {
    const rect = (sk.placementById(placements, id) orelse return false).rect;
    if (endpoint.y == rect.y or endpoint.y == rect.bottom() - 1) return endpoint.x == adjacent.x;
    if (endpoint.x == rect.x or endpoint.x == rect.right() - 1) return endpoint.y == adjacent.y;
    return false;
}

fn sameBundle(a: pb.EdgeId, b: pb.EdgeId, bundles: pb.RealizedBundles) bool {
    for (bundles.selected_bundles) |sel| if (contains(sel.members, a) and contains(sel.members, b)) return true;
    for (bundles.fused) |members| if (contains(members, a) and contains(members, b)) return true;
    return false;
}

fn contains(edges: []const pb.EdgeId, edge: pb.EdgeId) bool {
    return std.mem.indexOfScalar(pb.EdgeId, edges, edge) != null;
}

fn cells(a: std.mem.Allocator, points: []const sk.Point) error{OutOfMemory}!CellMap {
    var out: CellMap = .empty;
    try cellsInto(a, &out, points);
    return out;
}

fn cellsInto(a: std.mem.Allocator, out: *CellMap, points: []const sk.Point) error{OutOfMemory}!void {
    if (points.len == 0) return;
    var path: std.ArrayListUnmanaged(Cell) = .empty;
    defer path.deinit(a);
    try path.append(a, points[0]);
    for (points[1..], 0..) |point, i| {
        var cursor = points[i];
        while (cursor.x != point.x) {
            cursor.x += std.math.sign(point.x - cursor.x);
            try path.append(a, cursor);
        }
        while (cursor.y != point.y) {
            cursor.y += std.math.sign(point.y - cursor.y);
            try path.append(a, cursor);
        }
    }
    const last = path.items.len - 1;
    for (path.items, 0..) |cell, i| {
        var pass: Pass = .{};
        if (i > 0) pass.toward(cell, path.items[i - 1]);
        if (i < last) pass.toward(cell, path.items[i + 1]);
        if (i == 0 or i == last) {
            pass.bend = true;
            if (pass.north or pass.south) {
                pass.north = true;
                pass.south = true;
            }
            if (pass.east or pass.west) {
                pass.east = true;
                pass.west = true;
            }
        } else if (path.items[i - 1].y == cell.y and path.items[i + 1].y == cell.y) {
            pass.horizontal = true;
        } else if (path.items[i - 1].x == cell.x and path.items[i + 1].x == cell.x) {
            pass.vertical = true;
        } else pass.bend = true;
        const slot = try out.getOrPut(a, cell);
        slot.value_ptr.* = if (slot.found_existing) @bitCast(@as(u7, @bitCast(slot.value_ptr.*)) | @as(u7, @bitCast(pass))) else pass;
    }
}

fn transversal(a: Pass, b: Pass) bool {
    if (a.bend or b.bend or a.horizontal == a.vertical or b.horizontal == b.vertical) return false;
    return a.horizontal != b.horizontal;
}

fn arrowPoint(points: []const sk.Point, cell: Cell, arrow_from: bool, arrow_to: bool) bool {
    if (points.len < 2) return false;
    if (arrow_from and cell.eql(points[0].toward(points[1]))) return true;
    return arrow_to and cell.eql(points[points.len - 1].toward(points[points.len - 2]));
}
