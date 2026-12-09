const std = @import("std");
const prim = @import("prim");
const sketch = @import("../sketch.zig");
const scene = @import("bridge_scene.zig");
const rail_star = @import("../base/rail_star.zig");
const bridge_fans = @import("bridge_fans.zig");
const types = @import("bridge_types.zig");
const maze = @import("bridge_maze.zig");

pub const Crossing = types.Crossing;
pub const Scene = types.Scene;
pub const sceneObstacles = scene.sceneObstacles;
const Pending = types.Pending;
const RailEnd = types.RailEnd;
const Obstacles = scene.Obstacles;
const Pt = sketch.Point;
const Dir4 = sketch.Dir4;
const ends = [2]RailEnd{ .start, .end };

pub fn route(arena: std.mem.Allocator, crossings: []const Crossing, s: Scene, dir: sketch.Direction, build: prim.BridgeBuild) error{OutOfMemory}![]sketch.EdgePath {
    const ink = try sceneObstacles(arena, s.rails, s.edge_paths);
    var with_runs = try scene.Ink.from(arena, ink);
    for (s.edge_paths) |e| try with_runs.legs(arena, e.polyline);
    const pends = try collect(arena, crossings, s, dir);
    for (pends) |*p| p.resetJog();
    try assignJogs(arena, pends, s.clusters, ink);
    try disciplineFaces(arena, pends, s);
    slideOffArrowheads(pends, ink);
    privatePorts(pends, s, ink, with_runs.seen());
    try assignJogs(arena, pends, s.clusters, ink);
    if (try sortPorts(arena, pends, s.placements)) try assignJogs(arena, pends, s.clusters, ink);
    if (build == .railed) try overrideJogs(arena, pends, s, with_runs.seen());
    const paths = try buildPaths(arena, pends, s, ink, build == .dodged);
    try maze.reroute(arena, pends, paths, s);
    return paths;
}

fn collect(arena: std.mem.Allocator, crossings: []const Crossing, s: Scene, dir: sketch.Direction) error{OutOfMemory}![]Pending {
    var pends: std.ArrayListUnmanaged(Pending) = .empty;
    for (crossings) |c| {
        const from = sketch.placementById(s.placements, c.from) orelse continue;
        const to = sketch.placementById(s.placements, c.to) orelse continue;
        const to_box = boxOf(s.clusters, to);
        const sides = relSides(boxOf(s.clusters, from), to_box, dir);
        try pends.append(arena, .{
            .cross = c,
            .gf = c.from,
            .gt = c.to,
            .from_rect = from.rect,
            .to_rect = to.rect,
            .to_box = to_box,
            .sides = sides,
            .start = from.rect.port(sides.exit, scene.sideOffset(from.rect, sides.exit)),
            .end = to.rect.port(sides.entry, scene.sideOffset(to.rect, sides.entry)),
            .from_frame = scene.drawnFrame(s.clusters, from),
            .to_frame = scene.drawnFrame(s.clusters, to),
            .pref = null,
        });
    }
    return pends.toOwnedSlice(arena);
}

fn boxOf(clusters: []const sketch.ClusterFrame, p: sketch.NodePlacement) sketch.Rect {
    return scene.rectOf(clusters, p.cluster_id orelse return p.rect) orelse p.rect;
}

fn relSides(f: sketch.Rect, t: sketch.Rect, dir: sketch.Direction) types.Sides {
    const x_overlap = f.x < t.right() and t.x < f.right();
    const y_overlap = f.y < t.bottom() and t.y < f.bottom();
    const vertical = if (!y_overlap and !x_overlap) dir == .TD or dir == .BT else !y_overlap;
    if (vertical) return if (t.center().y >= f.center().y) .{ .exit = .south, .entry = .north } else .{ .exit = .north, .entry = .south };
    return if (t.center().x >= f.center().x) .{ .exit = .east, .entry = .west } else .{ .exit = .west, .entry = .east };
}

fn movePort(p: *Pending, end: RailEnd, c: i32) void {
    scene.slide(if (end == .start) &p.start else &p.end, p.side(end), c);
}

