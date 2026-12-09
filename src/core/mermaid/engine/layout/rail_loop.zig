const std = @import("std");
const sg = @import("../sem_graph.zig");
const sketch = @import("../sketch.zig");
const sketch_clearance = @import("../sketch_clearance.zig");
const ledger = @import("../base/ledger.zig");
const rail_closure = @import("../base/rail_closure.zig");
const fan_mod = @import("fan.zig");
const fan_rail = @import("fan_rail.zig");
const gap_rows = @import("gap_rows.zig");
const node_geom = @import("node_geom.zig");
const port_plan = @import("port_plan.zig");
const route_clearance = @import("route_clearance.zig");
const rp = @import("routing_polyline.zig");
const sugiyama = @import("sugiyama.zig");

const Point = sketch.Point;
const Scene = route_clearance.Scene;
const max_cuts = 8;

const Edges = std.ArrayListUnmanaged(sketch.EdgePath);
const Polylines = std.ArrayListUnmanaged([]Point);

pub const Drawn = struct {
    rails: []fan_rail.Built,
    views: []const sketch.Rail,
    claimed: []const sg.EdgeId,
    edges: Edges,
    polylines: Polylines,
};

const Pending = struct { lane: u32, resolved: fan_rail.Resolved };
const Round = struct { rails: []fan_rail.Built, owners: []const usize, views: []const sketch.Rail };
const Refusal = struct { fan: usize, edge: sg.EdgeId };
const Ends = struct { start: Point, end: Point, jog: i32, lo: i32, hi: i32, on_rail: bool };

pub const Job = struct {
    a: std.mem.Allocator,
    graph: sg.SemGraph,
    lg: sugiyama.LayeredGraph,
    geom: []const node_geom.NodeGeom,
    placements: []const sketch.NodePlacement,
    fans: []const fan_mod.Fan = &.{},
    bundles: ledger.RealizedBundles = .{},
    ports: port_plan.Plan,
    rows: gap_rows.Ledger = .{},
    slots: []const sketch.Slot = &.{},
    cut_width: u32 = std.math.maxInt(u32),

    pub fn scene(j: Job, existing: []const sketch.EdgePath, rails: []const sketch.Rail) Scene {
        return .{ .a = j.a, .direction = j.graph.direction, .placements = j.placements, .existing = existing, .rails = rails, .ports = j.ports.edges, .bundles = j.bundles, .slots = j.slots, .unshared = !j.graph.sharing_by_place };
    }

    fn resolve(j: Job) error{OutOfMemory}![]Pending {
        var pending: std.ArrayListUnmanaged(Pending) = .empty;
        for (j.fans) |f| {
            const resolved = (try fan_rail.resolve(j.a, f, j.graph, j.placements, j.geom, j.bundles, j.ports)) orelse continue;
            const row = j.rows.rowOfFan(f.pivot_idx, f.direction, f.share_key) orelse 0;
            try pending.append(j.a, .{ .lane = @intCast(@max(row, 0)), .resolved = resolved });
        }
        return pending.toOwnedSlice(j.a);
    }

    fn build(j: Job, pending: []const Pending) error{OutOfMemory}!Round {
        var rails: std.ArrayListUnmanaged(fan_rail.Built) = .empty;
        var owners: std.ArrayListUnmanaged(usize) = .empty;
        var views: std.ArrayListUnmanaged(sketch.Rail) = .empty;
        for (pending, 0..) |p, pi| {
            if (p.resolved.peers.len < 2) continue;
            const built = try fan_rail.build(j.a, p.resolved, p.lane);
            if (fan_rail.blocked(built, p.resolved.pivot.id, j.placements) or try j.scene(&.{}, &.{}).railReserved(built.rail)) continue;
            try rails.append(j.a, built);
            try owners.append(j.a, pi);
            try views.append(j.a, built.rail);
        }
        return .{ .rails = rails.items, .owners = owners.items, .views = views.items };
    }

    fn strokes(j: Job, round: Round, edges: *Edges, polylines: *Polylines, reserved_columns: []const i32) error{OutOfMemory}![]const Refusal {
        var refused: std.ArrayListUnmanaged(Refusal) = .empty;
        for (round.rails, round.owners) |built, owner| {
            const fan_in = isIn(built.rail.role);
            for (built.rail.taps) |tap| {
                if (!tap.continues or rail_closure.contains(j.bundles.discharged, tap.edge)) continue;
                if (fan_in and farTap(round.rails, tap.edge, false) != null) continue;
                const orig = j.graph.edgeById(tap.edge) orelse continue;
                const ep = j.ports.forEdge(orig.id) orelse continue;
                const ends = try j.strokeEnds(round.rails, tap, fan_in, orig, ep);
                const poly = (try memberStroke(j.scene(edges.items, round.views), orig, ends, reserved_columns)) orelse {
                    try refused.append(j.a, .{ .fan = owner, .edge = tap.edge });
                    if (ends.on_rail) for (round.rails, round.owners) |other, other_owner| if (isIn(other.rail.role)) {
                        for (other.rail.taps) |t| if (t.edge == tap.edge and t.continues) try refused.append(j.a, .{ .fan = other_owner, .edge = tap.edge });
                    };
                    continue;
                };
                const port_to = if (ends.on_rail) ep.target else rp.reconcileTerminalSide(poly, rp.findPlacement(j.placements, orig.to), ep.target);
                try edges.append(j.a, rp.path(orig, poly, ep.source, port_to, .member_stroke));
                try polylines.append(j.a, poly);
            }
        }
        return refused.items;
    }

    fn strokeEnds(j: Job, rails: []const fan_rail.Built, tap: sketch.Tap, fan_in: bool, orig: sg.Edge, ep: port_plan.EdgePorts) error{OutOfMemory}!Ends {
        var start = tap.at;
        var end = tap.at;
        var on_rail = false;
        var jog: i32 = undefined;
        if (!fan_in) {
            if (farTap(rails, tap.edge, true)) |far| {
                end = far.at;
                on_rail = true;
                jog = end.y - 2;
            } else {
                end = rp.findPlacement(j.placements, orig.to).portPoint(ep.target);
                jog = end.y - 3 - (j.rows.rowOfEdge(orig.id, .exit) orelse 0);
            }
        } else {
            start = rp.findPlacement(j.placements, orig.from).portPoint(ep.source);
            const virtuals = try j.lg.virtualsOf(j.a, orig.id);
            jog = if (virtuals.len == 0)
                start.y + 2
            else if (j.rows.rowOfEdge(orig.id, .entry)) |row|
                j.geom[virtuals[0]].y - 3 - row
            else
                j.geom[virtuals[0]].y - 1;
        }
        return .{ .start = start, .end = end, .jog = jog, .lo = if (fan_in and orig.arrow_from == .none) start.y + 1 else start.y + 2, .hi = end.y - 2, .on_rail = on_rail };
    }
};

