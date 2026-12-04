const std = @import("std");
const sg = @import("../sem_graph.zig");
const sketch = @import("../sketch.zig");
const sugiyama = @import("sugiyama.zig");
const back_edges = @import("back_edges.zig");
const fan_mod = @import("fan.zig");
const fan_provenance = @import("fan_provenance.zig");
const rail_loop = @import("rail_loop.zig");
const fan_polyline = @import("fan_polyline.zig");
const fan_rail = @import("fan_rail.zig");
const gap_rows = @import("gap_rows.zig");
const self_loops = @import("routing_self_loops.zig");
const rp = @import("routing_polyline.zig");
const rt = @import("routing_terminal.zig");
const node_geom = @import("node_geom.zig");
const ledger = @import("../base/ledger.zig");
const rail_star = @import("../base/rail_star.zig");
const bundle_mod = @import("../base/bundle.zig");
const rail_closure = @import("../base/rail_closure.zig");
const port_plan = @import("port_plan.zig");
const route_clearance = @import("route_clearance.zig");
const route_detour = @import("route_detour.zig");
const slots_mod = @import("slots.zig");

pub const findGraphEdge = rt.findGraphEdge;
pub const findPlacement = rt.findPlacement;
pub const isReversed = rt.isReversed;
pub const mapArrow = rt.mapArrow;
const collectVirtuals = rt.collectVirtuals;

pub const NodeGeom = node_geom.NodeGeom;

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

pub fn accepts(
    a: std.mem.Allocator,
    edge: sg.Edge,
    poly: []const sketch.Point,
    straight: rp.Straight,
    existing: []const sketch.EdgePath,
    bar_views: []const sketch.Rail,
    placements: []const sketch.NodePlacement,
    edge_ports: []const port_plan.EdgePorts,
    bundles: ledger.RealizedBundles,
    slots: []const sketch.Slot,
) error{OutOfMemory}!bool {
    return rt.terminalsStraight(poly, straight) and slots_mod.kept(slots, edge.answersAs(), poly) and
        try route_clearance.polylineClears(a, edge.id, poly, existing, bar_views, placements, edge_ports, bundles, edge.from, edge.to);
}

pub fn detour(
    a: std.mem.Allocator,
    direction: sg.Direction,
    edge: sg.Edge,
    from_p: sketch.NodePlacement,
    to_p: sketch.NodePlacement,
    ep: port_plan.EdgePorts,
    straight: rp.Straight,
    existing: []const sketch.EdgePath,
    bar_views: []const sketch.Rail,
    placements: []const sketch.NodePlacement,
    edge_ports: []const port_plan.EdgePorts,
    bundles: ledger.RealizedBundles,
    slots: []const sketch.Slot,
) error{OutOfMemory}!?[]sketch.Point {
    const limit = route_detour.detourLimit(existing.len);
    var distance: u32 = 0;
    while (distance <= limit) : (distance += 1) {
        var source_extra: u32 = 0;
        while (source_extra <= route_detour.ROW_REACH) : (source_extra += 1) {
            var target_extra: u32 = 0;
            while (target_extra <= route_detour.ROW_REACH) : (target_extra += 1) {
                const rows: route_detour.Rows = .{ .source_extra = source_extra, .target_extra = target_extra };
                const poly = (try route_detour.outsideDetour(a, direction, from_p, to_p, ep.source, ep.target, placements, distance, straight, rows)) orelse continue;
                if (try accepts(a, edge, poly, straight, existing, bar_views, placements, edge_ports, bundles, slots)) return poly;
            }
        }
    }
    return null;
}

pub fn selfLoop(
    a: std.mem.Allocator,
    direction: sg.Direction,
    edge: sg.Edge,
    node_p: sketch.NodePlacement,
    ep: port_plan.EdgePorts,
    existing: []const sketch.EdgePath,
    bar_views: []const sketch.Rail,
    placements: []const sketch.NodePlacement,
    edge_ports: []const port_plan.EdgePorts,
    bundles: ledger.RealizedBundles,
    unshared: bool,
    slots: []const sketch.Slot,
) error{OutOfMemory}!self_loops.SelfLoop {
    const growth = self_loops.growthFor(slots, edge.answersAs() orelse sg.SENTINEL, node_p);
    if (try selfLoopGrown(a, direction, edge, node_p, ep, existing, bar_views, placements, edge_ports, bundles, unshared, slots, growth)) |sl| return sl;
    return selfLoopUsual(a, direction, edge, node_p, ep, existing, bar_views, placements, edge_ports, bundles, unshared, slots);
}

