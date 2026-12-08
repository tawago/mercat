//! Private crossings are routed again cell by cell: out of any free cell of either box, around
//! boxes and frame titles, across a line or a frame side only straight on, their end marks and
//! the marks' bases on cells nothing else enters.

const std = @import("std");
const prim = @import("prim");
const sketch = @import("../sketch.zig");
const types = @import("bridge_types.zig");
const corridors = @import("corridors.zig");
const scene = @import("bridge_scene.zig");

const Pt = sketch.Point;
const Dir4 = sketch.Dir4;
const Pending = types.Pending;

const step_cost = 2;
const bend_cost = 10;
const cross_cost = 14;
const crowd_cost = 12;
const own_frame_cost = 2;
const other_frame_cost = 40;
const hug_cost = 1;
const frame_hug_cost = 3;
const box_hug_cost = 10;
const tight_cost = 8;
const order_cost = 28;
const label_gap_cost = 20;
const side_cost = 24;
const far_side_cost = 40;
const beside_port_cost = 6;

const Cell = packed struct(u8) {
    /// A box, a frame corner or title, a turn or an end of a line, or a cell kept clear at a port.
    wall: bool = false,
    along_row: bool = false,
    along_col: bool = false,
    frame: bool = false,
    port: bool = false,
    box: bool = false,
    _: u2 = 0,

    fn blank(c: Cell) bool {
        return !c.wall and !c.along_row and !c.along_col;
    }
};

pub const Scene = struct {
    placements: []const sketch.NodePlacement,
    clusters: []const sketch.ClusterFrame,
    rails: []const sketch.Rail,
    edge_paths: []const sketch.EdgePath,
};

const Grid = struct {
    x0: i32,
    y0: i32,
    w: i32,
    h: i32,
    cells: []Cell,
    frame_of: []u16,

    fn index(g: Grid, p: Pt) ?usize {
        const x = p.x - g.x0;
        const y = p.y - g.y0;
        if (x < 0 or y < 0 or x >= g.w or y >= g.h) return null;
        return @intCast(y * g.w + x);
    }

    fn at(g: Grid, p: Pt) Cell {
        return g.cells[g.index(p) orelse return .{ .wall = true }];
    }

    fn wall(g: Grid, p: Pt) void {
        if (g.index(p)) |i| g.cells[i].wall = true;
    }

    fn run(g: Grid, a: Pt, b: Pt) void {
        g.wall(a);
        g.wall(b);
        const d = scene.stepDir(a, b) orelse return;
        var c = scene.stepPt(a, d);
        while (c.x != b.x or c.y != b.y) : (c = scene.stepPt(c, d)) {
            const i = g.index(c) orelse continue;
            if (d.y == 0) g.cells[i].along_row = true else g.cells[i].along_col = true;
        }
    }

    fn line(g: Grid, poly: []const Pt) void {
        if (poly.len < 2) return;
        for (poly[0 .. poly.len - 1], poly[1..]) |a, b| g.run(a, b);
        for (scene.portStubs(poly)) |s| g.wall(s);
        for ([2]Pt{ poly[0], poly[poly.len - 1] }) |end| if (g.index(end)) |i| {
            g.cells[i].port = true;
        };
    }

    fn clone(g: Grid, arena: std.mem.Allocator) error{OutOfMemory}!Grid {
        var out = g;
        out.cells = try arena.dupe(Cell, g.cells);
        return out;
    }
};

