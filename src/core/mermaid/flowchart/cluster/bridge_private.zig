//! Private crossings, those of a graph that refuses shared ink: ports in the order their lines head
//! and jog rows that keep their runs from crossing.

const std = @import("std");
const sketch = @import("../sketch.zig");
const types = @import("bridge_types.zig");
const corridors = @import("corridors.zig");

const Pending = types.Pending;
const Pt = sketch.Point;

const End = struct { pend: usize, exit: bool };

fn nodeOf(p: Pending, exit: bool) sketch.NodeId {
    return if (exit) p.gf else p.gt;
}

fn sideOf(p: Pending, exit: bool) sketch.Dir4 {
    return if (exit) p.sides.exit else p.sides.entry;
}

fn portOf(p: *Pending, exit: bool) *Pt {
    return if (exit) &p.start else &p.end;
}

pub fn faceCoord(p: Pt, side: sketch.Dir4) i32 {
    return switch (side) {
        .north, .south => p.x,
        .east, .west => p.y,
    };
}

fn sortable(p: Pending) bool {
    return p.cross.private and p.vertical();
}

/// At each box face whose private crossings are all drawn as one elbow, `elbow(p)` telling which
/// are, they trade ports so that their order along the face is the order of their far ports. A tie
/// keeps its order.
pub fn sortPorts(
    arena: std.mem.Allocator,
    pends: []Pending,
    placements: []const sketch.NodePlacement,
    ctx: anytype,
    comptime elbow: fn (@TypeOf(ctx), Pending) bool,
) error{OutOfMemory}!bool {
    var moved = false;
    for (0..2) |_| {
        var done: std.AutoHashMapUnmanaged(End, void) = .empty;
        for (pends, 0..) |p, i| for ([2]bool{ true, false }) |exit| {
            if (!sortable(p) or done.contains(.{ .pend = i, .exit = exit })) continue;
            var group: std.ArrayListUnmanaged(End) = .empty;
            var all_elbows = true;
            for (pends, 0..) |q, j| for ([2]bool{ true, false }) |qe| {
                if (!sortable(q) or nodeOf(q, qe) != nodeOf(p, exit) or sideOf(q, qe) != sideOf(p, exit)) continue;
                all_elbows = all_elbows and elbow(ctx, q);
                try group.append(arena, .{ .pend = j, .exit = qe });
                try done.put(arena, .{ .pend = j, .exit = qe }, {});
            };
            if (all_elbows and try reassign(arena, pends, placements, group.items)) moved = true;
        };
    }
    return moved;
}

fn reassign(
    arena: std.mem.Allocator,
    pends: []Pending,
    placements: []const sketch.NodePlacement,
    group: []const End,
) error{OutOfMemory}!bool {
    if (group.len < 2) return false;
    const side = sideOf(pends[group[0].pend], group[0].exit);
    const np = sketch.placementById(placements, nodeOf(pends[group[0].pend], group[0].exit)) orelse return false;
    const Keyed = struct { end: End, far: i32, at: i32 };
    const keyed = try arena.alloc(Keyed, group.len);
    const cells = try arena.alloc(i32, group.len);
    for (group, keyed, cells) |e, *k, *c| {
        c.* = faceCoord(portOf(&pends[e.pend], e.exit).*, side);
        const p = pends[e.pend];
        k.* = .{ .end = e, .far = faceCoord(if (e.exit) p.end else p.start, sideOf(p, !e.exit)), .at = c.* };
    }
    std.mem.sort(i32, cells, {}, std.sort.asc(i32));
    std.mem.sort(Keyed, keyed, {}, struct {
        fn lt(_: void, a: Keyed, b: Keyed) bool {
            return if (a.far != b.far) a.far < b.far else a.at < b.at;
        }
    }.lt);
    var moved = false;
    for (keyed, cells) |k, c| {
        if (k.at == c) continue;
        moved = true;
        const p = &pends[k.end.pend];
        corridors.slide(portOf(p, k.end.exit), side, c);
        const off = corridors.portOffset(np.rect, side, c);
        if (k.end.exit) p.off_from = off else p.off_to = off;
        p.resetJog();
    }
    return moved;
}

const Upright = struct { top: Pt, bottom: Pt };

fn upright(p: Pending) Upright {
    return if (p.start.y < p.end.y) .{ .top = p.start, .bottom = p.end } else .{ .top = p.end, .bottom = p.start };
}

fn sameFrames(a: Pending, b: Pending) bool {
    return (a.from_frame == b.from_frame and a.to_frame == b.to_frame) or
        (a.from_frame == b.to_frame and a.to_frame == b.from_frame);
}

/// Private crossings between the same two frames trade jog rows so that no crossing's upright run
/// meets another's jog: one whose upper port sits under another's jog turns above it, one whose
/// lower port sits under it turns below it.
pub fn orderJogs(arena: std.mem.Allocator, pends: []Pending) error{OutOfMemory}!void {
    const done = try arena.alloc(bool, pends.len);
    for (pends, done) |p, *d| d.* = !(sortable(p) and p.jog != null);
    for (0..pends.len) |i| {
        if (done[i]) continue;
        var group: std.ArrayListUnmanaged(usize) = .empty;
        for (i..pends.len) |j| if (!done[j] and sameFrames(pends[i], pends[j])) {
            done[j] = true;
            try group.append(arena, j);
        };
        try orderGroup(arena, pends, group.items);
    }
}

fn orderGroup(arena: std.mem.Allocator, pends: []Pending, group: []const usize) error{OutOfMemory}!void {
    if (group.len < 2) return;
    const rows = try arena.alloc(i32, group.len);
    for (group, rows) |g, *r| r.* = pends[g].jog.?;
    std.mem.sort(i32, rows, {}, std.sort.asc(i32));
    for (group) |g| {
        const u = upright(pends[g]);
        if (rows[0] <= u.top.y or rows[rows.len - 1] >= u.bottom.y) return;
    }
    const placed = try arena.alloc(bool, group.len);
    @memset(placed, false);
    const order = try arena.alloc(usize, group.len);
    for (order) |*slot| {
        var pick: ?usize = null;
        for (group, 0..) |g, k| {
            if (placed[k] or !free(pends, group, placed, k)) continue;
            if (pick == null or pends[g].jog.? < pends[group[pick.?]].jog.?) pick = k;
        }
        slot.* = pick orelse return;
        placed[pick.?] = true;
    }
    for (order, rows) |k, r| pends[group[k]].jog = r;
}

fn within(x: i32, a: i32, b: i32) bool {
    return x >= @min(a, b) and x <= @max(a, b);
}

/// Whether crossing `a` must turn above crossing `b`: `a`'s upper port column lies on `b`'s jog,
/// or `b`'s lower port column lies on `a`'s.
fn above(a: Pending, b: Pending) bool {
    const ua = upright(a);
    const ub = upright(b);
    return within(ua.top.x, ub.top.x, ub.bottom.x) or within(ub.bottom.x, ua.top.x, ua.bottom.x);
}

/// No unplaced crossing of the group must turn above crossing `k`.
fn free(pends: []const Pending, group: []const usize, placed: []const bool, k: usize) bool {
    for (group, 0..) |g, o| {
        if (o == k or placed[o]) continue;
        if (above(pends[g], pends[group[k]])) return false;
    }
    return true;
}

test {
    _ = @import("bridge_private_test.zig");
}
