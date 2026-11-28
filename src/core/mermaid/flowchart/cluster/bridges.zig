const std = @import("std");
const prim = @import("prim");
const sketch = @import("../sketch.zig");
const sg = @import("../sem_graph.zig");
const clearance = @import("bridge_clearance.zig");
const scene = @import("bridge_scene.zig");
const corridors = @import("corridors.zig");
const requests = @import("bridge_requests.zig");
const bridge_rails = @import("bridge_rails.zig");
const types = @import("bridge_types.zig");
const private = @import("bridge_private.zig");
const maze = @import("bridge_maze.zig");

pub const Crossing = types.Crossing;
const Pending = types.Pending;
const Sides = types.Sides;

pub fn route(
    arena: std.mem.Allocator,
    crossings: []const Crossing,
    placements: []const sketch.NodePlacement,
    clusters: []const sketch.ClusterFrame,
    rails: []const sketch.Rail,
    edge_paths: []const sketch.EdgePath,
    dir: sketch.Direction,
    orig_to_merged: []const sketch.NodeId,
    build: prim.BridgeBuild,
) error{OutOfMemory}![]sketch.EdgePath {
    const obstacles = try sceneObstacles(arena, rails, edge_paths);
    const pends = try collect(arena, crossings, placements, clusters, dir, orig_to_merged);
    for (pends) |*p| p.resetJog();
    try requests.assignJogs(arena, pends, clusters, obstacles);
    try disciplineFaces(arena, pends, placements, clusters);
    slideOffArrowheads(pends, obstacles);
    try privatePorts(arena, pends, placements, clusters, obstacles, edge_paths);
    try requests.assignJogs(arena, pends, clusters, obstacles);
    if (try private.sortPorts(arena, pends, placements, placements, isElbow)) try requests.assignJogs(arena, pends, clusters, obstacles);

    if (build == .railed) {
        const full = try bridge_rails.withStaticRuns(arena, obstacles, edge_paths);
        try bridge_rails.overrideJogs(arena, pends, placements, clusters, full);
    }
    try private.orderJogs(arena, pends);
    const paths = try buildPaths(arena, pends, placements, clusters, try withPortStubs(arena, crossings, obstacles, edge_paths), build == .dodged);
    try maze.reroute(arena, pends, paths, .{ .placements = placements, .clusters = clusters, .rails = rails, .edge_paths = edge_paths });
    return paths;
}

/// For private crossings, the scene's ink plus the cells next to each port of the lines already drawn.
fn withPortStubs(arena: std.mem.Allocator, crossings: []const Crossing, obstacles: clearance.Obstacles, edge_paths: []const sketch.EdgePath) error{OutOfMemory}!clearance.Obstacles {
    for (crossings) |c| {
        if (!c.private) continue;
        var heads: std.ArrayListUnmanaged(Pt) = .empty;
        try heads.appendSlice(arena, obstacles.heads);
        for (edge_paths) |e| if (e.polyline.len >= 2) try heads.appendSlice(arena, &scene.portStubs(e.polyline));
        return .{ .heads = heads.items, .runs = obstacles.runs };
    }
    return obstacles;
}

fn collect(
    arena: std.mem.Allocator,
    crossings: []const Crossing,
    placements: []const sketch.NodePlacement,
    clusters: []const sketch.ClusterFrame,
    dir: sketch.Direction,
    orig_to_merged: []const sketch.NodeId,
) error{OutOfMemory}![]Pending {
    var pends: std.ArrayListUnmanaged(Pending) = .empty;
    for (crossings) |c| {
        if (c.from >= orig_to_merged.len or c.to >= orig_to_merged.len) continue;
        const gf = orig_to_merged[c.from];
        const gt = orig_to_merged[c.to];
        if (gf == sg.SENTINEL or gt == sg.SENTINEL) continue;
        const from_p = sketch.placementById(placements, gf) orelse continue;
        const to_p = sketch.placementById(placements, gt) orelse continue;

        const from_box = boxOf(clusters, from_p) orelse from_p.rect;
        const to_box = boxOf(clusters, to_p) orelse to_p.rect;
        const sides = relSides(from_box, to_box, dir);
        try pends.append(arena, .{
            .cross = c,
            .gf = gf,
            .gt = gt,
            .from_rect = from_p.rect,
            .to_rect = to_p.rect,
            .to_box = to_box,
            .sides = sides,
            .start = portPoint(from_p.rect, sides.exit),
            .end = portPoint(to_p.rect, sides.entry),
            .off_from = corridors.sideOffset(from_p.rect, sides.exit),
            .off_to = corridors.sideOffset(to_p.rect, sides.entry),
            .from_frame = corridors.drawnFrame(clusters, from_p),
            .to_frame = corridors.drawnFrame(clusters, to_p),
            .pref = null,
        });
    }
    return pends.toOwnedSlice(arena);
}