fn build(arena: std.mem.Allocator, s: Scene) error{OutOfMemory}!Grid {
    var lo: Pt = .{ .x = std.math.maxInt(i32), .y = std.math.maxInt(i32) };
    var hi: Pt = .{ .x = std.math.minInt(i32), .y = std.math.minInt(i32) };
    for (s.placements) |p| grow(&lo, &hi, p.rect);
    for (s.clusters) |c| grow(&lo, &hi, c.rect);
    for (s.edge_paths) |e| for (e.polyline) |p| grow(&lo, &hi, .{ .x = p.x, .y = p.y, .w = 1, .h = 1 });
    for (s.rails) |r| {
        for (r.stem) |p| grow(&lo, &hi, .{ .x = p.x, .y = p.y, .w = 1, .h = 1 });
        for (r.crossbar) |p| grow(&lo, &hi, .{ .x = p.x, .y = p.y, .w = 1, .h = 1 });
        for (r.taps) |t| grow(&lo, &hi, .{ .x = t.landing.x, .y = t.landing.y, .w = 1, .h = 1 });
    }
    if (hi.x < lo.x or hi.y < lo.y) return .{ .x0 = 0, .y0 = 0, .w = 0, .h = 0, .cells = &.{}, .frame_of = &.{} };
    const w = hi.x - lo.x + 1;
    const h = hi.y - lo.y + 1;
    const g: Grid = .{ .x0 = lo.x, .y0 = lo.y, .w = w, .h = h, .cells = try arena.alloc(Cell, @intCast(w * h)), .frame_of = try arena.alloc(u16, @intCast(w * h)) };
    @memset(g.cells, .{});
    @memset(g.frame_of, 0);

    for (s.clusters, 0..) |c, ci| {
        const r = c.rect;
        if (c.synthetic or r.w < 2 or r.h < 2) continue;
        var x = r.x;
        while (x < r.right()) : (x += 1) for ([2]i32{ r.y, r.bottom() - 1 }) |y| frameCell(g, .{ .x = x, .y = y }, ci, true);
        var y = r.y;
        while (y < r.bottom()) : (y += 1) for ([2]i32{ r.x, r.right() - 1 }) |fx| frameCell(g, .{ .x = fx, .y = y }, ci, false);
        for ([2]i32{ r.x, r.right() - 1 }, [2]i32{ 1, -1 }) |cx, in_x| {
            for ([2]i32{ r.y, r.bottom() - 1 }, [2]i32{ 1, -1 }) |cy, in_y| {
                g.wall(.{ .x = cx, .y = cy });
                g.wall(.{ .x = cx + in_x, .y = cy });
                g.wall(.{ .x = cx, .y = cy + in_y });
            }
        }
        if (r.w < 6) continue;
        const name: i32 = @intCast(@min(prim.displayWidth(c.label), r.w - 5));
        x = r.x + 1;
        while (x <= r.x + 3 + name and x < r.right() - 1) : (x += 1) g.wall(.{ .x = x, .y = r.y });
    }
    for (s.placements) |p| {
        var y = p.rect.y;
        while (y < p.rect.bottom()) : (y += 1) {
            var x = p.rect.x;
            while (x < p.rect.right()) : (x += 1) if (g.index(.{ .x = x, .y = y })) |i| {
                g.cells[i].wall = true;
                g.cells[i].box = true;
            };
        }
    }
    for (s.edge_paths) |e| g.line(e.polyline);
    for (s.rails) |r| {
        g.run(r.crossbar[0], r.crossbar[1]);
        if (r.stem.len >= 2) for (r.stem[0 .. r.stem.len - 1], r.stem[1..]) |a, b| g.run(a, b);
        if (r.stem.len > 0) if (g.index(r.stem[0])) |i| {
            g.cells[i].port = true;
        };
        for (r.taps) |t| {
            g.run(t.at, t.landing);
            if (g.index(t.landing)) |i| g.cells[i].port = true;
        }
    }
    for ((try scene.sceneObstacles(arena, s.rails, s.edge_paths)).heads) |head| g.wall(head);
    return g;
}

fn grow(lo: *Pt, hi: *Pt, r: sketch.Rect) void {
    if (r.w == 0 or r.h == 0) return;
    lo.* = .{ .x = @min(lo.x, r.x), .y = @min(lo.y, r.y) };
    hi.* = .{ .x = @max(hi.x, r.right() - 1), .y = @max(hi.y, r.bottom() - 1) };
}

fn frameCell(g: Grid, p: Pt, cluster: usize, row: bool) void {
    const i = g.index(p) orelse return;
    if (row) g.cells[i].along_row = true else g.cells[i].along_col = true;
    g.cells[i].frame = true;
    g.frame_of[i] = @intCast(cluster);
}