pub fn disciplineFaces(arena: std.mem.Allocator, pends: []Pending, s: Scene) error{OutOfMemory}!void {
    var reqs: std.ArrayListUnmanaged(scene.FaceReq) = .empty;
    var owner: std.ArrayListUnmanaged(struct { *Pending, RailEnd }) = .empty;
    for (pends) |*p| {
        const frames = [2]?sketch.ClusterId{ if (scene.rerouted(p.*, s.placements)) null else p.from_frame, p.to_frame };
        if (frames[0] != null and frames[0] == frames[1]) continue;
        for (ends, frames) |end, frame| {
            const f = frame orelse continue;
            const rect = if (end == .start) p.from_rect else p.to_rect;
            const side = p.side(end);
            const rng = scene.faceRange(rect, side);
            const run: scene.Span = if (scene.rectOf(s.clusters, f)) |fr| scene.approachRun(fr, rect, side) else .{ .lo = 0, .hi = -1 };
            try reqs.append(arena, .{
                .frame = f,
                .side = side,
                .want = scene.centre(rect, side),
                .lo = rng.lo,
                .hi = rng.hi,
                .group = scene.groupKey(if (end == .start) p.gf else p.gt, side),
                .run_lo = run.lo,
                .run_hi = run.hi,
                .skip_a = p.gf,
                .skip_b = p.gt,
            });
            try owner.append(arena, .{ p, end });
        }
    }
    for (owner.items, try scene.resolveFaces(arena, reqs.items, s)) |o, coord| movePort(o[0], o[1], coord);
    for (pends) |*p| p.resetJog();
}

fn slideOffArrowheads(pends: []Pending, ink: Obstacles) void {
    for (pends, 0..) |*p, pi| {
        const shared = p.start;
        const side = p.sides.exit;
        if (!p.from_rect.face(side, shared.along(side)).step(side).in(ink.heads)) continue;
        const rng = scene.faceRange(p.from_rect, side);
        var outward: scene.Outward = .{ .from = shared.along(side), .reach = rng.hi - rng.lo };
        const c = while (outward.next()) |c| {
            if (c < rng.lo or c > rng.hi or ink.covers(p.from_rect.face(side, c).step(side)) or faceTaken(pends, pi, p.gf, side, c, true)) continue;
            break c;
        } else continue;
        movePort(p, .start, c);
        p.resetJog();
        for (pends[pi + 1 ..]) |*q| {
            if (!q.start.eql(shared)) continue;
            q.start = p.start;
            q.resetJog();
        }
    }
}

fn privatePorts(pends: []Pending, s: Scene, scene_ink: Obstacles, ink: Obstacles) void {
    for (pends, 0..) |*p, pi| for (ends) |end| {
        if (!p.cross.private) continue;
        const side = p.side(end);
        const far = if (scene.rerouted(p.*, s.placements)) scene.Corridor.of(s, p.*, scene_ink).column else p.port(if (end == .start) .end else .start).along(side);
        const np = sketch.placementById(s.placements, if (end == .start) p.gf else p.gt) orelse continue;
        const c0 = p.port(end).along(side);
        if (portFree(np, side, c0, far, ink, pends, pi, true)) continue;
        movePort(p, end, freeCell(np, side, c0, far, ink, pends, pi, true) orelse freeCell(np, side, c0, far, ink, pends, pi, false) orelse continue);
        p.resetJog();
    };
}

fn freeCell(np: sketch.NodePlacement, side: Dir4, c0: i32, far: i32, ink: Obstacles, pends: []const Pending, self: usize, clear_way: bool) ?i32 {
    const rng = scene.faceRange(np.rect, side);
    var outward: scene.Outward = .{ .from = c0, .sign = if (far < c0) -1 else 1, .reach = rng.hi - rng.lo };
    while (outward.next()) |c| {
        if (c >= rng.lo and c <= rng.hi and portFree(np, side, c, far, ink, pends, self, clear_way)) return c;
    }
    return null;
}

