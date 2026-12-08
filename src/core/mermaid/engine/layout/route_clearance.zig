const std = @import("std");
const pb = @import("../base/ledger.zig");
const sk = @import("../sketch.zig");
const sketch_clearance = @import("../sketch_clearance.zig");

const Cell = sk.Point;
const Arms = struct {
    north: bool = false,
    south: bool = false,
    east: bool = false,
    west: bool = false,

    fn toward(self: *Arms, from: Cell, to: Cell) void {
        if (to.x > from.x) self.east = true;
        if (to.x < from.x) self.west = true;
        if (to.y > from.y) self.south = true;
        if (to.y < from.y) self.north = true;
    }
};

const Pass = struct {
    horizontal: bool = false,
    vertical: bool = false,
    bend: bool = false,
    arms: Arms = .{},

    fn merge(self: *Pass, other: Pass) void {
        self.horizontal = self.horizontal or other.horizontal;
        self.vertical = self.vertical or other.vertical;
        self.bend = self.bend or other.bend;
        self.arms.north = self.arms.north or other.arms.north;
        self.arms.south = self.arms.south or other.arms.south;
        self.arms.east = self.arms.east or other.arms.east;
        self.arms.west = self.arms.west or other.arms.west;
    }
};

const CellMap = std.AutoArrayHashMapUnmanaged(Cell, Pass);

pub fn conflicts(
    a: std.mem.Allocator,
    edge: pb.EdgeId,
    polyline: []const sk.Point,
    existing: []const sk.EdgePath,
    bundles: pb.RealizedBundles,
) error{OutOfMemory}!bool {
    var candidate = try cells(a, polyline);
    defer candidate.deinit(a);
    for (existing) |other| {
        if (other.kind == .invisible) continue;
        if (sameBundle(edge, other.id, bundles)) continue;
        var occupied = try cells(a, other.polyline);
        defer occupied.deinit(a);
        for (candidate.keys()) |cell| {
            const theirs = occupied.get(cell) orelse continue;
            if (arrowCell(other, cell)) return true;
            if (!transversal(candidate.get(cell).?, theirs)) return true;
        }
    }
    return false;
}

pub fn conflictsRailArrows(a: std.mem.Allocator, polyline: []const sk.Point, rails: []const sk.Rail, from: pb.NodeId, to: pb.NodeId) error{OutOfMemory}!bool {
    var candidate = try cells(a, polyline);
    defer candidate.deinit(a);
    for (rails) |rail| {
        for (candidate.keys()) |cell| {
            if ((rail.pivot == from or rail.pivot == to) and rail.pivot_arrow != .none and arrowPoint(rail.stem, cell, true, false)) return true;
            for (rail.taps) |tap| {
                if (tap.node != from and tap.node != to) continue;
                if (tap.continues) continue;
                const segment = [_]sk.Point{ tap.at, tap.landing };
                if (tap.arrow != .none and arrowPoint(&segment, cell, false, true)) return true;
            }
        }
    }
    return false;
}