const steps = [4]scene.Step{ .{ .x = 0, .y = -1 }, .{ .x = 1, .y = 0 }, .{ .x = 0, .y = 1 }, .{ .x = -1, .y = 0 } };

fn outward(side: Dir4) u2 {
    return @intFromEnum(side);
}

fn opposite(d: u2) u2 {
    return d +% 2;
}

fn dirOf(a: Pt, b: Pt) ?u2 {
    const d = scene.stepDir(a, b) orelse return null;
    for (steps, 0..) |s, i| if (s.x == d.x and s.y == d.y) return @intCast(i);
    return null;
}

fn faceCell(rect: sketch.Rect, side: Dir4, c: i32) Pt {
    return switch (side) {
        .north => .{ .x = c, .y = rect.y },
        .south => .{ .x = c, .y = rect.bottom() - 1 },
        .west => .{ .x = rect.x, .y = c },
        .east => .{ .x = rect.right() - 1, .y = c },
    };
}

/// Another crossing's port on the same box, where that crossing's other box stands, and how wide
/// its end label here is.
const Sibling = struct { side: Dir4, c: i32, far: Pt, label: u32 = 0 };

/// How far past a port at one face cell the next line must stand off for the end label drawn
/// beside the first: right of an upright run, below a level one.
fn labelReach(side: Dir4, label: u32) i32 {
    if (label == 0) return 0;
    return if (side == .north or side == .south) @as(i32, @intCast(label)) + 3 else 2;
}

/// One end of a crossing: its box, the side the layout faces it to, whether it carries a mark,
/// where its other box stands and the ports its box already gives other crossings.
const End = struct {
    np: sketch.NodePlacement,
    want: Dir4,
    marked: bool,
    far: Pt = .{ .x = 0, .y = 0 },
    siblings: []const Sibling = &.{},
    /// Display width of the end label here; 0 for none.
    label: u32 = 0,

    /// Cells next to the port that the line runs straight through and nothing else enters: a
    /// mark and its base; with an end label, the run it stands beside, after a mark the run from
    /// its base and one clear cell.
    fn lead(e: End, side: Dir4) i32 {
        if (e.label == 0) return if (e.marked) 2 else 0;
        const hosts: i32 = if (side == .north or side == .south) 1 else @intCast(e.label);
        return if (e.marked) 1 + hosts + 1 else hosts;
    }

    /// What leaving or reaching the box at `side`, cell `c` costs; null when no line may.
    fn portCost(e: End, g: Grid, side: Dir4, c: i32) ?u32 {
        const rng = corridors.faceRange(e.np.rect, side);
        if (c < rng.lo or c > rng.hi) return null;
        if (e.np.isRule(side, corridors.portOffset(e.np.rect, side, c))) return null;
        const cell = faceCell(e.np.rect, side, c);
        if (g.at(cell).port) return null;
        const out = steps[outward(side)];
        var p = cell;
        for (0..@intCast(@max(1, e.lead(side)))) |_| {
            p = scene.stepPt(p, out);
            if (!g.at(p).blank()) return null;
        }
        const along: scene.Step = if (out.x == 0) .{ .x = 1, .y = 0 } else .{ .x = 0, .y = 1 };
        var cost: u32 = @abs(c - (rng.lo + @divTrunc(rng.hi - rng.lo, 2)));
        for ([2]Pt{ scene.stepPt(cell, along), scene.stepPt(cell, .{ .x = -along.x, .y = -along.y }) }) |beside| {
            if (g.at(beside).port) cost += beside_port_cost;
        }
        if (side != e.want) cost += if (outward(side) == opposite(outward(e.want))) far_side_cost else side_cost;
        for (e.siblings) |sib| {
            if (sib.side != side) continue;
            const mine = coordOn(e.far, side);
            const theirs = coordOn(sib.far, side);
            if ((c < sib.c and mine > theirs) or (c > sib.c and mine < theirs)) cost += order_cost;
            if (sib.c > c and sib.c - c <= labelReach(side, e.label)) cost += label_gap_cost;
            if (c > sib.c and c - sib.c <= labelReach(side, sib.label)) cost += label_gap_cost;
        }
        return cost + step_cost * @as(u32, @intCast(e.lead(side)));
    }

    /// The cell where the free part of the line starts: past the lead.
    fn anchor(e: End, side: Dir4, c: i32) Pt {
        const out = steps[outward(side)];
        const n = e.lead(side) + 1;
        const cell = faceCell(e.np.rect, side, c);
        return .{ .x = cell.x + out.x * n, .y = cell.y + out.y * n };
    }
};