fn portFree(np: sketch.NodePlacement, side: Dir4, c: i32, far: i32, ink: Obstacles, pends: []const Pending, self: usize, clear_way: bool) bool {
    if (np.isRule(side, scene.portOffset(np.rect, side, c)) or ink.covers(np.rect.face(side, c))) return false;
    if (!clear_way and ink.covers(np.rect.face(side, c).step(side))) return false;
    const rng = scene.faceRange(np.rect, side);
    var at = c;
    while (clear_way and at >= rng.lo and at <= rng.hi) : (at += if (far < c) -1 else 1) {
        if (ink.covers(np.rect.face(side, at).step(side))) return false;
        if (at != c and faceTaken(pends, self, np.id, side, at, false)) return false;
        if (at == far) break;
    }
    return !faceTaken(pends, self, np.id, side, c, false);
}

fn faceTaken(pends: []const Pending, self: usize, node: sketch.NodeId, side: Dir4, c: i32, later_private: bool) bool {
    for (pends, 0..) |q, qi| {
        if (qi == self or (!later_private and qi > self and q.cross.private)) continue;
        if (q.gf == node and q.sides.exit == side and q.start.along(side) == c) return true;
        if (q.gt == node and q.sides.entry == side and q.end.along(side) == c) return true;
    }
    return false;
}

const End = struct { pend: usize, end: RailEnd };

fn sortable(p: Pending) bool {
    return p.cross.private and p.vertical();
}

fn nodeOf(p: Pending, end: RailEnd) sketch.NodeId {
    return if (end == .start) p.gf else p.gt;
}

fn sortPorts(arena: std.mem.Allocator, pends: []Pending, placements: []const sketch.NodePlacement) error{OutOfMemory}!bool {
    var moved = false;
    for (0..2) |_| {
        var done: std.AutoHashMapUnmanaged(End, void) = .empty;
        for (pends, 0..) |p, i| for (ends) |end| {
            if (!sortable(p) or done.contains(.{ .pend = i, .end = end })) continue;
            var group: std.ArrayListUnmanaged(End) = .empty;
            var all_elbows = true;
            for (pends, 0..) |q, j| for (ends) |qe| {
                if (!sortable(q) or nodeOf(q, qe) != nodeOf(p, end) or q.side(qe) != p.side(end)) continue;
                all_elbows = all_elbows and !scene.rerouted(q, placements);
                try group.append(arena, .{ .pend = j, .end = qe });
                try done.put(arena, .{ .pend = j, .end = qe }, {});
            };
            if (all_elbows and try reassign(arena, pends, group.items)) moved = true;
        };
    }
    return moved;
}

const Keyed = struct {
    at: End,
    far: i32,
    cell: i32,

    fn lt(_: void, a: Keyed, b: Keyed) bool {
        return if (a.far != b.far) a.far < b.far else a.cell < b.cell;
    }
};

fn reassign(arena: std.mem.Allocator, pends: []Pending, group: []const End) error{OutOfMemory}!bool {
    if (group.len < 2) return false;
    const side = pends[group[0].pend].side(group[0].end);
    const keyed = try arena.alloc(Keyed, group.len);
    const cells = try arena.alloc(i32, group.len);
    for (group, keyed, cells) |e, *k, *c| {
        const p = pends[e.pend];
        c.* = p.port(e.end).along(side);
        k.* = .{ .at = e, .far = p.port(if (e.end == .start) .end else .start).along(side), .cell = c.* };
    }
    std.mem.sort(i32, cells, {}, std.sort.asc(i32));
    std.mem.sort(Keyed, keyed, {}, Keyed.lt);
    var moved = false;
    for (keyed, cells) |k, c| {
        if (k.cell == c) continue;
        moved = true;
        movePort(&pends[k.at.pend], k.at.end, c);
        pends[k.at.pend].resetJog();
    }
    return moved;
}

