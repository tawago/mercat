const std = @import("std");
const sg = @import("sem_graph.zig");
const scope_mod = @import("motif/scope.zig");
const dom_mod = @import("motif/dominator.zig");

const Error = error{OutOfMemory};

pub const Branch = struct { parent: ?sg.ClusterId, nodes: []const sg.NodeId };

// test: "parallel TD graph: one synthetic cluster per branch, members reassigned"
pub fn pack(a: std.mem.Allocator, graph: sg.SemGraph) Error!?sg.SemGraph {
    if (graph.direction == .LR or graph.direction == .RL) return null;
    const found = try branches(a, graph);
    if (found.len == 0) return null;
    var next_id: usize = 0;
    for (graph.clusters) |c| next_id = @max(next_id, c.id + 1);
    var span: usize = 0;
    for (graph.nodes) |n| span = @max(span, @as(usize, n.id) + 1);
    const moved = try a.alloc(?sg.ClusterId, span);
    @memset(moved, null);
    const clusters = try a.alloc(sg.Cluster, graph.clusters.len + found.len);
    const synth = clusters[graph.clusters.len..];
    for (found, synth, next_id..) |b, *c, id| {
        for (b.nodes) |nid| moved[nid] = @intCast(id);
        c.* = .{ .id = @intCast(id), .raw_id = try std.fmt.allocPrint(a, "__pack{d}", .{id}), .label = "", .parent = b.parent, .members = b.nodes, .sub_clusters = &.{}, .synthetic = true };
    }
    const nodes = try a.dupe(sg.Node, graph.nodes);
    for (nodes) |*n| n.cluster = moved[n.id] orelse n.cluster;
    for (graph.clusters, clusters[0..graph.clusters.len]) |c, *out| {
        var members: std.ArrayListUnmanaged(sg.NodeId) = .empty;
        var subs: std.ArrayListUnmanaged(sg.ClusterId) = .empty;
        for (c.members) |m| if (moved[m] == null) try members.append(a, m);
        try subs.appendSlice(a, c.sub_clusters);
        for (synth) |s| if (s.parent == c.id) try subs.append(a, s.id);
        out.* = c;
        out.members = members.items;
        out.sub_clusters = subs.items;
    }
    var out = graph;
    out.nodes = nodes;
    out.clusters = clusters;
    return out;
}

pub fn branches(a: std.mem.Allocator, graph: sg.SemGraph) Error![]const Branch {
    var out: std.ArrayListUnmanaged(Branch) = .empty;
    try scopeBranches(a, graph, null, &out);
    return out.items;
}

fn scopeBranches(a: std.mem.Allocator, graph: sg.SemGraph, parent: ?sg.ClusterId, out: *std.ArrayListUnmanaged(Branch)) Error!void {
    const sc = try scope_mod.build(a, graph, parent);
    if (sc.verts.len == 0) return;
    var w: Walk = .{ .a = a, .verts = sc.verts, .kids = (try dom_mod.compute(a, sc.verts.len, sc.edges)), .parent = parent, .size = try a.alloc(u32, sc.verts.len), .sig = try a.alloc(u64, sc.verts.len), .out = out };
    for (w.kids.roots) |v| w.measure(v);
    try w.siblings(w.kids.roots);
    for (w.clusters.items) |cid| try scopeBranches(a, graph, cid, out);
}

const Walk = struct {
    a: std.mem.Allocator,
    verts: []const scope_mod.Vert,
    kids: dom_mod.DomTree,
    parent: ?sg.ClusterId,
    size: []u32,
    sig: []u64,
    out: *std.ArrayListUnmanaged(Branch),
    clusters: std.ArrayListUnmanaged(sg.ClusterId) = .empty,

    fn measure(w: *Walk, v: u32) void {
        var child_sigs: [64]u64 = undefined;
        const kids = w.kids.children[v];
        const m = @min(kids.len, child_sigs.len);
        w.size[v] = 1;
        for (kids, 0..) |c, i| {
            w.measure(c);
            w.size[v] += w.size[c];
            if (i < m) child_sigs[i] = w.sig[c];
        }
        std.mem.sort(u64, child_sigs[0..m], {}, std.sort.asc(u64));
        var h = std.hash.Wyhash.init(0x6d6f7469);
        const tag: u8 = if (w.verts[v] == .node) 1 else 2;
        h.update(std.mem.asBytes(&tag));
        h.update(std.mem.sliceAsBytes(child_sigs[0..m]));
        w.sig[v] = h.final();
    }

    fn siblings(w: *Walk, kids: []const u32) Error!void {
        const used = try w.a.alloc(bool, kids.len);
        @memset(used, false);
        for (kids, 0..) |k, i| {
            if (used[i]) continue;
            var group: std.ArrayListUnmanaged(u32) = .empty;
            try group.append(w.a, k);
            if (w.size[k] >= 2) for (kids[i + 1 ..], used[i + 1 ..]) |twin, *taken| {
                if (taken.* or w.sig[twin] != w.sig[k]) continue;
                taken.* = true;
                try group.append(w.a, twin);
            };
            if (group.items.len < 2) try w.subtree(k) else try w.parallel(group.items);
        }
    }

    fn parallel(w: *Walk, group: []const u32) Error!void {
        for (group) |b| if (!w.simplePath(b)) {
            for (group) |g| try w.subtree(g);
            return;
        };
        for (group) |b| {
            var run: std.ArrayListUnmanaged(sg.NodeId) = .empty;
            var cur: ?u32 = b;
            while (cur) |v| : (cur = if (w.kids.children[v].len == 0) null else w.kids.children[v][0]) try run.append(w.a, w.verts[v].node);
            try w.out.append(w.a, .{ .parent = w.parent, .nodes = run.items });
        }
    }

    fn simplePath(w: *Walk, v: u32) bool {
        var cur = v;
        while (w.verts[cur] == .node) : (cur = w.kids.children[cur][0]) {
            if (w.kids.children[cur].len != 1) return w.kids.children[cur].len == 0;
        }
        return false;
    }

    fn subtree(w: *Walk, v: u32) Error!void {
        var chain: std.ArrayListUnmanaged(u32) = .empty;
        var cur = v;
        while (w.kids.children[cur].len == 1) : (cur = w.kids.children[cur][0]) try chain.append(w.a, cur);
        if (w.kids.children[cur].len == 0) try chain.append(w.a, cur) else try w.pivot(cur);
        for (chain.items) |cv| try w.enter(cv);
    }

    fn pivot(w: *Walk, p: u32) Error!void {
        const kids = w.kids.children[p];
        var singles: u32 = 0;
        for (kids) |k| singles += @intFromBool(w.size[k] == 1);
        if (w.verts[p] == .cluster or kids.len < 3 or singles < 3) {
            try w.siblings(kids);
            return w.enter(p);
        }
        var deep: std.ArrayListUnmanaged(u32) = .empty;
        for (kids) |k| if (w.size[k] == 1) try w.enter(k) else try deep.append(w.a, k);
        try w.siblings(deep.items);
    }

    fn enter(w: *Walk, v: u32) Error!void {
        switch (w.verts[v]) {
            .cluster => |cid| try w.clusters.append(w.a, cid),
            .node => {},
        }
    }
};

test {
    _ = @import("motif/motif_test.zig");
    _ = scope_mod;
}
