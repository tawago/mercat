const std = @import("std");
const lattice = @import("../lattice.zig");
const ledger = @import("../base/ledger.zig");
const sketch = @import("../sketch.zig");

/// The edges whose ink lies in a connected piece of line ink that closes on itself. A straight
/// crossing is two pieces, one per axis; box cells end the ink.
pub fn loopEdges(aa: std.mem.Allocator, lat: lattice.Lattice) ![]const ledger.EdgeId {
    const n = lat.cells.len;
    if (n == 0) return &.{};
    const parent = try aa.alloc(u32, 2 * n);
    for (parent, 0..) |*p, i| p.* = @intCast(i);
    const looped = try aa.alloc(bool, 2 * n);
    @memset(looped, false);
    for (0..lat.height) |y| for (0..lat.width) |x| {
        const here = lat.atConst(@intCast(x), @intCast(y));
        if (!isInk(here.*)) continue;
        if (here.neighbours.e and x + 1 < lat.width) {
            const there = lat.atConst(@intCast(x + 1), @intCast(y));
            if (isInk(there.*) and there.neighbours.w) join(parent, looped, part(lat, x, y, false), part(lat, x + 1, y, false));
        }
        if (here.neighbours.s and y + 1 < lat.height) {
            const there = lat.atConst(@intCast(x), @intCast(y + 1));
            if (isInk(there.*) and there.neighbours.n) join(parent, looped, part(lat, x, y, true), part(lat, x, y + 1, true));
        }
    };
    var out: std.ArrayListUnmanaged(ledger.EdgeId) = .empty;
    for (lat.cells, 0..) |c, i| {
        const id = edgeOf(c) orelse continue;
        const hit = looped[find(parent, @intCast(i))] or looped[find(parent, @intCast(n + i))];
        if (hit and !ledger.containsEdge(out.items, id)) try out.append(aa, id);
    }
    return out.items;
}

fn isInk(c: lattice.Cell) bool {
    return edgeOf(c) != null;
}

fn edgeOf(c: lattice.Cell) ?ledger.EdgeId {
    return switch (c.occupant) {
        .edge_segment => |s| s.edge,
        .arrowhead => |h| h.edge,
        else => null,
    };
}

fn split(c: lattice.Cell) bool {
    const m = c.neighbours;
    if (!(m.n and m.e and m.s and m.w)) return false;
    return switch (c.occupant) {
        .edge_segment => |s| s.cohabit != .joined,
        else => false,
    };
}

fn part(lat: lattice.Lattice, x: usize, y: usize, vertical: bool) u32 {
    const i = y * lat.width + x;
    return @intCast(if (split(lat.cells[i]) and vertical) lat.cells.len + i else i);
}

fn find(parent: []u32, a: u32) u32 {
    var r = a;
    while (parent[r] != r) r = parent[r];
    var p = a;
    while (parent[p] != r) {
        const next = parent[p];
        parent[p] = r;
        p = next;
    }
    return r;
}

fn join(parent: []u32, looped: []bool, a: u32, b: u32) void {
    const ra = find(parent, a);
    const rb = find(parent, b);
    if (ra == rb) {
        looped[ra] = true;
        return;
    }
    parent[rb] = ra;
    looped[ra] = looped[ra] or looped[rb];
}

const Pass = enum(u2) { across, along, turn };

const Visit = struct { origin: ledger.EdgeId, pass: Pass };

/// The cells where two declared edges meet other than by crossing straight, unless both carry one
/// share key. `keys` is indexed by declared edge id.
pub fn meets(aa: std.mem.Allocator, s: sketch.Sketch, keys: []const ?u8) !u32 {
    var seen: std.AutoHashMapUnmanaged(sketch.Point, Visit) = .empty;
    var count: u32 = 0;
    for (s.edges) |ep| {
        const pts = ep.polyline;
        if (pts.len < 2 or ep.kind == .invisible) continue;
        const origin = if (ep.origin == std.math.maxInt(ledger.EdgeId)) ep.id else ep.origin;
        for (pts[0 .. pts.len - 1], pts[1..], 0..) |p, q, i| {
            const dx = std.math.sign(q.x - p.x);
            const dy = std.math.sign(q.y - p.y);
            var c = p;
            while (true) : (c = .{ .x = c.x + dx, .y = c.y + dy }) {
                const corner = (c.x == p.x and c.y == p.y and i > 0) or (c.x == q.x and c.y == q.y and i + 2 < pts.len);
                const pass: Pass = if (corner) .turn else if (dy == 0) .across else .along;
                const got = try seen.getOrPut(aa, c);
                if (!got.found_existing) {
                    got.value_ptr.* = .{ .origin = origin, .pass = pass };
                } else if (got.value_ptr.origin != origin) {
                    const other = got.value_ptr.*;
                    const crossing = pass != .turn and other.pass != .turn and pass != other.pass;
                    if (!crossing and !sameKey(keys, origin, other.origin)) count += 1;
                }
                if (c.x == q.x and c.y == q.y) break;
            }
        }
    }
    return count;
}

fn sameKey(keys: []const ?u8, a: ledger.EdgeId, b: ledger.EdgeId) bool {
    if (a >= keys.len or b >= keys.len) return false;
    return keys[a] != null and keys[a] == keys[b];
}

/// The heads and end marks that point at no box.
pub fn strayHeads(lat: lattice.Lattice) u32 {
    var count: u32 = 0;
    for (lat.cells, 0..) |c, i| switch (c.occupant) {
        .arrowhead => |h| {
            const x: i64 = @intCast(i % lat.width);
            const y: i64 = @intCast(i / lat.width);
            const tx = x + @as(i64, switch (h.dir) {
                .east => 1,
                .west => -1,
                else => 0,
            });
            const ty = y + @as(i64, switch (h.dir) {
                .south => 1,
                .north => -1,
                else => 0,
            });
            const boxed = tx >= 0 and ty >= 0 and tx < lat.width and ty < lat.height and switch (lat.cells[@intCast(ty * lat.width + tx)].occupant) {
                .node_border, .node_interior => true,
                else => false,
            };
            count += @intFromBool(!boxed);
        },
        else => {},
    };
    return count;
}
