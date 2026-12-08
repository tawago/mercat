const std = @import("std");
const sg = @import("../sem_graph.zig");
const sugiyama = @import("sugiyama.zig");
const fan_mod = @import("fan.zig");
const NodeGeom = @import("node_geom.zig").NodeGeom;

pub fn spread(a: std.mem.Allocator, graph: sg.SemGraph, geom: []NodeGeom, lg: sugiyama.LayeredGraph, h_spacing: u32, compact: bool) error{OutOfMemory}!void {
    const gaps: Gaps = .{ .base = h_spacing, .room = if (h_spacing == 0) try faceRoom(a, graph, lg) else &.{} };
    for (lg.layers) |row| {
        var cursor: i32 = 0;
        for (row, 0..) |idx, k| {
            geom[idx].x = cursor;
            cursor += @as(i32, @intCast(geom[idx].w)) + gaps.after(row, k);
        }
    }
    try sweep(a, graph, geom, lg, gaps, .down, compact);
    try sweep(a, graph, geom, lg, gaps, .up, compact);
    normalizeX(geom);
    try sweep(a, graph, geom, lg, gaps, .down, compact);
    normalizeX(geom);
}

const room_before: u2 = 1;
const room_after: u2 = 2;

pub const Gaps = struct {
    base: u32,
    room: []const u2 = &.{},

    fn after(g: Gaps, row: []const u32, k: usize) i32 {
        var gap: i32 = @intCast(g.base);
        if (g.room.len != 0 and k + 1 < row.len and (g.room[row[k]] & room_after != 0 or g.room[row[k + 1]] & room_before != 0)) gap += 1;
        return gap;
    }
};

fn faceRoom(a: std.mem.Allocator, graph: sg.SemGraph, lg: sugiyama.LayeredGraph) error{OutOfMemory}![]const u2 {
    const room = try a.alloc(u2, lg.nodes.len);
    @memset(room, 0);
    for (lg.edges) |e| {
        if (!e.reversed) continue;
        const bit: u2 = if (std.mem.indexOfScalar(sg.EdgeId, lg.upper_back_edges, e.edge) != null) room_before else room_after;
        room[e.from] |= bit;
        room[e.to] |= bit;
    }
    for (graph.edges) |e| if (e.from == e.to) {
        if (lg.real_index.get(e.from)) |v| room[v] |= room_after;
    };
    return room;
}

pub const SweepDir = enum { down, up };

pub fn sweep(a: std.mem.Allocator, graph: sg.SemGraph, geom: []NodeGeom, lg: sugiyama.LayeredGraph, gaps: Gaps, dir: SweepDir, compact: bool) error{OutOfMemory}!void {
    const n = lg.layers.len;
    if (n >= 2) for (0..n) |k| try centerLayer(a, graph, geom, lg, lg.layers[if (dir == .down) k else n - 1 - k], gaps, dir, compact);
}

fn centerLayer(a: std.mem.Allocator, graph: sg.SemGraph, geom: []NodeGeom, lg: sugiyama.LayeredGraph, row: []const u32, gaps: Gaps, dir: SweepDir, compact: bool) error{OutOfMemory}!void {
    if (row.len == 0) return;
    const desired = try a.alloc(i32, row.len);
    defer a.free(desired);
    const down = dir == .down;
    for (row, desired) |idx, *want| {
        want.* = fan_mod.fanInCentroid(geom, lg, idx) orelse blk: {
            var sum: i64 = 0;
            var n: u32 = 0;
            for (lg.edges) |e| {
                const far = if (down) e.from else e.to;
                if ((if (down) e.to else e.from) != idx or (if (down) geom[far].layer + 1 != geom[idx].layer else geom[far].layer != geom[idx].layer + 1)) continue;
                sum += geom[far].centerX();
                n += 1;
            }
            break :blk if (n == 0) geom[idx].centerX() else @intCast(@divTrunc(sum, @as(i64, @intCast(n))));
        };
    }
    var cursor: i32 = std.math.minInt(i32) / 2;
    for (row, 0..) |idx, k| {
        const w_i: i32 = @intCast(geom[idx].w);
        geom[idx].x = @max(desired[k] - @divTrunc(w_i, 2), cursor);
        cursor = geom[idx].x + w_i + gaps.after(row, k);
    }
    if (compact and !rowHasLabeledIncomingEdge(graph, geom, lg, row)) centerRunOnDesired(geom, lg, row, desired);
}

pub fn rowHasLabeledIncomingEdge(graph: sg.SemGraph, geom: []const NodeGeom, lg: sugiyama.LayeredGraph, row: []const u32) bool {
    for (row) |idx| {
        if (geom[idx].layer == 0) continue;
        for (lg.edges) |e| {
            if (e.to != idx or e.reversed or geom[e.from].layer + 1 != geom[idx].layer) continue;
            if ((graph.edgeById(e.edge) orelse continue).labelText() != null) return true;
        }
    }
    return false;
}

fn centerRunOnDesired(geom: []NodeGeom, lg: sugiyama.LayeredGraph, row: []const u32, desired: []const i32) void {
    var sum: i64 = 0;
    var n: i64 = 0;
    var min_x: i32 = std.math.maxInt(i32);
    for (row, desired) |idx, want| {
        min_x = @min(min_x, geom[idx].x);
        if (lg.nodes[idx] != .real) continue;
        sum += want - geom[idx].centerX();
        n += 1;
    }
    if (n == 0) return;
    var delta: i32 = @intCast(@divTrunc(sum, n));
    if (delta != 0 and min_x + delta < 0) delta = -min_x;
    for (row) |idx| geom[idx].x += delta;
}

pub fn normalizeX(geom: []NodeGeom) void {
    if (geom.len == 0) return;
    var min_x: i32 = geom[0].x;
    for (geom) |g| min_x = @min(min_x, g.x);
    for (geom) |*g| g.x -= min_x;
}

pub fn centersX(a: std.mem.Allocator, geom: []const NodeGeom) error{OutOfMemory}![]i32 {
    const cx = try a.alloc(i32, geom.len);
    for (geom, cx) |g, *x| x.* = g.centerX();
    return cx;
}