fn assignJogs(arena: std.mem.Allocator, pends: []Pending, clusters: []const sketch.ClusterFrame, ink: Obstacles) error{OutOfMemory}!void {
    const done = try arena.alloc(bool, pends.len);
    @memset(done, false);
    for (0..pends.len) |i| {
        if (done[i] or pends[i].pref == null) continue;
        const p0 = pends[i];
        const entry = p0.sides.entry;
        const sign = scene.outwardSign(entry);
        var members: std.ArrayListUnmanaged(usize) = .empty;
        for (i..pends.len) |j| {
            const m = pends[j];
            if (done[j] or m.pref == null or m.sides.entry != entry) continue;
            if (!m.sameAnchor(p0) and !(m.cross.private and p0.cross.private)) continue;
            done[j] = true;
            try members.append(arena, j);
        }
        for (members.items) |mi| {
            pends[mi].rail_end = for (members.items) |mj| {
                if (mj != mi and pends[mj].start.eql(pends[mi].start)) break .start;
            } else .end;
        }
        var keys: std.ArrayListUnmanaged(struct { RailEnd, Pt }) = .empty;
        var reqs: std.ArrayListUnmanaged(scene.JogReq) = .empty;
        const req_of = try arena.alloc(usize, members.items.len);
        for (members.items, req_of) |mi, *ri| {
            const m = pends[mi];
            const a = types.xy(m.start, entry.vertical())[0];
            const b = types.xy(m.end, entry.vertical())[0];
            ri.* = for (keys.items, 0..) |k, si| {
                if (k[0] == m.rail_end and k[1].eql(m.port(m.rail_end))) break si;
            } else keys.items.len;
            if (ri.* == keys.items.len) {
                try keys.append(arena, .{ m.rail_end, m.port(m.rail_end) });
                try reqs.append(arena, .{ .span_lo = @min(a, b), .span_hi = @max(a, b), .pref = m.pref.? });
            } else {
                const r = &reqs.items[ri.*];
                r.* = .{ .span_lo = @min(r.span_lo, a, b), .span_hi = @max(r.span_hi, a, b), .pref = if (sign * m.pref.? < sign * r.pref) m.pref.? else r.pref };
            }
        }
        const coords = try scene.resolveJogs(arena, reqs.items, entry, clusters, ink);
        for (members.items, req_of) |mi, ri| pends[mi].jog = coords[ri];
    }
}

fn leaderJog(earlier: []const Pending, p: Pending) ?i32 {
    for (earlier) |q| if (q.sides.exit == p.sides.exit and q.start.eql(p.start)) return q.jog;
    if (p.rail_end == .end) for (earlier) |q| if (q.rail_end == .end and q.sides.entry == p.sides.entry and q.end.eql(p.end)) return q.jog;
    return null;
}

fn buildPaths(arena: std.mem.Allocator, src: []const Pending, s: Scene, ink: Obstacles, dodge: bool) error{OutOfMemory}![]sketch.EdgePath {
    const pends = try arena.dupe(Pending, src);
    const out = try arena.alloc(sketch.EdgePath, pends.len);
    var dyn = try scene.Ink.from(arena, ink);
    for (pends, out, 0..) |*p, *o, pi| {
        const seen = dyn.seen();
        const reroute = scene.rerouted(p.*, s.placements);
        if (dodge) {
            if (leaderJog(pends[0..pi], p.*)) |j| {
                p.jog = j;
            } else if (p.jog != null and !reroute) {
                p.jog = try dodgeJog(arena, pends, pi, s, seen);
            }
        }
        var buf: [4]Pt = undefined;
        const poly = if (reroute) try scene.Corridor.of(s, p.*, if (dodge or p.cross.private) seen else ink).points(arena, p.start, p.end) else try arena.dupe(Pt, p.elbow(&buf));
        try dyn.line(arena, poly, p.cross.arrow_from, p.cross.arrow_to);
        if (p.cross.private and poly.len >= 2) try dyn.heads.appendSlice(arena, &scene.portStubs(poly));
        o.* = .{
            .id = p.cross.id,
            .from = p.gf,
            .to = p.gt,
            .polyline = poly,
            .port_from = .{ .node = p.gf, .side = p.sides.exit, .offset = scene.portOffset(p.from_rect, p.sides.exit, p.start.along(p.sides.exit)) },
            .port_to = .{ .node = p.gt, .side = p.sides.entry, .offset = scene.portOffset(p.to_rect, p.sides.entry, p.end.along(p.sides.entry)) },
            .arrow_from = p.cross.arrow_from,
            .arrow_to = p.cross.arrow_to,
            .label = p.cross.label,
            .kind = p.cross.kind,
            .role = .forward,
            .origin = p.cross.id,
        };
    }
    return out;
}

