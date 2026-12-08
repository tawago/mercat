const std = @import("std");
const sg = @import("../sem_graph.zig");
const sketch = @import("../sketch.zig");
const back_edges = @import("back_edges.zig");
const fan_mod = @import("fan.zig");
const fan_provenance = @import("fan_provenance.zig");
const rail_loop = @import("rail_loop.zig");
const fan_rail = @import("fan_rail.zig");
const self_loops = @import("routing_self_loops.zig");
const rp = @import("routing_polyline.zig");
const ledger = @import("../base/ledger.zig");
const rail_star = @import("../base/rail_star.zig");
const bundle_mod = @import("../base/bundle.zig");
const rail_closure = @import("../base/rail_closure.zig");
const port_plan = @import("port_plan.zig");
const route_clearance = @import("route_clearance.zig");
const slots_mod = @import("slots.zig");

const Point = sketch.Point;
const Scene = route_clearance.Scene;
pub const Job = rail_loop.Job;

pub const LaneLadder = struct {
    planned: u32,
    lane: u32,
    descending: bool = false,

    pub fn next(self: *LaneLadder) bool {
        if (!self.descending) {
            if (self.lane < 16) {
                self.lane += 1;
                return true;
            }
            if (self.planned == 0) return false;
            self.descending = true;
            self.lane = self.planned - 1;
            return true;
        }
        if (self.lane == 0) return false;
        self.lane -= 1;
        return true;
    }
};

pub fn accepts(sc: Scene, edge: sg.Edge, poly: []const Point) error{OutOfMemory}!bool {
    return rp.terminalsStraight(poly, rp.Straight.forEdge(edge)) and slots_mod.kept(sc.slots, edge.answersAs(), poly) and
        try sc.clears(.{ .edge = edge.id, .from = edge.from, .to = edge.to }, poly);
}

pub fn detour(sc: Scene, edge: sg.Edge, from_p: sketch.NodePlacement, to_p: sketch.NodePlacement, ep: port_plan.EdgePorts) error{OutOfMemory}!?[]Point {
    for (0..rp.detourLimit(sc.existing.len) + 1) |distance| for (0..rp.ROW_REACH + 1) |source_extra| for (0..rp.ROW_REACH + 1) |target_extra| {
        const rows: rp.Rows = .{ .source_extra = @intCast(source_extra), .target_extra = @intCast(target_extra) };
        const poly = (try rp.outsideDetour(sc.a, sc.direction, from_p, to_p, ep.source, ep.target, sc.placements, @intCast(distance), rp.Straight.forEdge(edge), rows)) orelse continue;
        if (try accepts(sc, edge, poly)) return poly;
    };
    return null;
}

pub fn selfLoopUsual(sc: Scene, edge: sg.Edge, node_p: sketch.NodePlacement, ep: port_plan.EdgePorts) error{OutOfMemory}!self_loops.SelfLoop {
    if (try selfLoopGrown(sc, edge, node_p, ep, .{})) |sl| return sl;
    var bare = sc;
    bare.slots = &.{};
    if (sc.slots.len != 0) if (try selfLoopGrown(bare, edge, node_p, ep, .{})) |sl| return sl;
    return .{ .polyline = &.{}, .port_from = ep.source, .port_to = ep.target };
}

fn selfLoopGrown(sc: Scene, edge: sg.Edge, node_p: sketch.NodePlacement, ep: port_plan.EdgePorts, growth: self_loops.Growth) error{OutOfMemory}!?self_loops.SelfLoop {
    var step: u32 = 0;
    while (try self_loops.loopCandidate(sc.a, sc.direction, node_p, ep.source, ep.target, step, sc.unshared, growth)) |cand| : (step += 1) {
        if (route_clearance.touchesForeignNode(cand.polyline, sc.placements, edge.from, edge.to)) continue;
        if (sc.unshared and route_clearance.legTouchesForeignNode(cand.polyline, sc.placements, edge.from, edge.from)) continue;
        if (growth.any() and self_loops.passesRound(cand.polyline, sc.placements, edge.from)) continue;
        if (try accepts(sc, edge, cand.polyline)) return cand;
    }
    return null;
}

pub fn growBaseApproach(sc: Scene, edge: sg.Edge, poly: []Point) error{OutOfMemory}![]Point {
    const grown = try rp.satisfyApproach(sc.a, poly, sc.placements);
    return if (grown.ptr != poly.ptr and try accepts(sc, edge, grown)) grown else poly;
}

