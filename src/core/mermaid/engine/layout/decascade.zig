const std = @import("std");
const sugiyama = @import("sugiyama.zig");
const NodeGeom = @import("node_geom.zig").NodeGeom;

const MIN_DRIFT: i32 = 4;
const COLLISION_GAP: i32 = 2;
const none = std.math.maxInt(i32);

pub const CorridorDrop = struct { gap: u32, rows: u32 };

pub fn deCascade(a: std.mem.Allocator, geom: []NodeGeom, lg: sugiyama.LayeredGraph) error{OutOfMemory}!?CorridorDrop {
    if (lg.layers.len < 3) return null;
    var margin: i32 = none;
    for (lg.nodes, geom) |ln, g| {
        if (ln == .real) margin = @min(margin, g.x);
    }
    if (margin == none) return null;
    var seed: ?u32 = null;
    var best_drift: i32 = MIN_DRIFT;
    for (0..lg.layers.len) |li| {
        const only = soleReal(lg, li) orelse continue;
        if (geom[only].x - margin <= best_drift) continue;
        best_drift = geom[only].x - margin;
        seed = only;
    }
    var head = seed orelse return null;
    while (sole(lg, head, .parent)) |p| {
        if (geom[p].layer + 1 != geom[head].layer or soleReal(lg, geom[p].layer) == null or sole(lg, p, .child) == null) break;
        head = p;
    }
    if (sole(lg, head, .parent) == null) return null;
    const lo = geom[head].layer;
    const in_unit = try a.alloc(bool, lg.nodes.len);
    defer a.free(in_unit);
    @memset(in_unit, false);
    var stack: std.ArrayListUnmanaged(u32) = .empty;
    defer stack.deinit(a);
    var cur = head;
    while (true) {
        in_unit[cur] = true;
        try stack.append(a, cur);
        const next = sole(lg, cur, .child) orelse break;
        if (soleReal(lg, geom[next].layer) == null or geom[next].layer != geom[cur].layer + 1) break;
        cur = next;
    }
    if (geom[cur].layer <= lo) return null;
    while (stack.pop()) |node| for (lg.edges) |e| {
        if (e.from != node or e.reversed or in_unit[e.to] or geom[e.to].layer < lo) continue;
        in_unit[e.to] = true;
        try stack.append(a, e.to);
    };
    var unit_min: i32 = none;
    for (lg.nodes, geom, in_unit) |ln, g, in| {
        if (ln == .real and in) unit_min = @min(unit_min, g.x);
    }
    if (unit_min == none) return null;
    var delta = margin - unit_min;
    if (delta >= 0) return null;
    var floor: i32 = std.math.minInt(i32);
    for (lg.nodes, geom, in_unit) |ln, g, in| {
        if (ln != .real or !in) continue;
        for (lg.layers[g.layer]) |j| {
            if (lg.nodes[j] == .real and !in_unit[j] and geom[j].x < g.x) floor = @max(floor, geom[j].right() + COLLISION_GAP - g.x);
        }
    }
    delta = @max(delta, floor);
    if (delta >= 0) return null;
    for (geom, in_unit) |*g, in| {
        if (in) g.x += delta;
    }
    if (lo == 0) return null;
    const head_port = geom[head].centerX();
    var needs_corridor = false;
    var fork_layer_h: u32 = 0;
    for (lg.layers[lo - 1]) |idx| {
        if (lg.nodes[idx] != .real or in_unit[idx]) continue;
        if (geom[idx].x <= head_port and head_port <= geom[idx].right()) needs_corridor = true;
        fork_layer_h = @max(fork_layer_h, geom[idx].h);
    }
    return if (needs_corridor and fork_layer_h > 0) .{ .gap = lo - 1, .rows = fork_layer_h } else null;
}

fn soleReal(lg: sugiyama.LayeredGraph, li: usize) ?u32 {
    if (li >= lg.layers.len) return null;
    var found: ?u32 = null;
    for (lg.layers[li]) |idx| {
        if (lg.nodes[idx] != .real) continue;
        if (found != null) return null;
        found = idx;
    }
    return found;
}

fn sole(lg: sugiyama.LayeredGraph, idx: u32, side: enum { parent, child }) ?u32 {
    var found: ?u32 = null;
    for (lg.edges) |e| {
        if ((if (side == .parent) e.to else e.from) != idx or e.reversed) continue;
        if (found != null) return null;
        found = if (side == .parent) e.from else e.to;
    }
    return found;
}