const Job = struct {
    from: End,
    to: End,
    /// Per cluster: the frame holds exactly one end.
    own: []const bool,

    fn frameCost(j: Job, g: Grid, i: usize) u32 {
        return if (j.own[g.frame_of[i]]) own_frame_cost else other_frame_cost;
    }

    /// What entering `q` heading `d` from a cell where `crossed` tells a crossing costs; null when
    /// the cell cannot be entered that way.
    fn enter(j: Job, g: Grid, q: Pt, d: u2, crossed: bool) ?u32 {
        const i = g.index(q) orelse return null;
        const c = g.cells[i];
        const across = d == 1 or d == 3;
        if (c.wall or (if (across) c.along_row else c.along_col)) return null;
        var cost: u32 = step_cost;
        if (!c.blank()) {
            cost += if (c.frame) j.frameCost(g, i) else cross_cost;
            if (crossed) cost += crowd_cost;
        }
        for ([2]u2{ d +% 1, d +% 3 }) |lateral| {
            const n = g.at(scene.stepPt(q, steps[lateral]));
            if (!across and n.box) cost += box_hug_cost else if (!across and n.frame) cost += frame_hug_cost else if (n.wall or (if (across) n.along_row else n.along_col)) cost += hug_cost;
        }
        return cost;
    }
};

/// A cell another line runs through, which a line may only cross.
fn crossesLine(g: Grid, p: Pt) bool {
    const c = g.at(p);
    return !c.wall and !c.frame and (c.along_row or c.along_col);
}

/// What turning at `p` from heading `d` to heading `nd` costs: more when a crossing lies right
/// before or right after the turn, or the turn is taken up against a box.
fn turnCost(g: Grid, p: Pt, d: u2, nd: u2) u32 {
    var cost: u32 = bend_cost;
    if (g.at(scene.stepPt(p, steps[d])).box) cost += box_hug_cost;
    if (crossesLine(g, scene.stepPt(p, steps[opposite(d)]))) cost += tight_cost;
    if (crossesLine(g, scene.stepPt(p, steps[nd]))) cost += tight_cost;
    return cost;
}

fn jobOf(arena: std.mem.Allocator, p: Pending, s: Scene) error{OutOfMemory}!?Job {
    const from = sketch.placementById(s.placements, p.gf) orelse return null;
    const to = sketch.placementById(s.placements, p.gt) orelse return null;
    const own = try arena.alloc(bool, @max(1, s.clusters.len));
    @memset(own, false);
    for (s.clusters, 0..) |c, i| own[i] = holds(c.rect, from.rect) != holds(c.rect, to.rect);
    return .{
        .from = .{ .np = from, .want = p.sides.exit, .marked = p.cross.arrow_from != .none, .far = centre(to.rect), .label = p.cross.end_w[0] },
        .to = .{ .np = to, .want = p.sides.entry, .marked = p.cross.arrow_to != .none, .far = centre(from.rect), .label = p.cross.end_w[1] },
        .own = own,
    };
}

fn centre(r: sketch.Rect) Pt {
    return .{ .x = r.x + @divTrunc(@as(i32, @intCast(r.w)), 2), .y = r.y + @divTrunc(@as(i32, @intCast(r.h)), 2) };
}

