const std = @import("std");
const Sets = @import("prim").geom.Sets;
const sg = @import("../sem_graph.zig");
const sugiyama = @import("sugiyama.zig");
const NodeGeom = @import("node_geom.zig").NodeGeom;

pub const COMPONENT_GAP: i32 = 4;

pub fn packComponents(a: std.mem.Allocator, graph: sg.SemGraph, geom: []NodeGeom, lg: sugiyama.LayeredGraph) error{OutOfMemory}!void {
    const n = lg.nodes.len;
    if (n == 0) return;
    const sets = try Sets.init(a, n);
    defer a.free(sets.parent);
    for (graph.edges) |e| {
        _ = sets.join(lg.real_index.get(e.from) orelse continue, lg.real_index.get(e.to) orelse continue, .lower);
    }
    for (lg.nodes, 0..) |ln, i| switch (ln) {
        .virtual => |v| if (graph.edgeById(v.edge)) |e| {
            if (lg.real_index.get(e.from)) |fi| _ = sets.join(@intCast(i), fi, .lower);
        },
        .real => {},
    };
    var roots: std.ArrayListUnmanaged(u32) = .empty;
    defer roots.deinit(a);
    const min_x = try a.alloc(i32, 2 * n);
    defer a.free(min_x);
    const max_x = min_x[n..];
    @memset(min_x[0..n], std.math.maxInt(i32));
    @memset(max_x, std.math.minInt(i32));
    for (lg.nodes, geom, 0..) |ln, g, i| {
        if (ln != .real) continue;
        const r = sets.find(@intCast(i));
        if (min_x[r] == std.math.maxInt(i32)) try roots.append(a, r);
        min_x[r] = @min(min_x[r], g.x);
        max_x[r] = @max(max_x[r], g.right());
    }
    if (roots.items.len < 2) return;
    std.sort.pdq(u32, roots.items, @as([]const i32, min_x), struct {
        fn less(xs: []const i32, lhs: u32, rhs: u32) bool {
            return if (xs[lhs] != xs[rhs]) xs[lhs] < xs[rhs] else lhs < rhs;
        }
    }.less);
    const delta = try a.alloc(i32, n);
    defer a.free(delta);
    @memset(delta, 0);
    var cursor: i32 = min_x[roots.items[0]];
    for (roots.items) |r| {
        delta[r] = cursor - min_x[r];
        cursor += max_x[r] - min_x[r] + COMPONENT_GAP;
    }
    for (geom, 0..) |*g, i| g.x += delta[sets.find(@intCast(i))];
}