const Scorer = struct {
    s: Scene,
    pends: []const Pending,
    members: []const usize,
    aug: Obstacles,
    whole: bool,

    pub fn score(g: Scorer, c: i32) u64 {
        var sum: u64 = 0;
        for (g.members) |mi| {
            var m = g.pends[mi];
            sum += scene.jogScore(g.s, m, c, g.aug);
            if (!g.whole) continue;
            m.jog = c;
            var buf: [4]Pt = undefined;
            sum += scene.polyScore(m.elbow(&buf), g.aug) + scene.boxScore(g.s, m, m.elbow(&buf));
        }
        return sum;
    }
};

fn dodgeJog(arena: std.mem.Allocator, pends: []const Pending, pi: usize, s: Scene, dyn: Obstacles) error{OutOfMemory}!?i32 {
    const p = pends[pi];
    const j = p.jog orelse return null;
    const lo, const hi = p.bounds();
    const jc = types.clampBetween(lo, hi, j);
    var ink = try scene.Ink.from(arena, dyn);
    for (pends[pi + 1 ..]) |q| {
        if (!q.start.eql(p.start) and !q.end.eql(p.end)) try scene.tentInk(arena, &ink, q);
    }
    const scorer: Scorer = .{ .s = s, .pends = pends, .members = &.{pi}, .aug = ink.seen(), .whole = false };
    const cur = scorer.score(jc);
    if (cur == 0) return j;
    var outward: scene.Outward = .{ .from = jc, .sign = scene.outwardSign(p.sides.entry), .reach = hi - lo };
    return outward.best(lo, hi, cur, scorer) orelse j;
}

fn overrideJogs(arena: std.mem.Allocator, pends: []Pending, s: Scene, ink: Obstacles) error{OutOfMemory}!void {
    const crossings = try arena.alloc(types.Crossing, pends.len);
    for (pends, crossings) |p, *c| c.* = p.cross;
    for ([2]rail_star.Endpoint{ .source, .target }) |end| {
        for (try bridge_fans.groups(arena, crossings, end)) |members| {
            if (!try bridge_fans.licensed(arena, crossings, members, end)) continue;
            const c = try railJog(arena, pends, members, s, ink, if (end == .source) .start else .end) orelse continue;
            for (members) |mi| pends[mi].jog = c;
        }
    }
}

fn railJog(arena: std.mem.Allocator, pends: []const Pending, members: []const usize, s: Scene, base: Obstacles, re: types.RailEnd) error{OutOfMemory}!?i32 {
    const p0 = pends[members[0]];
    var lo: i32 = std.math.minInt(i32);
    var hi: i32 = std.math.maxInt(i32);
    for (members) |mi| {
        const m = pends[mi];
        if (m.jog == null or m.side(re) != p0.side(re) or !m.port(re).eql(p0.port(re))) return null;
        if (scene.rerouted(m, s.placements) or railedAtOtherEnd(pends, mi, re)) return null;
        lo = @max(lo, m.bounds()[0]);
        hi = @min(hi, m.bounds()[1]);
    }
    if (hi - lo < 2) return null;
    const jc = types.clampBetween(lo, hi, p0.jog.?);
    var ink = try scene.Ink.from(arena, base);
    for (pends, 0..) |q, qi| {
        if (std.mem.indexOfScalar(usize, members, qi) == null and !q.port(re).eql(p0.port(re))) try scene.tentInk(arena, &ink, q);
    }
    const scorer: Scorer = .{ .s = s, .pends = pends, .members = members, .aug = ink.seen(), .whole = true };
    const cur = scorer.score(jc);
    if (cur == 0) return null;
    var outward: scene.Outward = .{ .from = jc, .reach = hi - lo };
    return outward.best(lo, hi, cur, scorer);
}

fn railedAtOtherEnd(pends: []const Pending, i: usize, end: types.RailEnd) bool {
    const p = pends[i];
    if (p.rail_end == end) return false;
    for (pends, 0..) |q, qi| {
        if (qi != i and q.rail_end == p.rail_end and q.jog != null and q.port(p.rail_end).eql(p.port(p.rail_end))) return true;
    }
    return false;
}

test {
    _ = .{ @import("bridges_test.zig"), @import("molecules_test.zig") };
}