fn disciplineFaces(
    arena: std.mem.Allocator,
    pends: []Pending,
    placements: []const sketch.NodePlacement,
    clusters: []const sketch.ClusterFrame,
) error{OutOfMemory}!void {
    const pairs = try arena.alloc(corridors.Pair, pends.len);
    for (pends, pairs) |p, *q| {
        const exit_frame: ?sketch.ClusterId = if (scene.rerouted(p, placements)) null else p.from_frame;
        q.* = .{
            .from = .{ .node = p.gf, .rect = p.from_rect, .side = p.sides.exit, .frame = exit_frame },
            .to = .{ .node = p.gt, .rect = p.to_rect, .side = p.sides.entry, .frame = p.to_frame },
        };
    }
    for (pends, try corridors.discipline(arena, pairs, clusters, placements)) |*p, r| {
        corridors.slide(&p.start, p.sides.exit, r.from_coord);
        corridors.slide(&p.end, p.sides.entry, r.to_coord);
        p.off_from = r.from_off;
        p.off_to = r.to_off;
        p.resetJog();
    }
}

fn slideOffArrowheads(pends: []Pending, obstacles: clearance.Obstacles) void {
    for (pends, 0..) |*p, pi| {
        const shared_start = p.start;
        if (!slideOffHeads(&p.start, p.sides.exit, p.gf, p.from_rect, obstacles, pends, pi)) continue;
        p.off_from = corridors.portOffset(p.from_rect, p.sides.exit, faceCoord(p.start, p.sides.exit));
        p.resetJog();
        for (pends[pi + 1 ..]) |*q| {
            if (q.start.x != shared_start.x or q.start.y != shared_start.y) continue;
            q.start = p.start;
            q.off_from = p.off_from;
            q.resetJog();
        }
    }
}

/// Moves each private crossing's port off separator rows and off cells other ink already
/// leaves the face from, toward its far end.
fn privatePorts(
    arena: std.mem.Allocator,
    pends: []Pending,
    placements: []const sketch.NodePlacement,
    clusters: []const sketch.ClusterFrame,
    scene_ink: clearance.Obstacles,
    edge_paths: []const sketch.EdgePath,
) error{OutOfMemory}!void {
    var ink: ?clearance.Obstacles = null;
    for (pends, 0..) |*p, pi| {
        if (!p.cross.private) continue;
        const obstacles = ink orelse blk: {
            var runs: std.ArrayListUnmanaged([2]Pt) = .empty;
            try runs.appendSlice(arena, scene_ink.runs);
            for (edge_paths) |e| for (e.polyline[0..e.polyline.len -| 1], e.polyline[@min(1, e.polyline.len)..]) |a, b| try runs.append(arena, .{ a, b });
            ink = .{ .heads = scene_ink.heads, .runs = runs.items };
            break :blk ink.?;
        };
        for ([2]bool{ true, false }) |exit| {
            const node = if (exit) p.gf else p.gt;
            const side = if (exit) p.sides.exit else p.sides.entry;
            const port = if (exit) &p.start else &p.end;
            const far = farCoord(p.*, exit, placements, clusters, scene_ink);
            const np = sketch.placementById(placements, node) orelse continue;
            const c0 = faceCoord(port.*, side);
            if (portFree(np, side, c0, far, obstacles, pends, pi)) continue;
            const c = freeCell(np, side, c0, far, obstacles, pends, pi, true) orelse
                freeCell(np, side, c0, far, obstacles, pends, pi, false) orelse continue;
            corridors.slide(port, side, c);
            if (exit) p.off_from = corridors.portOffset(np.rect, side, c) else p.off_to = corridors.portOffset(np.rect, side, c);
            p.resetJog();
        }
    }
}