pub const EdgesResult = struct {
    edges: []sketch.EdgePath,
    polylines: [][]Point,
    rails: []fan_rail.Built,
    bundles: []const bundle_mod.Bundle,
    claims: []const rail_star.RailClaim,
};

pub fn buildEdges(j: Job) error{OutOfMemory}!EdgesResult {
    const first = try buildEdgesOrdered(j, &.{});
    if (j.graph.sharing_by_place) return first;
    var stuck: std.ArrayListUnmanaged(sg.EdgeId) = .empty;
    for (first.edges) |e| if (!e.routed()) try stuck.append(j.a, e.id);
    if (stuck.items.len == 0) return first;
    const again = try buildEdgesOrdered(j, stuck.items);
    var left: usize = 0;
    for (again.edges) |e| left += @intFromBool(!e.routed());
    return if (left < stuck.items.len) again else first;
}

const Leg = struct {
    j: Job,
    edge: sg.Edge,
    from_p: sketch.NodePlacement,
    to_p: sketch.NodePlacement,
    ep: port_plan.EdgePorts,
    proxy: bool,
    keep: []const sketch.Slot,

    fn climb(leg: *Leg, existing: []const sketch.EdgePath, rails: []const sketch.Rail, planned: u32, shape: anytype) error{OutOfMemory}![]Point {
        const j = leg.j;
        while (true) {
            var sc = j.scene(existing, rails);
            sc.slots = leg.keep;
            var ladder = LaneLadder{ .planned = planned, .lane = planned };
            var poly: []Point = undefined;
            while (true) {
                poly = try shape.at(sc, ladder.lane);
                if (leg.proxy or try accepts(sc, leg.edge, poly)) break;
                if (ladder.next()) continue;
                poly = if (leg.edge.kind == .invisible)
                    try rp.clearInvisiblePath(sc, leg.edge.id, leg.from_p, leg.to_p, leg.ep.source, leg.ep.target)
                else
                    (try detour(sc, leg.edge, leg.from_p, leg.to_p, leg.ep)) orelse &.{};
                break;
            }
            if (poly.len == 0) if (try slots_mod.relaxed(j.a, j.slots, leg.keep, leg.edge.answersAs())) |next| {
                leg.keep = next;
                continue;
            };
            return poly;
        }
    }
};

const FanShape = struct {
    leg: *const Leg,
    fan: fan_mod.Fan,
    role: fan_mod.ChildRole,
    dodge_y: ?i32,

    fn at(s: FanShape, sc: Scene, lane: u32) error{OutOfMemory}![]Point {
        const out = s.fan.direction == .out;
        const l = s.leg;
        return rp.fanPolyline(sc.a, sc.direction, s.fan, if (out) l.from_p else l.to_p, if (out) l.to_p else l.from_p, l.ep.source, l.ep.target, s.role, lane, s.dodge_y, sc.placements, rp.Straight.forEdge(l.edge));
    }
};

const ForwardShape = struct {
    leg: *const Leg,
    virtuals: []const u32,
    lanes: rp.Lanes,

    fn at(s: ForwardShape, sc: Scene, lane: u32) error{OutOfMemory}![]Point {
        const l = s.leg;
        const poly = try rp.routePolyline(sc.a, sc.direction, l.from_p, l.to_p, l.ep.source, l.ep.target, s.virtuals, l.j.geom, sc.placements, .{ .entry = s.lanes.entry, .exit = lane }, rp.Straight.forEdge(l.edge));
        if (l.proxy or !try sc.railArrows(poly, l.edge.from, l.edge.to)) return poly;
        return rp.shiftInteriorRun(sc.a, poly, sc.direction, 2 * ((lane -| s.lanes.exit) + 1));
    }
};

