const std = @import("std");
const sugiyama = @import("sugiyama.zig");
const fan = @import("fan.zig");
const NodeGeom = @import("node_geom.zig").NodeGeom;

pub fn reflowWideRanks(lg: sugiyama.LayeredGraph, geom: []NodeGeom, budget: u32, h_spacing: u32, v_spacing: u32) void {
    for (lg.layers) |layer| {
        var buf: [256]u32 = undefined;
        var count: usize = 0;
        for (layer) |idx| if (lg.nodes[idx] == .real and count < buf.len) {
            buf[count] = idx;
            count += 1;
        };
        const reals = buf[0..count];
        if (count < 2 or wrappedByFan(lg, reals)) continue;
        std.mem.sort(u32, reals, @as([]const NodeGeom, geom), struct {
            fn lt(g: []const NodeGeom, x: u32, y: u32) bool {
                return if (g[x].x != g[y].x) g[x].x < g[y].x else x < y;
            }
        }.lt);
        var lo: i32 = std.math.maxInt(i32);
        var hi: i32 = std.math.minInt(i32);
        var max_w: u32 = 0;
        var max_h: u32 = 0;
        var base_y: i32 = std.math.maxInt(i32);
        for (reals) |idx| {
            const g = geom[idx];
            max_w = @max(max_w, g.w);
            max_h = @max(max_h, g.h);
            lo = @min(lo, g.x);
            hi = @max(hi, g.right());
            base_y = @min(base_y, g.y);
        }
        if (@max(0, hi - lo) <= budget) continue;
        const n: u32 = @intCast(count);
        const grid = rowWidth(reals, geom, h_spacing) > budget - budget / 8;
        const cols: u32 = if (grid) @min(n - 1, @max(1, if (max_w + h_spacing == 0) 1 else (budget + h_spacing) / (max_w + h_spacing))) else n;
        const row_step = fan.rowStep(max_h, v_spacing);
        if (grid) for (geom) |*g| {
            if (g.y > base_y) g.y += @as(i32, @intCast((n + cols - 1) / cols - 1)) * row_step;
        };
        var at: u32 = 0;
        while (at < n) : (at += cols) {
            const row = reals[at..@min(at + cols, n)];
            var cursor = @divTrunc(lo + hi, 2) - @divTrunc(@as(i32, @intCast(rowWidth(row, geom, h_spacing))), 2);
            for (row) |idx| {
                geom[idx].x = cursor;
                if (grid) geom[idx].y = base_y + @as(i32, @intCast(at / cols)) * row_step;
                cursor += @intCast(geom[idx].w + h_spacing);
            }
        }
    }
}

fn rowWidth(row: []const u32, geom: []const NodeGeom, gap: u32) u32 {
    var w: u32 = 0;
    for (row, 0..) |idx, i| w += geom[idx].w + (if (i + 1 < row.len) gap else 0);
    return w;
}

fn wrappedByFan(lg: sugiyama.LayeredGraph, reals: []const u32) bool {
    var roots = true;
    var leaves = true;
    for (lg.edges) |e| if (!e.reversed) {
        roots = roots and std.mem.indexOfScalar(u32, reals, e.to) == null;
        leaves = leaves and std.mem.indexOfScalar(u32, reals, e.from) == null;
    };
    return (roots and leaves) or (roots and sharedNeighbour(lg, reals, false)) or (leaves and sharedNeighbour(lg, reals, true));
}

fn sharedNeighbour(lg: sugiyama.LayeredGraph, reals: []const u32, parent: bool) bool {
    var common: ?u32 = null;
    for (reals) |idx| {
        var sole: ?u32 = null;
        for (lg.edges) |e| {
            if (e.reversed or (if (parent) e.to else e.from) != idx) continue;
            const other = if (parent) e.from else e.to;
            if ((sole orelse other) != other) return false;
            sole = other;
        }
        if (sole == null or (common orelse sole.?) != sole.?) return false;
        common = sole;
    }
    return common != null;
}