/// The face cell nearest `c0` toward `far` that is free; `clear_way` also wants no ink leaving
/// the face between it and `far`.
fn freeCell(np: sketch.NodePlacement, side: sketch.Dir4, c0: i32, far: i32, obstacles: clearance.Obstacles, pends: []const Pending, self: usize, clear_way: bool) ?i32 {
    const rng = corridors.faceRange(np.rect, side);
    var outward: clearance.Outward = .{ .from = c0, .sign = if (far < c0) -1 else 1, .reach = rng.hi - rng.lo };
    while (outward.next()) |c| {
        if (c < rng.lo or c > rng.hi) continue;
        if (if (clear_way) portFree(np, side, c, far, obstacles, pends, self) else cellFree(np, side, c, obstacles, pends, self)) return c;
    }
    return null;
}

fn cellFree(np: sketch.NodePlacement, side: sketch.Dir4, c: i32, obstacles: clearance.Obstacles, pends: []const Pending, self: usize) bool {
    if (np.isRule(side, corridors.portOffset(np.rect, side, c))) return false;
    if (obstacles.covers(onFace(np.rect, side, c)) or obstacles.covers(outwardCell(np.rect, side, c))) return false;
    return !heldBefore(pends, self, np.id, side, c);
}

fn isElbow(placements: []const sketch.NodePlacement, p: Pending) bool {
    return !scene.rerouted(p, placements);
}

/// Where along the face a crossing's line heads from this end: the far port, or the corridor
/// column it descends when its straight line is blocked.
fn farCoord(p: Pending, exit: bool, placements: []const sketch.NodePlacement, clusters: []const sketch.ClusterFrame, ink: clearance.Obstacles) i32 {
    if (scene.rerouted(p, placements)) return scene.corridorColumn(p, placements, clusters, ink);
    return faceCoord(if (exit) p.end else p.start, if (exit) p.sides.exit else p.sides.entry);
}

/// A face cell no separator, ink or other crossing holds, with no ink leaving the face between it
/// and where its line heads.
fn portFree(np: sketch.NodePlacement, side: sketch.Dir4, c: i32, far: i32, obstacles: clearance.Obstacles, pends: []const Pending, self: usize) bool {
    if (np.isRule(side, corridors.portOffset(np.rect, side, c))) return false;
    if (obstacles.covers(onFace(np.rect, side, c))) return false;
    const rng = corridors.faceRange(np.rect, side);
    const step: i32 = if (far < c) -1 else 1;
    var at = c;
    while (at >= rng.lo and at <= rng.hi) : (at += step) {
        if (obstacles.covers(outwardCell(np.rect, side, at))) return false;
        if (at != c and heldBefore(pends, self, np.id, side, at)) return false;
        if (at == far) break;
    }
    return !heldBefore(pends, self, np.id, side, c);
}

/// Routes the crossings in order; when a private crossing finds no clean corridor, routes once more
/// with those crossings first, keeps the build with fewer such crossings and re-routes what is left.
fn buildPaths(
    arena: std.mem.Allocator,
    pends: []const Pending,
    placements: []const sketch.NodePlacement,
    clusters: []const sketch.ClusterFrame,
    obstacles: clearance.Obstacles,
    enable_dodge: bool,
) error{OutOfMemory}![]sketch.EdgePath {
    const order = try arena.alloc(usize, pends.len);
    for (order, 0..) |*o, i| o.* = i;
    const first = try buildOrdered(arena, pends, order, placements, clusters, obstacles, enable_dodge);
    if (first.dirty.len == 0) return first.paths;
    var n: usize = 0;
    for (first.dirty) |d| {
        order[n] = d;
        n += 1;
    }
    for (0..pends.len) |i| if (std.mem.indexOfScalar(usize, first.dirty, i) == null) {
        order[n] = i;
        n += 1;
    };
    const second = try buildOrdered(arena, pends, order, placements, clusters, obstacles, enable_dodge);
    const best = if (second.dirty.len < first.dirty.len) second.paths else first.paths;
    try ripUp(arena, best, pends, placements, clusters, obstacles);
    return best;
}

const RIP_PASSES = 3;