fn buildEdgesOrdered(j: Job, ahead: []const sg.EdgeId) error{OutOfMemory}!EdgesResult {
    const a = j.a;
    const graph = j.graph;
    const placements = j.placements;
    const bundles = j.bundles;
    const rows = j.rows;
    const planless = bundles.memberships.len == 0;
    const rail_alloc = try back_edges.allocateBackEdgeRails(a, graph, j.lg, j.geom, placements);
    const back_ports = try back_edges.spreadPorts(a, graph.direction, graph, j.lg, placements, rail_alloc);
    const reserved = try a.alloc(i32, rail_alloc.len);
    for (rail_alloc, reserved) |r, *x| x.* = r.rail_pos;
    const drawn = try rail_loop.run(j, reserved);
    var out = drawn.edges;
    var polys = drawn.polylines;
    const bar_views = drawn.views;

    var routing_edges: std.ArrayListUnmanaged(sg.Edge) = .empty;
    if (planless) {
        for (graph.edges) |edge| if (!rows.isProxy(edge.id)) try routing_edges.append(a, edge);
    } else {
        for (graph.edges) |edge| if (edge.kind != .invisible and !rows.isProxy(edge.id) and !route_clearance.isIndependent(edge.id, bundles)) try routing_edges.append(a, edge);
        for (graph.edges) |edge| if (edge.kind != .invisible and !rows.isProxy(edge.id) and route_clearance.isIndependent(edge.id, bundles)) try routing_edges.append(a, edge);
        for (graph.edges) |edge| if (edge.kind == .invisible and !rows.isProxy(edge.id)) try routing_edges.append(a, edge);
    }
    for (graph.edges) |edge| if (rows.isProxy(edge.id)) try routing_edges.append(a, edge);
    var front: usize = 0;
    for (routing_edges.items, 0..) |edge, i| if (std.mem.indexOfScalar(sg.EdgeId, ahead, edge.id) != null) {
        std.mem.rotate(sg.Edge, routing_edges.items[front .. i + 1], i - front);
        front += 1;
    };
    for (routing_edges.items) |orig| {
        if (rail_closure.contains(bundles.discharged, orig.id)) continue;
        if (std.mem.indexOfScalar(sg.EdgeId, drawn.claimed, orig.id) != null) continue;
        const origin = orig.answersAs() orelse sg.SENTINEL;
        const ep = j.ports.forEdge(orig.id) orelse unreachable;
        const src_p = rp.findPlacement(placements, orig.from);
        const dst_p = rp.findPlacement(placements, orig.to);
        const sc = j.scene(out.items, bar_views);
        var leg: Leg = .{ .j = j, .edge = orig, .from_p = src_p, .to_p = dst_p, .ep = ep, .proxy = rows.isProxy(orig.id), .keep = j.slots };
        var poly: []Point = undefined;
        var port_from = ep.source;
        var port_to = ep.target;
        var role: sketch.EdgeRole = .forward;
        if (orig.from == orig.to) {
            var labelled = slots_mod.of(j.slots, origin);
            var loop: self_loops.SelfLoop = undefined;
            var bare = sc;
            bare.slots = &.{};
            if (labelled) {
                loop = try selfLoopGrown(sc, orig, src_p, ep, self_loops.growthFor(j.slots, origin, src_p)) orelse try selfLoopUsual(bare, orig, src_p, ep);
                labelled = !self_loops.cutByWidth(loop.polyline, self_loops.topRow(placements), j.cut_width + 1);
            }
            if (!labelled) loop = if (planless) try self_loops.selfLoop(a, graph.direction, src_p, placements) else try selfLoopUsual(sc, orig, src_p, ep);
            const flipped = if (!labelled and loop.polyline.len > 0 and back_edges.selfLoopFlips(graph, j.lg, orig.from)) try self_loops.mirrored(a, graph.direction, src_p, loop) else loop;
            const sl = if (sc.unshared and route_clearance.legTouchesForeignNode(flipped.polyline, placements, orig.from, orig.from)) loop else flipped;
            poly = sl.polyline;
            port_from = sl.port_from;
            port_to = sl.port_to;
            role = .self_loop;
        } else if (hitOf(j.fans, orig.id)) |hit| {
            const fan_out = hit.fan.direction == .out;
            const child: fan_mod.ChildRole = if (hit.peer.role == .center and src_p.rect.x + @as(i32, @intCast(ep.source.offset)) != dst_p.rect.x + @as(i32, @intCast(ep.target.offset))) .middle else hit.peer.role;
            var routed_fan = hit.fan.*;
            routed_fan.labeled = orig.labelText() != null or (orig.arrow_to != .none and slots_mod.at(j.slots, origin, orig.to));
            const end_host = slots_mod.lastHostAt(j.slots, origin, orig.to);
            if (orig.labelText() != null) {
                routed_fan.end_rise = end_host;
            } else if (routed_fan.labeled) {
                routed_fan.end_only = true;
                routed_fan.end_rise = end_host -| 1;
            }
            const shape: FanShape = .{ .leg = &leg, .fan = routed_fan, .role = child, .dodge_y = if (fan_out) dodgeRow(j, orig) else null };
            poly = try leg.climb(out.items, bar_views, rows.laneOfEdge(orig.id, .exit), shape);
            role = if (fan_out) .fan_out_dropper else .fan_in_dropper;
        } else if (j.lg.isReversed(orig.id)) {
            const spread = back_edges.endPortsOf(back_ports, orig.id).?;
            if (planless) port_from = spread.from;
            if (planless) port_to = spread.to;
            poly = try back_edges.backEdgePolylineAt(a, graph.direction, src_p, dst_p, port_from, port_to, back_edges.findRail(rail_alloc, orig.id), try sc.guarded(orig.id), back_edges.isUpper(j.lg, orig.id), if (graph.sharing_by_place) .shared else if (orig.arrow_from != .none) .decorated_from else .plain);
            if (graph.sharing_by_place or !sg.arrowFree(orig)) _ = rp.ensureBaseStub(poly, placements, orig.from, orig.to);
            role = .back_edge;
        } else {
            const lanes: rp.Lanes = .{ .entry = rows.laneOfEdge(orig.id, .entry), .exit = rows.laneOfEdge(orig.id, .exit) + treeWall(j, orig, dst_p, ep.target.side) };
            const shape: ForwardShape = .{ .leg = &leg, .virtuals = try j.lg.virtualsOf(a, orig.id), .lanes = lanes };
            poly = try leg.climb(out.items, bar_views, lanes.exit, shape);
            port_to = rp.reconcileTerminalSide(poly, dst_p, ep.target);
            if (poly.len != 0 and !rp.ensureBaseStub(poly, placements, orig.from, orig.to)) {
                var kept = sc;
                kept.slots = leg.keep;
                poly = try growBaseApproach(kept, orig, poly);
            }
        }
        try out.append(a, rp.path(orig, poly, port_from, port_to, role));
        try polys.append(a, poly);
    }
    return .{
        .edges = out.items,
        .polylines = polys.items,
        .rails = drawn.rails,
        .bundles = try fan_mod.coSets(a, j.fans),
        .claims = try fan_provenance.build(a, graph, placements, j.fans, bundles, out.items, bar_views),
    };
}