fn selfLoopUsual(
    a: std.mem.Allocator,
    direction: sg.Direction,
    edge: sg.Edge,
    node_p: sketch.NodePlacement,
    ep: port_plan.EdgePorts,
    existing: []const sketch.EdgePath,
    bar_views: []const sketch.Rail,
    placements: []const sketch.NodePlacement,
    edge_ports: []const port_plan.EdgePorts,
    bundles: ledger.RealizedBundles,
    unshared: bool,
    slots: []const sketch.Slot,
) error{OutOfMemory}!self_loops.SelfLoop {
    if (try selfLoopGrown(a, direction, edge, node_p, ep, existing, bar_views, placements, edge_ports, bundles, unshared, slots, .{})) |sl| return sl;
    if (slots.len != 0) if (try selfLoopGrown(a, direction, edge, node_p, ep, existing, bar_views, placements, edge_ports, bundles, unshared, &.{}, .{})) |sl| return sl;
    return .{ .polyline = try unrouted(a), .port_from = ep.source, .port_to = ep.target };
}

/// The loop grown for its own end labels, or null when no grown loop fits without passing round another box.
pub fn labelledSelfLoop(
    a: std.mem.Allocator,
    direction: sg.Direction,
    edge: sg.Edge,
    node_p: sketch.NodePlacement,
    ep: port_plan.EdgePorts,
    existing: []const sketch.EdgePath,
    bar_views: []const sketch.Rail,
    placements: []const sketch.NodePlacement,
    edge_ports: []const port_plan.EdgePorts,
    bundles: ledger.RealizedBundles,
    unshared: bool,
    slots: []const sketch.Slot,
) error{OutOfMemory}!?self_loops.SelfLoop {
    const growth = self_loops.growthFor(slots, edge.answersAs() orelse sg.SENTINEL, node_p);
    return selfLoopGrown(a, direction, edge, node_p, ep, existing, bar_views, placements, edge_ports, bundles, unshared, slots, growth);
}

fn selfLoopGrown(
    a: std.mem.Allocator,
    direction: sg.Direction,
    edge: sg.Edge,
    node_p: sketch.NodePlacement,
    ep: port_plan.EdgePorts,
    existing: []const sketch.EdgePath,
    bar_views: []const sketch.Rail,
    placements: []const sketch.NodePlacement,
    edge_ports: []const port_plan.EdgePorts,
    bundles: ledger.RealizedBundles,
    unshared: bool,
    slots: []const sketch.Slot,
    growth: self_loops.Growth,
) error{OutOfMemory}!?self_loops.SelfLoop {
    const straight = rp.Straight.forEdge(edge);
    var step: u32 = 0;
    while (try self_loops.loopCandidate(a, direction, node_p, ep.source, ep.target, step, unshared, growth)) |cand| : (step += 1) {
        if (route_clearance.touchesForeignNode(cand.polyline, placements, edge.from, edge.to)) continue;
        if (unshared and route_clearance.loopTouchesForeignNode(cand.polyline, placements, edge.from)) continue;
        if (self_loops.grows(growth) and self_loops.passesRound(cand.polyline, placements, edge.from)) continue;
        if (try accepts(a, edge, cand.polyline, straight, existing, bar_views, placements, edge_ports, bundles, slots)) return cand;
    }
    return null;
}

pub fn unrouted(a: std.mem.Allocator) error{OutOfMemory}![]sketch.Point {
    return a.alloc(sketch.Point, 0);
}

pub fn growBaseApproach(
    a: std.mem.Allocator,
    poly: []sketch.Point,
    placements: []const sketch.NodePlacement,
    edge: sg.Edge,
    existing: []const sketch.EdgePath,
    bar_views: []const sketch.Rail,
    edge_ports: []const port_plan.EdgePorts,
    bundles: ledger.RealizedBundles,
    slots: []const sketch.Slot,
) error{OutOfMemory}![]sketch.Point {
    const grown = try rt.satisfyApproach(a, poly, placements);
    if (grown.ptr == poly.ptr) return poly;
    if (try accepts(a, edge, grown, rp.Straight.forEdge(edge), existing, bar_views, placements, edge_ports, bundles, slots))
        return grown;
    return poly;
}