/// Re-routes each private crossing that still meets other ink against the ink of every other
/// crossing, keeping the new corridor when it meets less.
fn ripUp(
    arena: std.mem.Allocator,
    paths: []sketch.EdgePath,
    pends: []const Pending,
    placements: []const sketch.NodePlacement,
    clusters: []const sketch.ClusterFrame,
    obstacles: clearance.Obstacles,
) error{OutOfMemory}!void {
    for (0..RIP_PASSES) |_| {
        var changed = false;
        for (pends, 0..) |p, i| {
            if (!p.cross.private or !p.vertical()) continue;
            const ink = try othersInk(arena, paths, i, obstacles);
            const cost = privateCost(paths[i].polyline, p, placements, clusters, ink);
            if (cost == 0) continue;
            const alt = try scene.verticalCorridor(arena, p.start, p.end, p.to_box, p.sides.exit, placements, p.gf, p.gt, clusters, ink, true);
            if (privateCost(alt, p, placements, clusters, ink) >= cost) continue;
            paths[i].polyline = alt;
            changed = true;
        }
        if (!changed) return;
    }
}

fn othersInk(arena: std.mem.Allocator, paths: []const sketch.EdgePath, self: usize, obstacles: clearance.Obstacles) error{OutOfMemory}!clearance.Obstacles {
    var heads: std.ArrayListUnmanaged(Pt) = .empty;
    var runs: std.ArrayListUnmanaged([2]Pt) = .empty;
    try heads.appendSlice(arena, obstacles.heads);
    try runs.appendSlice(arena, obstacles.runs);
    for (paths, 0..) |q, i| if (i != self) {
        try scene.commitPoly(arena, &heads, &runs, q.polyline, q.arrow_from != .none, q.arrow_to != .none);
        if (q.polyline.len >= 2) try heads.appendSlice(arena, &scene.portStubs(q.polyline));
    };
    return .{ .heads = heads.items, .runs = runs.items };
}

const Build = struct { paths: []sketch.EdgePath, dirty: []const usize };

fn buildOrdered(
    arena: std.mem.Allocator,
    pends_src: []const Pending,
    order: []const usize,
    placements: []const sketch.NodePlacement,
    clusters: []const sketch.ClusterFrame,
    obstacles: clearance.Obstacles,
    enable_dodge: bool,
) error{OutOfMemory}!Build {
    const pends = try arena.alloc(Pending, pends_src.len);
    for (pends, order) |*p, o| p.* = pends_src[o];
    var dyn_heads: std.ArrayListUnmanaged(Pt) = .empty;
    var dyn_runs: std.ArrayListUnmanaged([2]Pt) = .empty;
    try dyn_heads.appendSlice(arena, obstacles.heads);
    try dyn_runs.appendSlice(arena, obstacles.runs);
    const out = try arena.alloc(sketch.EdgePath, pends.len);
    var dirty: std.ArrayListUnmanaged(usize) = .empty;
    for (pends, order, 0..) |*p, o, pi| {
        const dyn = clearance.Obstacles{ .heads = dyn_heads.items, .runs = dyn_runs.items };
        const reroute = scene.rerouted(p.*, placements);
        if (enable_dodge) {
            if (requests.leaderJog(pends[0..pi], p.*)) |j| {
                p.jog = j;
            } else if (p.jog != null and !reroute) {
                p.jog = try dodgeJog(arena, p.*, pi, pends, placements, clusters, dyn);
            }
        }
        const ink = if (p.cross.private) try laterStubs(arena, dyn, pends[pi + 1 ..]) else dyn;
        const poly = if (reroute)
            try scene.verticalCorridor(arena, p.start, p.end, p.to_box, p.sides.exit, placements, p.gf, p.gt, clusters, if (enable_dodge or p.cross.private) ink else obstacles, p.cross.private)
        else
            try p.elbow().dupe(arena);
        if (p.cross.private and privateCost(poly, p.*, placements, clusters, ink) != 0) try dirty.append(arena, o);
        try scene.commitPoly(arena, &dyn_heads, &dyn_runs, poly, p.cross.arrow_from != .none, p.cross.arrow_to != .none);
        if (p.cross.private and poly.len >= 2) try dyn_heads.appendSlice(arena, &scene.portStubs(poly));

        out[o] = .{
            .id = p.cross.id,
            .from = p.gf,
            .to = p.gt,
            .polyline = poly,
            .port_from = .{ .node = p.gf, .side = p.sides.exit, .offset = p.off_from },
            .port_to = .{ .node = p.gt, .side = p.sides.entry, .offset = p.off_to },
            .arrow_from = p.cross.arrow_from,
            .arrow_to = p.cross.arrow_to,
            .label = p.cross.label,
            .kind = p.cross.kind,
            .role = .forward,
            .origin = p.cross.origin,
        };
    }
    return .{ .paths = out, .dirty = try dirty.toOwnedSlice(arena) };
}