fn hitOf(fans: []const fan_mod.Fan, edge: sg.EdgeId) ?fan_mod.LookupHit {
    const hit = fan_mod.lookup(fans, edge) orelse return null;
    return if (hit.peer.long) null else hit;
}

fn treeWall(j: Job, edge: sg.Edge, to_p: sketch.NodePlacement, side: sketch.Dir4) u32 {
    if (!j.graph.one_rail_line) return 0;
    for (j.bundles.selected_bundles) |sel| {
        if (ledger.containsEdge(sel.members, edge.id)) break;
    } else return 0;
    const ti = j.lg.real_index.get(edge.to) orelse return 0;
    for (j.lg.layers) |layer| {
        if (std.mem.indexOfScalar(u32, layer, ti) == null) continue;
        var back: i32 = 0;
        const t = to_p.rect;
        for (layer) |ni| switch (j.lg.nodes[ni]) {
            .real => |id| {
                const r = rp.findPlacement(j.placements, id).rect;
                back = @max(back, switch (side) {
                    .east => r.right() - t.right(),
                    .west => t.x - r.x,
                    .south => r.bottom() - t.bottom(),
                    .north => t.y - r.y,
                });
            },
            .virtual => {},
        };
        return @intCast(back);
    }
    return 0;
}

fn dodgeRow(j: Job, edge: sg.Edge) ?i32 {
    const rows = j.rows;
    const c = rows.claimOfEdge(edge.id, .entry) orelse return null;
    const real: u32 = @intCast(rows.gaps.len - rows.sub_gaps.len);
    const layer: u32 = if (c.gap < real) c.gap + 1 else rows.sub_gaps[c.gap - real].layer;
    if (layer >= j.lg.layers.len) return null;
    var wall: i32 = std.math.maxInt(i32);
    for (j.lg.layers[layer]) |i| wall = @min(wall, j.geom[i].y);
    if (c.gap >= real) wall += rows.sub_gaps[c.gap - real].top;
    return wall - 3 - c.row;
}