pub const EdgesResult = struct {
    edges: []sketch.EdgePath,
    polylines: [][]sketch.Point,
    rails: []fan_rail.Built,
    bundles: []const bundle_mod.Bundle,
    claims: []const rail_star.RailClaim,
};

/// In a graph with no sharing by place, a stroke left unrouted is routed again ahead of the others,
/// and that order is kept when it leaves fewer strokes unrouted.
pub fn buildEdgesWithPlan(
    a: std.mem.Allocator,
    graph: sg.SemGraph,
    lg: sugiyama.LayeredGraph,
    geom: []const NodeGeom,
    placements: []const sketch.NodePlacement,
    fans: []const fan_mod.Fan,
    bundles: ledger.RealizedBundles,
    allocated_ports: port_plan.Plan,
    rows: gap_rows.Ledger,
    slots: []const sketch.Slot,
    cut_width: ?u32,
) error{OutOfMemory}!EdgesResult {
    const first = try buildEdgesOrdered(a, graph, lg, geom, placements, fans, bundles, allocated_ports, rows, &.{}, slots, cut_width);
    if (graph.sharing_by_place) return first;
    var stuck: std.ArrayListUnmanaged(sg.EdgeId) = .empty;
    for (first.edges) |e| if (!e.routed()) try stuck.append(a, e.id);
    if (stuck.items.len == 0) return first;
    const again = try buildEdgesOrdered(a, graph, lg, geom, placements, fans, bundles, allocated_ports, rows, stuck.items, slots, cut_width);
    var left: usize = 0;
    for (again.edges) |e| left += @intFromBool(!e.routed());
    return if (left < stuck.items.len) again else first;
}