pub fn ridesRail(a: std.mem.Allocator, polyline: []const sk.Point, rails: []const sk.Rail) error{OutOfMemory}!bool {
    var ink: CellMap = .empty;
    defer ink.deinit(a);
    for (rails) |rail| try railCells(a, &ink, rail);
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

pub fn conflictsRailJunctions(a: std.mem.Allocator, polyline: []const sk.Point, rails: []const sk.Rail) error{OutOfMemory}!bool {
    var candidate = try cells(a, polyline);
    defer candidate.deinit(a);
    for (rails) |rail| {
        if (rail.stem.len != 0 and candidate.contains(rail.junction())) return true;
        for (rail.taps) |tap| if (candidate.contains(tap.at)) return true;
    }
    return false;
}

pub fn conflictsReservedTerminals(a: std.mem.Allocator, edge: pb.EdgeId, polyline: []const sk.Point, placements: []const sk.NodePlacement, edge_ports: anytype, bundles: pb.RealizedBundles) error{OutOfMemory}!bool {
    var candidate = try cells(a, polyline);
    defer candidate.deinit(a);
    var own: ?[2]sk.Port = null;
    for (edge_ports) |item| if (item.edge == edge) {
        own = .{ item.source, item.target };
    };
    for (edge_ports) |item| {
        if (item.edge == edge) continue;
        if (sameBundle(edge, item.edge, bundles)) continue;
        if (contains(bundles.discharged, item.edge)) continue;
        const ends = [2]struct { port: sk.Port, decorated: bool }{
            .{ .port = item.source, .decorated = item.source_decorated },
            .{ .port = item.target, .decorated = item.target_decorated },
        };
        for (ends) |end| {
            if (own) |ports| if (ports[0].eql(end.port) or ports[1].eql(end.port)) continue;
            const placement = sk.placementById(placements, end.port.node) orelse continue;
            if (reservedConflict(candidate, offNodePoint(placement, end.port), end.port.side, end.decorated)) return true;
            if (item.unshared and end.decorated and candidate.contains(baseCell(placement, end.port))) return true;
        }
    }
    return false;
}

fn reservedConflict(candidate: CellMap, reserved: sk.Point, side: sk.Dir4, decorated: bool) bool {
    const vertical = side.vertical();
    if (candidate.get(reserved)) |theirs| {
        if (decorated) return true;
        const run: Pass = if (vertical) .{ .vertical = true } else .{ .horizontal = true };
        if (!transversal(theirs, run)) return true;
    }
    if (!decorated) return false;
    if (vertical) {
        if (candidate.get(reserved.step(.west))) |west| if (west.arms.east) return true;
        if (candidate.get(reserved.step(.east))) |east| if (east.arms.west) return true;
    } else {
        if (candidate.get(reserved.step(.north))) |north| if (north.arms.south) return true;
        if (candidate.get(reserved.step(.south))) |south| if (south.arms.north) return true;
    }
    return false;
}

pub fn railConflictsReservedTerminals(a: std.mem.Allocator, rail: sk.Rail, placements: []const sk.NodePlacement, edge_ports: anytype, bundles: pb.RealizedBundles) error{OutOfMemory}!bool {
    var candidate: CellMap = .empty;
    defer candidate.deinit(a);
    try railCells(a, &candidate, rail);
    for (edge_ports) |item| {
        if (railMember(rail, item.edge, bundles)) continue;
        if (contains(bundles.discharged, item.edge)) continue;
        const ends = [2]struct { port: sk.Port, decorated: bool }{
            .{ .port = item.source, .decorated = item.source_decorated },
            .{ .port = item.target, .decorated = item.target_decorated },
        };
        for (ends) |end| {
            const placement = sk.placementById(placements, end.port.node) orelse continue;
            if (railLandsOn(rail, placement.portPoint(end.port))) continue;
            if (reservedConflict(candidate, offNodePoint(placement, end.port), end.port.side, end.decorated)) return true;
        }
    }
    return false;
}

pub fn withDecoratedTerminalBoxes(a: std.mem.Allocator, edge: pb.EdgeId, placements: []const sk.NodePlacement, edge_ports: anytype, bundles: pb.RealizedBundles) error{OutOfMemory}![]const sk.NodePlacement {
    var out: std.ArrayListUnmanaged(sk.NodePlacement) = .empty;
    try out.appendSlice(a, placements);
    var sentinel: pb.NodeId = std.math.maxInt(pb.NodeId);
    for (edge_ports) |item| {
        if (item.edge == edge or sameBundle(edge, item.edge, bundles) or contains(bundles.discharged, item.edge)) continue;
        const ends = [2]struct { port: sk.Port, decorated: bool }{
            .{ .port = item.source, .decorated = item.source_decorated },
            .{ .port = item.target, .decorated = item.target_decorated },
        };
        for (ends) |end| {
            if (!end.decorated) continue;
            const placement = sk.placementById(placements, end.port.node) orelse continue;
            const cell = offNodePoint(placement, end.port);
            const rect: sk.Rect = switch (end.port.side) {
                .north, .south => .{ .x = cell.x - 1, .y = cell.y, .w = 3, .h = 1 },
                .west, .east => .{ .x = cell.x, .y = cell.y - 1, .w = 1, .h = 3 },
            };
            try out.append(a, .{ .id = sentinel, .rect = rect, .shape = .rect, .lines = &.{}, .cluster_id = null });
            sentinel -= 1;
        }
    }
    return out.toOwnedSlice(a);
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

fn baseCell(placement: sk.NodePlacement, port: sk.Port) Cell {
    return placement.portPoint(port).stepBy(port.side, 2);
}

fn offNodePoint(placement: sk.NodePlacement, port: sk.Port) sk.Point {
    return placement.portPoint(port).step(port.side);
}

pub fn blocked(
    a: std.mem.Allocator,
    edge: pb.EdgeId,
    polyline: []const sk.Point,
    existing: []const sk.EdgePath,
    bundles: pb.RealizedBundles,
    placements: []const sk.NodePlacement,
    from: pb.NodeId,
    to: pb.NodeId,
) error{OutOfMemory}!bool {
    if (touchesForeignNode(polyline, placements, from, to)) return true;
    return conflicts(a, edge, polyline, existing, bundles);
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

pub fn polylineClears(
    a: std.mem.Allocator,
    edge: pb.EdgeId,
    polyline: []const sk.Point,
    existing: []const sk.EdgePath,
    rails: []const sk.Rail,
    placements: []const sk.NodePlacement,
    edge_ports: anytype,
    bundles: pb.RealizedBundles,
    from: pb.NodeId,
    to: pb.NodeId,
) error{OutOfMemory}!bool {
    if (try conflictsReservedTerminals(a, edge, polyline, placements, edge_ports, bundles)) return false;
    if (try ridesRail(a, polyline, rails)) return false;
    if (touchesForeignNode(polyline, placements, from, to)) return false;
    const unshared = unsharedEdge(edge_ports, edge);
    if (unshared and legTouchesForeignNode(polyline, placements, from, to)) return false;
    if (bundles.memberships.len == 0) return true;
    return !try blocked(a, edge, polyline, existing, bundles, placements, from, to) and
        !try conflictsRailJunctions(a, polyline, rails) and
        !try conflictsRailArrows(a, polyline, rails, from, to);
}

pub fn touchesForeignNode(polyline: []const sk.Point, placements: []const sk.NodePlacement, from: pb.NodeId, to: pb.NodeId) bool {
    if (polyline.len == 0) return false;
    const from_rect = placementRect(placements, from);
    const to_rect = placementRect(placements, to);
    for (polyline[1..], 0..) |point, i| {
        const prev = polyline[i];
        if (i == 0 and from_rect != null and perpendicularEndpointLeg(prev, point, from_rect.?)) continue;
        if (i + 2 == polyline.len and to_rect != null and perpendicularEndpointLeg(point, prev, to_rect.?)) continue;
        const horizontal = prev.y == point.y;
        const lo = if (horizontal) @min(prev.x, point.x) else @min(prev.y, point.y);
        const hi = if (horizontal) @max(prev.x, point.x) else @max(prev.y, point.y);
        if (sketch_clearance.lineTouchesAny(horizontal, if (horizontal) prev.y else prev.x, lo, hi, placements, from, to)) return true;
    }
    return false;
}

fn unsharedEdge(edge_ports: anytype, edge: pb.EdgeId) bool {
    for (edge_ports) |item| if (item.edge == edge) return item.unshared;
    return false;
}

pub fn loopTouchesForeignNode(polyline: []const sk.Point, placements: []const sk.NodePlacement, node: pb.NodeId) bool {
    return legTouchesForeignNode(polyline, placements, node, node);
}

pub fn legTouchesForeignNode(polyline: []const sk.Point, placements: []const sk.NodePlacement, from: pb.NodeId, to: pb.NodeId) bool {
    if (polyline.len < 2) return false;
    for (polyline[1..], 0..) |point, i| {
        const prev = polyline[i];
        const horizontal = prev.y == point.y;
        const lo = if (horizontal) @min(prev.x, point.x) else @min(prev.y, point.y);
        const hi = if (horizontal) @max(prev.x, point.x) else @max(prev.y, point.y);
        if (sketch_clearance.lineTouchesAny(horizontal, if (horizontal) prev.y else prev.x, lo, hi, placements, from, to)) return true;
    }
    return false;
}

fn placementRect(placements: []const sk.NodePlacement, id: pb.NodeId) ?sk.Rect {
    for (placements) |placement| if (placement.id == id) return placement.rect;
    return null;
}

fn perpendicularEndpointLeg(endpoint: sk.Point, adjacent: sk.Point, rect: sk.Rect) bool {
    if (endpoint.y == rect.y or endpoint.y == rect.bottom() - 1) return endpoint.x == adjacent.x;
    if (endpoint.x == rect.x or endpoint.x == rect.right() - 1) return endpoint.y == adjacent.y;
    return false;
}

fn sameBundle(a: pb.EdgeId, b: pb.EdgeId, bundles: pb.RealizedBundles) bool {
    for (bundles.selected_bundles) |sel| {
        if (contains(sel.members, a) and contains(sel.members, b)) return true;
    }
    for (bundles.fused) |union_members| {
        if (contains(union_members, a) and contains(union_members, b)) return true;
    }
    return false;
}

fn contains(edges: []const pb.EdgeId, edge: pb.EdgeId) bool {
    for (edges) |item| if (item == edge) return true;
    return false;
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
            cursor.x += if (point.x > cursor.x) 1 else -1;
            try path.append(a, cursor);
        }
        while (cursor.y != point.y) {
            cursor.y += if (point.y > cursor.y) 1 else -1;
            try path.append(a, cursor);
        }
    }
    for (path.items, 0..) |cell, i| {
        var pass: Pass = .{};
        if (i > 0) pass.arms.toward(cell, path.items[i - 1]);
        if (i + 1 < path.items.len) pass.arms.toward(cell, path.items[i + 1]);
        if (i == 0 or i + 1 == path.items.len) {
            pass.bend = true;
            if (pass.arms.north or pass.arms.south) {
                pass.arms.north = true;
                pass.arms.south = true;
            }
            if (pass.arms.east or pass.arms.west) {
                pass.arms.east = true;
                pass.arms.west = true;
            }
        } else {
            const prev = path.items[i - 1];
            const next = path.items[i + 1];
            if (prev.y == cell.y and next.y == cell.y) {
                pass.horizontal = true;
            } else if (prev.x == cell.x and next.x == cell.x) {
                pass.vertical = true;
            } else {
                pass.bend = true;
            }
        }
        const slot = try out.getOrPut(a, cell);
        if (!slot.found_existing) slot.value_ptr.* = .{};
        slot.value_ptr.merge(pass);
    }
}

fn transversal(a: Pass, b: Pass) bool {
    if (a.bend or b.bend) return false;
    const a_horizontal = a.horizontal and !a.vertical;
    const a_vertical = a.vertical and !a.horizontal;
    const b_horizontal = b.horizontal and !b.vertical;
    const b_vertical = b.vertical and !b.horizontal;
    return (a_horizontal and b_vertical) or (a_vertical and b_horizontal);
}

fn arrowCell(edge: sk.EdgePath, cell: Cell) bool {
    return arrowPoint(edge.polyline, cell, edge.arrow_from != .none, edge.arrow_to != .none);
}

fn arrowPoint(points: []const sk.Point, cell: Cell, arrow_from: bool, arrow_to: bool) bool {
    if (points.len < 2) return false;
    if (arrow_from and cell.eql(points[0].toward(points[1]))) return true;
    return arrow_to and cell.eql(points[points.len - 1].toward(points[points.len - 2]));
}

