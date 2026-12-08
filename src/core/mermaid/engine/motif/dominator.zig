const std = @import("std");
pub const DomTree = struct { children: []const []const u32, roots: []const u32 };

pub fn compute(a: std.mem.Allocator, n: usize, edges_in: []const [2]u32) error{OutOfMemory}!DomTree {
    if (n == 0) return .{ .children = &.{}, .roots = &.{} };
    const edges = try a.dupe([2]u32, edges_in);
    try reverseBackEdges(a, n, edges);
    const r: u32 = @intCast(n);
    const succ = try a.alloc(std.ArrayListUnmanaged(u32), n + 1);
    const pred = try a.alloc(std.ArrayListUnmanaged(u32), n + 1);
    @memset(succ, .empty);
    @memset(pred, .empty);
    for (edges) |e| {
        try succ[e[0]].append(a, e[1]);
        try pred[e[1]].append(a, e[0]);
    }
    for (0..n) |v| if (pred[v].items.len == 0) {
        try succ[r].append(a, @intCast(v));
        try pred[v].append(a, r);
    };
    const seen = try a.alloc(bool, n + 1);
    var post: std.ArrayListUnmanaged(u32) = .empty;
    while (true) {
        @memset(seen, false);
        post.clearRetainingCapacity();
        try postOrder(a, succ, seen, &post, r);
        const lost = std.mem.indexOfScalar(bool, seen[0..n], false) orelse break;
        try succ[r].append(a, @intCast(lost));
        try pred[lost].append(a, r);
    }
    std.mem.reverse(u32, post.items);
    const rpo_pos = try a.alloc(u32, n + 1);
    for (post.items, 0..) |v, i| rpo_pos[v] = @intCast(i);
    const UNSET: u32 = std.math.maxInt(u32) - 1;
    const idom = try a.alloc(u32, n + 1);
    @memset(idom, UNSET);
    idom[r] = r;
    var changed = true;
    while (changed) {
        changed = false;
        for (post.items) |v| {
            if (v == r) continue;
            var new_idom: u32 = UNSET;
            for (pred[v].items) |p| {
                if (idom[p] != UNSET) new_idom = if (new_idom == UNSET) p else intersect(idom, rpo_pos, p, new_idom);
            }
            if (new_idom != UNSET and idom[v] != new_idom) {
                idom[v] = new_idom;
                changed = true;
            }
        }
    }
    const kids = try a.alloc(std.ArrayListUnmanaged(u32), n + 1);
    @memset(kids, .empty);
    for (0..n) |v| try kids[idom[v]].append(a, @intCast(v));
    const children = try a.alloc([]const u32, n);
    for (children, kids[0..n]) |*c, k| c.* = k.items;
    return .{ .children = children, .roots = kids[r].items };
}

fn intersect(idom: []const u32, rpo_pos: []const u32, x: u32, y: u32) u32 {
    var f1 = x;
    var f2 = y;
    while (f1 != f2) {
        while (rpo_pos[f1] > rpo_pos[f2]) f1 = idom[f1];
        while (rpo_pos[f2] > rpo_pos[f1]) f2 = idom[f2];
    }
    return f1;
}

fn reverseBackEdges(a: std.mem.Allocator, n: usize, edges: [][2]u32) error{OutOfMemory}!void {
    const out = try a.alloc(std.ArrayListUnmanaged(u32), n);
    @memset(out, .empty);
    for (edges, 0..) |e, i| try out[e[0]].append(a, @intCast(i));
    const state = try a.alloc(enum { white, gray, black }, n);
    @memset(state, .white);
    const reversed = try a.alloc(bool, edges.len);
    @memset(reversed, false);
    const Dfs = struct {
        fn visit(outs: []const std.ArrayListUnmanaged(u32), es: []const [2]u32, st: anytype, rev: []bool, v: u32) void {
            st[v] = .gray;
            for (outs[v].items) |ei| switch (st[es[ei][1]]) {
                .gray => rev[ei] = true,
                .white => visit(outs, es, st, rev, es[ei][1]),
                .black => {},
            };
            st[v] = .black;
        }
    };
    for (0..n) |seed| if (state[seed] == .white) Dfs.visit(out, edges, state, reversed, @intCast(seed));
    for (edges, reversed) |*e, flip| if (flip) {
        e.* = .{ e.*[1], e.*[0] };
    };
}

fn postOrder(a: std.mem.Allocator, succ: []const std.ArrayListUnmanaged(u32), seen: []bool, post: *std.ArrayListUnmanaged(u32), v: u32) error{OutOfMemory}!void {
    seen[v] = true;
    for (succ[v].items) |w| if (!seen[w]) try postOrder(a, succ, seen, post, w);
    try post.append(a, v);
}
