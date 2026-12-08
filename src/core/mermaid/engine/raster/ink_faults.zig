const std = @import("std");
const lattice = @import("../lattice.zig");
const ledger = @import("../base/ledger.zig");
const sharing_mod = @import("../base/sharing.zig");
const sketch = @import("../sketch.zig");

pub const ArrowBaseCounts = struct {
    violations: u32 = 0,
    lateral_arms: u32 = 0,
    crossed_base: u32 = 0,
    bent_edge: ?lattice.EdgeId = null,
};

fn shares(sharing: sharing_mod.Sharing, edge: lattice.EdgeId) bool {
    for (sharing.bundles) |b| if (ledger.containsEdge(b.members, edge)) return true;
    for (sharing.realized.selected_bundles) |sel| if (ledger.containsEdge(sel.members, edge)) return true;
    return false;
}

fn pointOf(lat: lattice.Lattice, i: usize) sketch.Point {
    return .{ .x = @intCast(i % lat.width), .y = @intCast(i / lat.width) };
}

pub fn arrowBases(lat: lattice.Lattice, sharing: sharing_mod.Sharing) ArrowBaseCounts {
    var counts: ArrowBaseCounts = .{};
    for (lat.cells, 0..) |cell, i| {
        if (cell.occupant != .arrowhead) continue;
        const head = cell.occupant.arrowhead;
        counts.lateral_arms += @popCount(cell.neighbours.without(lattice.Neighbours.line(head.dir)).toMask());
        const base = lat.cell(pointOf(lat, i).step(head.dir.reverse())) orelse {
            counts.violations += 1;
            continue;
        };
        const text = base.occupant == .label_char or base.occupant == .label_cont;
        const run = base.occupant == .edge_segment;
        if (!text and !base.neighbours.has(head.dir)) counts.violations += 1;
        if (run and base.occupant.edge_segment.cohabit == .crossed) counts.crossed_base += 1;
        const straight = run and base.neighbours.along(!head.dir.vertical());
        if (!straight and counts.bent_edge == null and shares(sharing, head.edge)) counts.bent_edge = head.edge;
    }
    return counts;
}

pub fn loopEdges(aa: std.mem.Allocator, lat: lattice.Lattice) ![]const ledger.EdgeId {
    const n = lat.cells.len;
    if (n == 0) return &.{};
    const parent = try sketch.geom.Sets.init(aa, 2 * n);
    const looped = try aa.alloc(bool, 2 * n);
    @memset(looped, false);
    for (0..lat.height) |y| for (0..lat.width) |x| {
        const here = lat.atConst(@intCast(x), @intCast(y));
        if (edgeOf(here.*) == null) continue;
        if (here.neighbours.e and x + 1 < lat.width) {
            const there = lat.atConst(@intCast(x + 1), @intCast(y));
            if (edgeOf(there.*) != null and there.neighbours.w) join(parent, looped, part(lat, x, y, false), part(lat, x + 1, y, false));
        }
        if (here.neighbours.s and y + 1 < lat.height) {
            const there = lat.atConst(@intCast(x), @intCast(y + 1));
            if (edgeOf(there.*) != null and there.neighbours.n) join(parent, looped, part(lat, x, y, true), part(lat, x, y + 1, true));
        }
    };
    var out: std.ArrayListUnmanaged(ledger.EdgeId) = .empty;
    for (lat.cells, 0..) |c, i| {
        const id = edgeOf(c) orelse continue;
        const hit = looped[parent.find(@intCast(i))] or looped[parent.find(@intCast(n + i))];
        if (hit and !ledger.containsEdge(out.items, id)) try out.append(aa, id);
    }
    return out.items;
}

fn edgeOf(c: lattice.Cell) ?ledger.EdgeId {
    return switch (c.occupant) {
        .edge_segment => |s| s.edge,
        .arrowhead => |h| h.edge,
        else => null,
    };
}

fn part(lat: lattice.Lattice, x: usize, y: usize, vertical: bool) u32 {
    const i = y * lat.width + x;
    const c = lat.cells[i];
    const split = c.neighbours.toMask() == 0b1111 and c.occupant == .edge_segment and c.occupant.edge_segment.cohabit != .joined;
    return @intCast(if (split and vertical) lat.cells.len + i else i);
}

fn join(parent: sketch.geom.Sets, looped: []bool, a: u32, b: u32) void {
    const rb = parent.find(b);
    if (parent.join(a, b, .first)) |ra| {
        looped[ra] = looped[ra] or looped[rb];
    } else looped[rb] = true;
}

const Pass = enum(u2) { across, along, turn };

const Visit = struct { origin: ledger.EdgeId, pass: Pass };

pub fn meets(aa: std.mem.Allocator, s: sketch.Sketch, keys: []const ?u8) !u32 {
    var seen: std.AutoHashMapUnmanaged(sketch.Point, Visit) = .empty;
    var count: u32 = 0;
    for (s.edges) |ep| {
        const pts = ep.polyline;
        if (pts.len < 2 or ep.kind == .invisible) continue;
        const origin = ep.declaredId();
        for (pts[0 .. pts.len - 1], pts[1..], 0..) |p, q, i| {
            var walk = sketch.geom.cells(p, q);
            while (walk.next()) |c| {
                const corner = (c.eql(p) and i > 0) or (c.eql(q) and i + 2 < pts.len);
                const pass: Pass = if (corner) .turn else if (p.y == q.y) .across else .along;
                const got = try seen.getOrPut(aa, c);
                if (!got.found_existing) {
                    got.value_ptr.* = .{ .origin = origin, .pass = pass };
                } else if (got.value_ptr.origin != origin) {
                    const other = got.value_ptr.*;
                    const crossing = pass != .turn and other.pass != .turn and pass != other.pass;
                    const same_key = origin < keys.len and other.origin < keys.len and keys[origin] != null and keys[origin] == keys[other.origin];
                    if (!crossing and !same_key) count += 1;
                }
            }
        }
    }
    return count;
}

pub fn strayHeads(lat: lattice.Lattice) u32 {
    var count: u32 = 0;
    for (lat.cells, 0..) |c, i| {
        if (c.occupant != .arrowhead) continue;
        const box = lat.cell(pointOf(lat, i).step(c.occupant.arrowhead.dir));
        count += @intFromBool(box == null or (box.?.occupant != .node_border and box.?.occupant != .node_interior));
    }
    return count;
}

test {
    _ = @import("ink_faults_test.zig");
}