/// `job` with the ports the other drawn crossings hold on its two boxes.
fn withSiblings(arena: std.mem.Allocator, job: Job, jobs: []const ?Job, paths: []const sketch.EdgePath, self: usize, only: ?[]const bool) error{OutOfMemory}!Job {
    var out = job;
    for ([2]*End{ &out.from, &out.to }) |end| {
        var sibs: std.ArrayListUnmanaged(Sibling) = .empty;
        for (jobs, paths, 0..) |other, path, i| {
            const o = other orelse continue;
            if (i == self or path.polyline.len < 2) continue;
            if (only) |drawn| if (!drawn[i]) continue;
            for ([2]sketch.Port{ path.port_from, path.port_to }, [2]End{ o.from, o.to }) |port, theirs| {
                if (port.node != end.np.id) continue;
                const base = if (port.side == .north or port.side == .south) end.np.rect.x else end.np.rect.y;
                try sibs.append(arena, .{ .side = port.side, .c = base + @as(i32, @intCast(port.offset)), .far = theirs.far, .label = theirs.label });
            }
        }
        end.siblings = sibs.items;
    }
    return out;
}

fn holds(frame: sketch.Rect, r: sketch.Rect) bool {
    return r.x >= frame.x and r.y >= frame.y and r.right() <= frame.right() and r.bottom() <= frame.bottom();
}

pub const Route = struct {
    poly: []Pt,
    from: sketch.Port,
    to: sketch.Port,
    cost: u32,
};

const no_state = std.math.maxInt(u32);

/// A free cell of the target box: the cell where the line's free part ends, the heading that
/// takes it on into the box, and what the port costs.
const Goal = struct { cell: u32, inward: u2, port: u32, side: Dir4, c: i32 };

const Queued = struct {
    cost: u32,
    state: u32,

    fn order(_: void, a: Queued, b: Queued) std.math.Order {
        return if (a.cost != b.cost) std.math.order(a.cost, b.cost) else std.math.order(a.state, b.state);
    }
};