/// Other ink plus the end stubs of the private crossings still to route, which no corridor may move.
fn laterStubs(arena: std.mem.Allocator, dyn: clearance.Obstacles, later: []const Pending) error{OutOfMemory}!clearance.Obstacles {
    var runs: std.ArrayListUnmanaged([2]Pt) = .empty;
    var heads: std.ArrayListUnmanaged(Pt) = .empty;
    try runs.appendSlice(arena, dyn.runs);
    try heads.appendSlice(arena, dyn.heads);
    for (later) |q| {
        if (!q.cross.private or !q.vertical()) continue;
        const s: i32 = if (q.sides.exit == .south) 1 else -1;
        try runs.append(arena, .{ q.start, .{ .x = q.start.x, .y = q.start.y + s } });
        try runs.append(arena, .{ .{ .x = q.end.x, .y = q.end.y - 3 * s }, q.end });
        try heads.appendSlice(arena, &scene.stubs(q.start, .{ .x = 0, .y = s }, q.end, .{ .x = 0, .y = -s }));
    }
    return .{ .heads = heads.items, .runs = runs.items };
}

fn privateCost(poly: []const Pt, p: Pending, placements: []const sketch.NodePlacement, clusters: []const sketch.ClusterFrame, dyn: clearance.Obstacles) u64 {
    return scene.boxScore(poly, p.gf, p.gt, placements, clusters) + scene.wallCrossings(poly, clusters) + scene.polyScore(poly, dyn) +
        scene.crowdedCrossings(poly, dyn, clusters);
}

fn dodgeJog(
    arena: std.mem.Allocator,
    p: Pending,
    pi: usize,
    pends: []const Pending,
    placements: []const sketch.NodePlacement,
    clusters: []const sketch.ClusterFrame,
    dyn: clearance.Obstacles,
) error{OutOfMemory}!?i32 {
    const j = p.jog orelse return null;
    const vertical = p.vertical();
    const bound_lo, const bound_hi = p.bounds();
    const jc = types.clampBetween(bound_lo, bound_hi, j);

    var heads: std.ArrayListUnmanaged(Pt) = .empty;
    var runs: std.ArrayListUnmanaged([2]Pt) = .empty;
    try heads.appendSlice(arena, dyn.heads);
    try runs.appendSlice(arena, dyn.runs);
    for (pends[pi + 1 ..]) |q| {
        if (requests.sharesPort(q, p)) continue;
        try scene.tentInk(arena, &heads, &runs, q);
    }
    const aug = clearance.Obstacles{ .heads = heads.items, .runs = runs.items };

    const cur = scene.jogScore(p.start, p.end, jc, vertical, placements, p.gf, p.gt, clusters, aug);
    if (cur == 0) return j;
    const sign = clearance.outwardSign(p.sides.entry);
    var best: ?i32 = null;
    var best_score = cur;
    var outward: clearance.Outward = .{ .from = jc, .sign = sign, .reach = bound_hi - bound_lo };
    while (outward.next()) |c| {
        if (c <= bound_lo or c >= bound_hi) continue;
        const s = scene.jogScore(p.start, p.end, c, vertical, placements, p.gf, p.gt, clusters, aug);
        if (s == 0) return c;
        if (s < best_score) {
            best_score = s;
            best = c;
        }
    }
    return best orelse j;
}

pub const sceneObstacles = scene.sceneObstacles;

const faceCoord = private.faceCoord;