fn buildEdgesOrdered(
    a: std.mem.Allocator,
    graph: sg.SemGraph,
    lg: sugiyama.LayeredGraph,
    geom: []const NodeGeom,
    placements: []const sketch.NodePlacement,
    fans: []const fan_mod.Fan,
    bundles: ledger.RealizedBundles,
    allocated_ports: port_plan.Plan,
    rows: gap_rows.Ledger,
    ahead: []const sg.EdgeId,
    slots: []const sketch.Slot,
    cut_width: ?u32,
) error{OutOfMemory}!EdgesResult {
    const rail_alloc = try back_edges.allocateBackEdgeRails(a, graph, lg, geom, placements);
    defer a.free(rail_alloc);

    const back_ports = try back_edges.spreadPorts(a, graph.direction, graph, lg, placements, rail_alloc);
    const reserved = try a.alloc(i32, rail_alloc.len);
    for (rail_alloc, reserved) |r, *x| x.* = r.rail_pos;
    const drawn = try rail_loop.run(a, graph, lg, geom, placements, fans, bundles, allocated_ports, rows, reserved);
    var out = drawn.edges;
    var polys = drawn.polylines;
    const bar_views = drawn.views;

    var routing_edges: std.ArrayListUnmanaged(sg.Edge) = .empty;
    if (bundles.memberships.len == 0) {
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
        const proxy = rows.isProxy(orig.id);
        if (rail_closure.contains(bundles.discharged, orig.id)) continue;
        if (std.mem.indexOfScalar(sg.EdgeId, drawn.claimed, orig.id) != null) continue;
        if (orig.from != orig.to) {
            if (fan_mod.lookup(fans, orig.id)) |hit| if (!hit.peer.long) {
                const ep = allocated_ports.forEdge(orig.id) orelse unreachable;
                const src_p = findPlacement(placements, orig.from);
                const dst_p = findPlacement(placements, orig.to);
                const pivot_p = if (hit.fan.direction == .out) src_p else dst_p;
                const peer_p = if (hit.fan.direction == .out) dst_p else src_p;
                const planned = rows.laneOfEdge(orig.id, .exit);
                var ladder = LaneLadder{ .planned = planned, .lane = planned };
                const dodge_y: ?i32 = if (hit.fan.direction == .out) dodgeRow(rows, lg, geom, orig) else null;
                const source_x = src_p.rect.x + @as(i32, @intCast(ep.source.offset));
                const target_x = dst_p.rect.x + @as(i32, @intCast(ep.target.offset));
                const routed_role: fan_mod.ChildRole = if (hit.peer.role == .center and source_x != target_x) .middle else hit.peer.role;
                var poly: []sketch.Point = undefined;
                var routed_fan = hit.fan.*;
                routed_fan.labeled = orig.labelText() != null or (orig.arrow_to != .none and slots_mod.at(slots, orig.answersAs() orelse sg.SENTINEL, orig.to));
                const end_host = slots_mod.lastHostAt(slots, orig.answersAs() orelse sg.SENTINEL, orig.to);
                if (orig.labelText() != null) {
                    routed_fan.end_rise = end_host;
                } else if (routed_fan.labeled) {
                    routed_fan.end_only = true;
                    routed_fan.end_rise = end_host -| 1;
                }
                const straight = rp.Straight.forEdge(orig);
                var keep = slots;
                attempt: while (true) {
                    ladder = .{ .planned = planned, .lane = planned };
                    while (true) {
                        const lane = ladder.lane;
                        poly = try fan_polyline.buildPolylineAt(a, graph.direction, routed_fan, pivot_p, peer_p, ep.source, ep.target, routed_role, lane, dodge_y, placements, straight);
                        if (proxy or try accepts(a, orig, poly, straight, out.items, bar_views, placements, allocated_ports.edges, bundles, keep)) break;
                        if (ladder.next()) continue;
                        poly = if (orig.kind == .invisible)
                            try route_detour.clearInvisiblePath(a, orig.id, src_p, dst_p, ep.source, ep.target, placements, out.items, bundles)
                        else
                            (try detour(a, graph.direction, orig, src_p, dst_p, ep, straight, out.items, bar_views, placements, allocated_ports.edges, bundles, keep)) orelse try unrouted(a);
                        break;
                    }
                    if (poly.len == 0) if (try slots_mod.relaxed(a, slots, keep, orig.answersAs())) |next| {
                        keep = next;
                        continue :attempt;
                    };
                    break;
                }
                const role: sketch.EdgeRole = if (hit.fan.direction == .out)
                    .fan_out_dropper
                else
                    .fan_in_dropper;
                try out.append(a, .{
                    .id = orig.id,
                    .from = orig.from,
                    .to = orig.to,
                    .polyline = poly,
                    .port_from = ep.source,
                    .port_to = ep.target,
                    .arrow_from = mapArrow(orig.arrow_from),
                    .arrow_to = mapArrow(orig.arrow_to),
                    .label = orig.label,
                    .kind = orig.kind,
                    .role = role,
                    .origin = orig.answersAs() orelse sg.SENTINEL,
                });
                try polys.append(a, poly);
                continue;
            };
        }
        if (orig.from == orig.to) {
            const node_p = findPlacement(placements, orig.from);
            const ep = allocated_ports.forEdge(orig.id) orelse unreachable;
            var labelled = slots_mod.of(slots, orig.answersAs() orelse sg.SENTINEL);
            var loop: self_loops.SelfLoop = undefined;
            if (labelled) {
                loop = try labelledSelfLoop(a, graph.direction, orig, node_p, ep, out.items, bar_views, placements, allocated_ports.edges, bundles, !graph.sharing_by_place, slots) orelse
                    try selfLoopUsual(a, graph.direction, orig, node_p, ep, out.items, bar_views, placements, allocated_ports.edges, bundles, !graph.sharing_by_place, &.{});
                if (cut_width) |w| labelled = !self_loops.pastWidth(loop.polyline, self_loops.topRow(placements), w);
            }
            if (!labelled) loop = if (bundles.memberships.len == 0)
                try self_loops.selfLoop(a, graph.direction, node_p, placements)
            else
                try selfLoopUsual(a, graph.direction, orig, node_p, ep, out.items, bar_views, placements, allocated_ports.edges, bundles, !graph.sharing_by_place, slots);
            const flipped = if (!labelled and loop.polyline.len > 0 and back_edges.selfLoopFlips(graph, lg, orig.from)) try self_loops.mirrored(a, graph.direction, node_p, loop) else loop;
            const sl = if (!graph.sharing_by_place and route_clearance.loopTouchesForeignNode(flipped.polyline, placements, orig.from)) loop else flipped;
            try out.append(a, .{
                .id = orig.id,
                .from = orig.from,
                .to = orig.to,
                .polyline = sl.polyline,
                .port_from = sl.port_from,
                .port_to = sl.port_to,
                .arrow_from = mapArrow(orig.arrow_from),
                .arrow_to = mapArrow(orig.arrow_to),
                .label = orig.label,
                .kind = orig.kind,
                .role = .self_loop,
                .origin = orig.answersAs() orelse sg.SENTINEL,
            });
            try polys.append(a, sl.polyline);
            continue;
        }

        const reversed = isReversed(lg, orig.id);

        if (reversed) {
            const rail = back_edges.findRail(rail_alloc, orig.id);
            const src_p = findPlacement(placements, orig.from);
            const dst_p = findPlacement(placements, orig.to);
            const ep = allocated_ports.forEdge(orig.id) orelse unreachable;
            const guarded = try route_clearance.withDecoratedTerminalBoxes(a, orig.id, placements, allocated_ports.edges, bundles);
            const upper = back_edges.isUpper(lg, orig.id);
            const spread = back_edges.endPortsOf(back_ports, orig.id).?;
            const port_from = if (bundles.memberships.len == 0) spread.from else ep.source;
            const port_to = if (bundles.memberships.len == 0) spread.to else ep.target;
            const poly = try back_edges.backEdgePolylineAt(a, graph.direction, src_p, dst_p, port_from, port_to, rail, guarded, upper, if (graph.sharing_by_place) .shared else if (orig.arrow_from != .none) .decorated_from else .plain);
            if (graph.sharing_by_place or !sg.arrowFree(orig)) _ = rp.ensureBaseStub(poly, placements, orig.from, orig.to);
            try out.append(a, .{
                .id = orig.id,
                .from = orig.from,
                .to = orig.to,
                .polyline = poly,
                .port_from = port_from,
                .port_to = port_to,
                .arrow_from = mapArrow(orig.arrow_from),
                .arrow_to = mapArrow(orig.arrow_to),
                .label = orig.label,
                .kind = orig.kind,
                .role = .back_edge,
                .origin = orig.answersAs() orelse sg.SENTINEL,
            });
            try polys.append(a, poly);
            continue;
        }

        const eff_from: sg.NodeId = if (reversed) orig.to else orig.from;
        const eff_to: sg.NodeId = if (reversed) orig.from else orig.to;

        const eff_from_p = findPlacement(placements, eff_from);
        const eff_to_p = findPlacement(placements, eff_to);

        const virtuals = try collectVirtuals(a, lg, orig.id);
        defer a.free(virtuals);

        const eff_dir: sg.Direction = graph.direction;

        const ep = allocated_ports.forEdge(orig.id) orelse unreachable;
        const eff_port_from = ep.source;
        const eff_port_to = ep.target;

        const lanes: rp.Lanes = .{ .entry = rows.laneOfEdge(orig.id, .entry), .exit = rows.laneOfEdge(orig.id, .exit) + treeWall(graph, lg, placements, bundles, orig, eff_to_p, eff_port_to.side) };
        const straight = rp.Straight.forEdge(orig);
        var poly: []sketch.Point = undefined;
        var keep = slots;
        attempt: while (true) {
            var ladder = LaneLadder{ .planned = lanes.exit, .lane = lanes.exit };
            while (true) {
                const lane = ladder.lane;
                poly = try rp.routePolyline(a, eff_dir, eff_from_p, eff_to_p, eff_port_from, eff_port_to, virtuals, geom, placements, 0, 0, .{ .entry = lanes.entry, .exit = lane }, straight);
                if (proxy) break;
                if (try route_clearance.conflictsRailArrows(a, poly, bar_views, orig.from, orig.to))
                    poly = try route_detour.shiftInteriorRun(a, poly, eff_dir, 2 * ((lane -| lanes.exit) + 1));
                if (try accepts(a, orig, poly, straight, out.items, bar_views, placements, allocated_ports.edges, bundles, keep)) break;
                if (ladder.next()) continue;
                poly = if (orig.kind == .invisible)
                    try route_detour.clearInvisiblePath(a, orig.id, eff_from_p, eff_to_p, ep.source, ep.target, placements, out.items, bundles)
                else
                    (try detour(a, eff_dir, orig, eff_from_p, eff_to_p, ep, straight, out.items, bar_views, placements, allocated_ports.edges, bundles, keep)) orelse try unrouted(a);
                break;
            }
            if (poly.len == 0) if (try slots_mod.relaxed(a, slots, keep, orig.answersAs())) |next| {
                keep = next;
                continue :attempt;
            };
            break;
        }

        const port_from = eff_port_from;
        const port_to = rp.reconcileTerminalSide(poly, eff_to_p, eff_port_to);
        if (poly.len != 0 and !rp.ensureBaseStub(poly, placements, orig.from, orig.to))
            poly = try growBaseApproach(a, poly, placements, orig, out.items, bar_views, allocated_ports.edges, bundles, keep);

        try out.append(a, .{
            .id = orig.id,
            .from = orig.from,
            .to = orig.to,
            .polyline = poly,
            .port_from = port_from,
            .port_to = port_to,
            .arrow_from = mapArrow(orig.arrow_from),
            .arrow_to = mapArrow(orig.arrow_to),
            .label = orig.label,
            .kind = orig.kind,
            .role = .forward,
            .origin = orig.answersAs() orelse sg.SENTINEL,
        });
        try polys.append(a, poly);
    }
    const rail_claims = try fan_provenance.build(a, graph, placements, fans, bundles, out.items, bar_views);
    return .{
        .edges = try out.toOwnedSlice(a),
        .polylines = try polys.toOwnedSlice(a),
        .rails = drawn.rails,
        .bundles = try fan_mod.coSets(a, fans),
        .claims = rail_claims,
    };
}