pub fn run(j: Job, reserved_columns: []const i32) error{OutOfMemory}!Drawn {
    const pending = try j.resolve();
    alignLongColumns(pending);
    var cuts: usize = 0;
    while (true) : (cuts += 1) {
        const round = try j.build(pending);
        var edges: Edges = .empty;
        var polylines: Polylines = .empty;
        const refused = try j.strokes(round, &edges, &polylines, reserved_columns);
        if (refused.len != 0 and cuts < max_cuts) {
            for (refused) |r| {
                const resolved = &pending[r.fan].resolved;
                var kept: usize = 0;
                for (resolved.peers) |peer| if (peer.edge.id != r.edge) {
                    resolved.peers[kept] = peer;
                    kept += 1;
                };
                resolved.peers = resolved.peers[0..kept];
            }
            continue;
        }
        var claimed: std.ArrayListUnmanaged(sg.EdgeId) = .empty;
        for (round.rails) |built| {
            try polylines.append(j.a, built.stem);
            for (built.rail.taps) |tap| try claimed.append(j.a, tap.edge);
        }
        return .{ .rails = round.rails, .views = round.views, .claimed = claimed.items, .edges = edges, .polylines = polylines };
    }
}

fn memberStroke(sc: Scene, orig: sg.Edge, ends: Ends, reserved_columns: []const i32) error{OutOfMemory}!?[]Point {
    const start = ends.start;
    const end = ends.end;
    if (start.x == end.x) return strokeIfClear(sc, orig, &.{ start, end }, reserved_columns);
    if (ends.lo > ends.hi) return null;
    const preferred = @min(@max(ends.jog, ends.lo), ends.hi);
    var delta: i32 = 0;
    while (delta <= ends.hi - ends.lo) : (delta += 1) {
        for ([_]i32{ preferred - delta, preferred + delta }) |row| {
            if (row < ends.lo or row > ends.hi) continue;
            if (try strokeIfClear(sc, orig, &.{ start, .{ .x = start.x, .y = row }, .{ .x = end.x, .y = row }, end }, reserved_columns)) |poly| return poly;
        }
    }
    if (ends.hi - ends.lo < 2) return null;
    const corridor = sketch_clearance.clearLine(false, end.x, ends.lo, ends.hi, sc.placements, orig.from, orig.to, .{ .margin = true });
    if (corridor == start.x or corridor == end.x) return null;
    return strokeIfClear(sc, orig, &.{ start, .{ .x = start.x, .y = ends.lo }, .{ .x = corridor, .y = ends.lo }, .{ .x = corridor, .y = ends.hi }, .{ .x = end.x, .y = ends.hi }, end }, reserved_columns);
}

fn strokeIfClear(sc: Scene, orig: sg.Edge, shape: []const Point, reserved: []const i32) error{OutOfMemory}!?[]Point {
    const poly = try sc.a.dupe(Point, shape);
    var legs = sketch.geom.runs(poly);
    while (legs.next()) |leg| {
        if (leg[0].x == leg[1].x and leg[0].y != leg[1].y and std.mem.indexOfScalar(i32, reserved, leg[0].x) != null) return null;
    }
    const inner = try sc.a.dupe(Point, poly);
    defer sc.a.free(inner);
    inner[0].y += 1;
    inner[inner.len - 1].y -= 1;
    const who: route_clearance.Run = .{ .edge = orig.id, .from = orig.from, .to = orig.to };
    return if (!try sc.blocked(who, inner) and try sc.clears(who, inner)) poly else null;
}

fn alignLongColumns(pending: []Pending) void {
    for (pending) |p| {
        if (p.resolved.direction != .out) continue;
        for (p.resolved.peers) |peer| {
            if (!peer.long) continue;
            for (pending) |q| {
                if (q.resolved.direction != .in) continue;
                for (q.resolved.peers) |*other| if (other.long and other.edge.id == peer.edge.id) {
                    other.column = peer.column;
                };
            }
        }
    }
}

fn isIn(role: sketch.EdgeRole) bool {
    return role == .fan_in_dropper or role == .fan_in_rail;
}

fn farTap(rails: []const fan_rail.Built, edge: sg.EdgeId, want_in: bool) ?sketch.Tap {
    for (rails) |built| {
        if (isIn(built.rail.role) != want_in) continue;
        for (built.rail.taps) |tap| if (tap.edge == edge and tap.continues) return tap;
    }
    return null;
}