/// The cheapest line from a free cell of the source box to one of the target box.
fn search(arena: std.mem.Allocator, g: Grid, j: Job) error{OutOfMemory}!?Route {
    const n: usize = @intCast(g.w * g.h * 4);
    if (n == 0) return null;
    const dist = try arena.alloc(u32, n);
    const prev = try arena.alloc(u32, n);
    @memset(dist, no_state);
    @memset(prev, no_state);
    var queue: std.PriorityQueue(Queued, void, Queued.order) = .empty;

    for (std.enums.values(Dir4)) |side| {
        const rng = corridors.faceRange(j.from.np.rect, side);
        var c = rng.lo;
        while (c <= rng.hi) : (c += 1) {
            const cost = j.from.portCost(g, side, c) orelse continue;
            const a = j.from.anchor(side, c);
            const d = outward(side);
            const more = j.enter(g, a, d, false) orelse continue;
            const st = stateOf(g, a, d) orelse continue;
            if (cost + more >= dist[st]) continue;
            dist[st] = cost + more;
            try queue.push(arena, .{ .cost = cost + more, .state = st });
        }
    }
    var goals: std.ArrayListUnmanaged(Goal) = .empty;
    const is_goal = try arena.alloc(bool, n / 4);
    @memset(is_goal, false);
    for (std.enums.values(Dir4)) |side| {
        const rng = corridors.faceRange(j.to.np.rect, side);
        var c = rng.lo;
        while (c <= rng.hi) : (c += 1) {
            const port = j.to.portCost(g, side, c) orelse continue;
            const cell = g.index(j.to.anchor(side, c)) orelse continue;
            is_goal[cell] = true;
            try goals.append(arena, .{ .cell = @intCast(cell), .inward = opposite(outward(side)), .port = port, .side = side, .c = c });
        }
    }

    const seen = try arena.alloc(u32, n / 4);
    @memset(seen, 0);
    var walk: u32 = 0;
    var best: ?struct { cost: u32, state: u32, side: Dir4, c: i32 } = null;
    while (queue.pop()) |top| {
        if (best) |b| if (top.cost > b.cost) break;
        if (top.cost != dist[top.state]) continue;
        const d: u2 = @intCast(top.state % 4);
        const cell = top.state / 4;
        const p: Pt = .{ .x = g.x0 + @as(i32, @intCast(cell % @as(u32, @intCast(g.w)))), .y = g.y0 + @as(i32, @intCast(cell / @as(u32, @intCast(g.w)))) };
        const here = g.cells[cell];
        if (is_goal[cell]) for (goals.items) |goal| {
            if (goal.cell != cell or d == opposite(goal.inward)) continue;
            if (d != goal.inward and !here.blank()) continue;
            const cost = top.cost + goal.port + (if (d != goal.inward) turnCost(g, p, d, goal.inward) else 0);
            const wanted = goal.side == j.to.want;
            if (best != null and cost >= best.?.cost and !(cost == best.?.cost and wanted and best.?.side != j.to.want)) continue;
            walk += 1;
            if (!once(g, j, prev, top.state, goal, seen, walk)) continue;
            best = .{ .cost = cost, .state = top.state, .side = goal.side, .c = goal.c };
        };
        for ([3]u2{ d, d +% 1, d +% 3 }) |nd| {
            if (nd != d and !here.blank()) continue;
            const q = scene.stepPt(p, steps[nd]);
            const more = j.enter(g, q, nd, !here.blank()) orelse continue;
            const cost = top.cost + more + (if (nd != d) turnCost(g, p, d, nd) else 0);
            const st = stateOf(g, q, nd).?;
            if (cost >= dist[st]) continue;
            dist[st] = cost;
            prev[st] = top.state;
            try queue.push(arena, .{ .cost = cost, .state = st });
        }
    }
    const end = best orelse return null;

    var cells: std.ArrayListUnmanaged(Pt) = .empty;
    try cells.append(arena, faceCell(j.to.np.rect, end.side, end.c));
    var st = end.state;
    var first_dir: u2 = 0;
    while (st != no_state) : (st = prev[st]) {
        const cell = st / 4;
        first_dir = @intCast(st % 4);
        try cells.append(arena, .{ .x = g.x0 + @as(i32, @intCast(cell % @as(u32, @intCast(g.w)))), .y = g.y0 + @as(i32, @intCast(cell / @as(u32, @intCast(g.w)))) });
    }
    const a = cells.items[cells.items.len - 1];
    const back = steps[opposite(first_dir)];
    const k = j.from.lead(@enumFromInt(first_dir)) + 1;
    const start: Pt = .{ .x = a.x + back.x * k, .y = a.y + back.y * k };
    try cells.append(arena, start);
    std.mem.reverse(Pt, cells.items);

    var poly: std.ArrayListUnmanaged(Pt) = .empty;
    for (cells.items, 0..) |p, i| {
        if (i > 0 and i + 1 < cells.items.len) {
            const before = cells.items[i - 1];
            const after = cells.items[i + 1];
            if ((before.x == p.x and p.x == after.x) or (before.y == p.y and p.y == after.y)) continue;
        }
        try poly.append(arena, p);
    }
    const from_side: Dir4 = @enumFromInt(first_dir);
    return .{
        .poly = poly.items,
        .from = .{ .node = j.from.np.id, .side = from_side, .offset = corridors.portOffset(j.from.np.rect, from_side, coordOn(start, from_side)) },
        .to = .{ .node = j.to.np.id, .side = end.side, .offset = corridors.portOffset(j.to.np.rect, end.side, end.c) },
        .cost = end.cost,
    };
}

/// Whether the line that reaches `goal` through `state` passes every cell once, its straight
/// cells next to both ports included. `seen` holds the last walk that marked each cell.
fn once(g: Grid, j: Job, prev: []const u32, state: u32, goal: Goal, seen: []u32, walk: u32) bool {
    const w: u32 = @intCast(g.w);
    var st = state;
    var first = state;
    while (st != no_state) : (st = prev[st]) {
        if (seen[st / 4] == walk) return false;
        seen[st / 4] = walk;
        first = st;
    }
    const start: Pt = .{ .x = g.x0 + @as(i32, @intCast((first / 4) % w)), .y = g.y0 + @as(i32, @intCast((first / 4) / w)) };
    const out: u2 = @intCast(first % 4);
    const end: Pt = .{ .x = g.x0 + @as(i32, @intCast(goal.cell % w)), .y = g.y0 + @as(i32, @intCast(goal.cell / w)) };
    for ([2]Pt{ start, end }, [2]u2{ opposite(out), goal.inward }, [2]i32{ j.from.lead(@enumFromInt(out)), j.to.lead(goal.side) }) |from, d, cells| {
        var p = from;
        for (0..@intCast(cells)) |_| {
            p = scene.stepPt(p, steps[d]);
            const i = g.index(p) orelse return false;
            if (seen[i] == walk) return false;
            seen[i] = walk;
        }
    }
    return true;
}