fn outwardCell(rect: sketch.Rect, side: sketch.Dir4, c: i32) Pt {
    return switch (side) {
        .north => .{ .x = c, .y = rect.y - 1 },
        .south => .{ .x = c, .y = rect.bottom() },
        .west => .{ .x = rect.x - 1, .y = c },
        .east => .{ .x = rect.right(), .y = c },
    };
}

fn onFace(rect: sketch.Rect, side: sketch.Dir4, c: i32) Pt {
    return switch (side) {
        .north => .{ .x = c, .y = rect.y },
        .south => .{ .x = c, .y = rect.bottom() - 1 },
        .west => .{ .x = rect.x, .y = c },
        .east => .{ .x = rect.right() - 1, .y = c },
    };
}

const cellIn = scene.cellIn;

fn slideOffHeads(
    port: *Pt,
    side: sketch.Dir4,
    node: sketch.NodeId,
    rect: sketch.Rect,
    obstacles: clearance.Obstacles,
    pends: []const Pending,
    self: usize,
) bool {
    if (obstacles.heads.len == 0) return false;
    const c0 = faceCoord(port.*, side);
    if (!cellIn(obstacles.heads, outwardCell(rect, side, c0))) return false;
    const rng = corridors.faceRange(rect, side);
    var outward: clearance.Outward = .{ .from = c0, .reach = rng.hi - rng.lo };
    while (outward.next()) |c| {
        if (c < rng.lo or c > rng.hi) continue;
        if (obstacles.covers(outwardCell(rect, side, c))) continue;
        if (faceTaken(pends, self, node, side, c)) continue;
        corridors.slide(port, side, c);
        return true;
    }
    return false;
}

/// Held by another crossing that keeps its port: one already settled, or one that is not private.
fn heldBefore(pends: []const Pending, self: usize, node: sketch.NodeId, side: sketch.Dir4, c: i32) bool {
    for (pends, 0..) |q, qi| {
        if (qi == self or (qi > self and q.cross.private)) continue;
        if (faceTaken(pends[qi .. qi + 1], std.math.maxInt(usize), node, side, c)) return true;
    }
    return false;
}

fn faceTaken(pends: []const Pending, self: usize, node: sketch.NodeId, side: sketch.Dir4, c: i32) bool {
    for (pends, 0..) |q, qi| {
        if (qi == self) continue;
        if (q.gf == node and q.sides.exit == side and faceCoord(q.start, side) == c) return true;
        if (q.gt == node and q.sides.entry == side and faceCoord(q.end, side) == c) return true;
    }
    return false;
}

fn boxOf(clusters: []const sketch.ClusterFrame, p: sketch.NodePlacement) ?sketch.Rect {
    return corridors.rectOf(clusters, p.cluster_id orelse return null);
}

fn relSides(f: sketch.Rect, t: sketch.Rect, dir: sketch.Direction) Sides {
    const x_overlap = f.x < t.right() and t.x < f.right();
    const y_overlap = f.y < t.bottom() and t.y < f.bottom();
    const fc = center(f);
    const tc = center(t);
    const dx = tc.x - fc.x;
    const dy = tc.y - fc.y;
    const flow_vertical = (dir == .TD or dir == .BT);

    const vertical = if (!y_overlap and !x_overlap)
        flow_vertical
    else
        !y_overlap;

    if (vertical) {
        return if (dy >= 0) .{ .exit = .south, .entry = .north } else .{ .exit = .north, .entry = .south };
    }
    return if (dx >= 0) .{ .exit = .east, .entry = .west } else .{ .exit = .west, .entry = .east };
}

const Pt = sketch.Point;
fn center(r: sketch.Rect) Pt {
    return .{ .x = r.x + @divTrunc(@as(i32, @intCast(r.w)), 2), .y = r.y + @divTrunc(@as(i32, @intCast(r.h)), 2) };
}

fn portPoint(r: sketch.Rect, side: sketch.Dir4) Pt {
    const off: i32 = @intCast(corridors.sideOffset(r, side));
    return switch (side) {
        .north => .{ .x = r.x + off, .y = r.y },
        .south => .{ .x = r.x + off, .y = r.bottom() - 1 },
        .west => .{ .x = r.x, .y = r.y + off },
        .east => .{ .x = r.right() - 1, .y = r.y + off },
    };
}

test {
    _ = @import("bridges_test.zig");
}