/// How far a tree member's target box stands back from its layer's wall on the arriving side, so
/// every member of one tree turns on one trunk line.
fn treeWall(graph: sg.SemGraph, lg: sugiyama.LayeredGraph, placements: []const sketch.NodePlacement, bundles: ledger.RealizedBundles, edge: sg.Edge, to_p: sketch.NodePlacement, side: sketch.Dir4) u32 {
    if (!graph.one_rail_line or !selectedAnywhere(bundles, edge.id)) return 0;
    const ti = lg.real_index.get(edge.to) orelse return 0;
    for (lg.layers) |layer| {
        if (std.mem.indexOfScalar(u32, layer, ti) == null) continue;
        var back: i32 = 0;
        for (layer) |ni| switch (lg.nodes[ni]) {
            .real => |id| {
                const r = findPlacement(placements, id).rect;
                const t = to_p.rect;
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

fn selectedAnywhere(bundles: ledger.RealizedBundles, edge: sg.EdgeId) bool {
    for (bundles.selected_bundles) |sel| if (ledger.containsEdge(sel.members, edge)) return true;
    return false;
}

fn dodgeRow(rows: gap_rows.Ledger, lg: sugiyama.LayeredGraph, geom: []const NodeGeom, edge: sg.Edge) ?i32 {
    const c = rows.claimOfEdge(edge.id, .entry) orelse return null;
    const real: u32 = @intCast(rows.gaps.len - rows.sub_gaps.len);
    const layer: u32 = if (c.gap < real) c.gap + 1 else rows.sub_gaps[c.gap - real].layer;
    if (layer >= lg.layers.len) return null;
    var wall: i32 = std.math.maxInt(i32);
    for (lg.layers[layer]) |i| wall = @min(wall, geom[i].y);
    if (c.gap >= real) wall += rows.sub_gaps[c.gap - real].top;
    return wall - 3 - c.row;
}

pub fn buildEdges(
    a: std.mem.Allocator,
    graph: sg.SemGraph,
    lg: sugiyama.LayeredGraph,
    geom: []const NodeGeom,
    placements: []const sketch.NodePlacement,
    fans: []const fan_mod.Fan,
    rows: gap_rows.Ledger,
    plan: port_plan.Plan,
    slots: []const sketch.Slot,
    cut_width: ?u32,
) error{OutOfMemory}!EdgesResult {
    return buildEdgesWithPlan(a, graph, lg, geom, placements, fans, .{}, plan, rows, slots, cut_width);
}

test {
    _ = @import("routing_test.zig");
}