fn stateOf(g: Grid, p: Pt, d: u2) ?u32 {
    return @intCast((g.index(p) orelse return null) * 4 + d);
}

fn coordOn(p: Pt, side: Dir4) i32 {
    return switch (side) {
        .north, .south => p.x,
        .east, .west => p.y,
    };
}

fn sideOf(rect: sketch.Rect, p: Pt, next: Pt) ?Dir4 {
    const d = dirOf(p, next) orelse return null;
    const side: Dir4 = @enumFromInt(d);
    const c = coordOn(p, side);
    const cell = faceCell(rect, side, c);
    return if (cell.x == p.x and cell.y == p.y) side else null;
}

/// Whether run a-b and run c-d share a cell.
fn touch(a: Pt, b: Pt, c: Pt, d: Pt) bool {
    return @max(@min(a.x, b.x), @min(c.x, d.x)) <= @min(@max(a.x, b.x), @max(c.x, d.x)) and
        @max(@min(a.y, b.y), @min(c.y, d.y)) <= @min(@max(a.y, b.y), @max(c.y, d.y));
}

/// What a drawn line costs on the grid of all other ink; null when it breaks a rule the search keeps.
fn costOf(g: Grid, j: Job, poly: []const Pt) ?u32 {
    if (poly.len < 2) return null;
    const n = poly.len;
    const from_side = sideOf(j.from.np.rect, poly[0], poly[1]) orelse return null;
    const to_side = sideOf(j.to.np.rect, poly[n - 1], poly[n - 2]) orelse return null;
    var total = (j.from.portCost(g, from_side, coordOn(poly[0], from_side)) orelse return null) +
        (j.to.portCost(g, to_side, coordOn(poly[n - 1], to_side)) orelse return null);
    var length: i32 = 0;
    for (poly[0 .. n - 1], poly[1..]) |a, b| length += @intCast(@abs(b.x - a.x) + @abs(b.y - a.y));
    const first = j.from.lead(from_side) + 1;
    const last = length - j.to.lead(to_side) - 1;
    if (first > last) return null;

    for (0..n - 1) |i| {
        var k = i + 2;
        while (k + 1 < n) : (k += 1) if (touch(poly[i], poly[i + 1], poly[k], poly[k + 1])) return null;
    }
    var at: i32 = 0;
    var crossed = false;
    for (poly[0 .. n - 1], poly[1..], 0..) |a, b, seg| {
        const d = dirOf(a, b) orelse return null;
        var p = a;
        while (p.x != b.x or p.y != b.y) {
            p = scene.stepPt(p, steps[d]);
            at += 1;
            if (at == length) break;
            const turn = p.x == b.x and p.y == b.y and seg + 2 < n;
            if (at < first or at > last) {
                if (turn) return null;
                continue;
            }
            total += j.enter(g, p, d, crossed) orelse return null;
            crossed = !g.at(p).blank();
            if (turn) {
                if (crossed) return null;
                total += turnCost(g, p, d, dirOf(b, poly[seg + 2]) orelse return null);
            }
        }
    }
    return total;
}

/// Routes every private crossing again: in each of three orders (shortest first, longest first,
/// as declared) one after another, then twice more wherever a cheaper line has opened; the order
/// that leaves the fewest on other ink wins, then the cheapest. A crossing with no clean line
/// keeps the one it had, and so do all when routing again leaves some on other ink and no fewer
/// than before.
pub fn reroute(arena: std.mem.Allocator, pends: []const Pending, paths: []sketch.EdgePath, s: Scene) error{OutOfMemory}!void {
    const jobs = try arena.alloc(?Job, pends.len);
    var private: usize = 0;
    for (pends, jobs) |p, *j| {
        j.* = if (p.cross.private) try jobOf(arena, p, s) else null;
        private += @intFromBool(j.* != null);
    }
    if (private == 0) return;
    const base = try build(arena, s);
    const before = (try tally(arena, base, jobs, paths)).broken;

    var best: ?[]sketch.EdgePath = null;
    var best_tally: Tally = undefined;
    var tried: [3][]const usize = undefined;
    next_order: for ([_]Order{ .short_first, .long_first, .declared }, 0..) |by, k| {
        const order = try arena.alloc(usize, pends.len);
        for (order, 0..) |*o, i| o.* = i;
        if (by != .declared) std.mem.sort(usize, order, Sorting{ .pends = pends, .by = by }, Sorting.lt);
        tried[k] = order;
        for (tried[0..k]) |earlier| if (std.mem.eql(usize, earlier, order) or private == 1) continue :next_order;
        const trial = try arena.dupe(sketch.EdgePath, paths);
        try routeAll(arena, base, jobs, trial, order);
        const t = try tally(arena, base, jobs, trial);
        if (best == null or t.broken < best_tally.broken or (t.broken == best_tally.broken and t.cost < best_tally.cost)) {
            best = trial;
            best_tally = t;
        }
    }
    if (best_tally.broken == 0 or best_tally.broken < before) @memcpy(paths, best.?);
}

const Order = enum { short_first, long_first, declared };

const Sorting = struct {
    pends: []const Pending,
    by: Order,

    fn lt(ctx: Sorting, a: usize, b: usize) bool {
        const sa = span(ctx.pends[a]);
        const sb = span(ctx.pends[b]);
        return if (ctx.by == .short_first) sa < sb else sa > sb;
    }
};

fn routeAll(arena: std.mem.Allocator, base: Grid, jobs: []const ?Job, paths: []sketch.EdgePath, order: []const usize) error{OutOfMemory}!void {
    const drawn = try arena.alloc(bool, paths.len);
    for (drawn, jobs) |*d, j| d.* = j == null;
    for (order) |i| {
        if (jobs[i] == null) continue;
        drawn[i] = true;
        const job = try withSiblings(arena, jobs[i].?, jobs, paths, i, drawn);
        const found = try search(arena, try without(arena, base, paths, i, drawn), job) orelse continue;
        take(&paths[i], found);
    }
    for (0..2) |_| {
        var changed = false;
        for (order) |i| {
            if (jobs[i] == null) continue;
            const g = try without(arena, base, paths, i, null);
            const job = try withSiblings(arena, jobs[i].?, jobs, paths, i, null);
            const found = try search(arena, g, job) orelse continue;
            if (costOf(g, job, paths[i].polyline)) |now| if (found.cost >= now) continue;
            take(&paths[i], found);
            changed = true;
        }
        if (!changed) break;
    }
}

const Tally = struct { broken: usize = 0, cost: u64 = 0 };

/// How many private crossings break a rule against the rest of the drawing, and what the others cost.
fn tally(arena: std.mem.Allocator, base: Grid, jobs: []const ?Job, paths: []const sketch.EdgePath) error{OutOfMemory}!Tally {
    var t: Tally = .{};
    for (jobs, 0..) |job, i| {
        const j = try withSiblings(arena, job orelse continue, jobs, paths, i, null);
        if (costOf(try without(arena, base, paths, i, null), j, paths[i].polyline)) |c| t.cost += c else t.broken += 1;
    }
    return t;
}

fn span(p: Pending) u32 {
    return @intCast(@abs(p.end.x - p.start.x) + @abs(p.end.y - p.start.y));
}

fn take(path: *sketch.EdgePath, r: Route) void {
    path.polyline = r.poly;
    path.port_from = r.from;
    path.port_to = r.to;
}

/// The grid with every crossing's line but `self`'s; `only` limits them to the ones it marks.
fn without(arena: std.mem.Allocator, base: Grid, paths: []const sketch.EdgePath, self: usize, only: ?[]const bool) error{OutOfMemory}!Grid {
    const g = try base.clone(arena);
    for (paths, 0..) |q, i| {
        if (i == self) continue;
        if (only) |o| if (!o[i]) continue;
        g.line(q.polyline);
    }
    return g;
}

test {
    _ = @import("bridge_maze_test.zig");
}
