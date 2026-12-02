const std = @import("std");
const prim = @import("prim");
const sg = @import("../sem_graph.zig");
const ledger = @import("../base/ledger.zig");
const bundle_mod = @import("../base/bundle.zig");
const permits = @import("../ledger/permits.zig");
const sugiyama = @import("sugiyama.zig");
const fan_grid = @import("fan_grid.zig");
const types = @import("fan_types.zig");

pub const Direction = types.Direction;
pub const ChildRole = types.ChildRole;
pub const FanEdge = types.FanEdge;
pub const Fan = types.Fan;

pub fn effectiveLane(f: Fan, peer_lane: u32) u32 {
    return @max(f.lane, peer_lane);
}

pub const LABEL_RUN_EXTRA_ROWS: u32 = 3;

/// Whether a label of width `w` centred on `cx` crowds a label of width `qw` centred on `qx`,
/// or the bare stroke at `qx` when `qw` is 0.
pub fn labelsOverlap(cx: i32, w: u32, qx: i32, qw: u32) bool {
    const wi: i32 = @intCast(w);
    const left = cx - @divTrunc(wi - 1, 2);
    const right = cx + @divTrunc(wi, 2);
    if (qw == 0) return left - 2 < qx and qx < right + 2;
    const qwi: i32 = @intCast(qw);
    const q_left = qx - @divTrunc(qwi - 1, 2);
    const q_right = qx + @divTrunc(qwi, 2);
    return !(right + 3 <= q_left or q_right + 3 <= left);
}

pub fn detect(
    a: std.mem.Allocator,
    graph: sg.SemGraph,
    lg: sugiyama.LayeredGraph,
) error{OutOfMemory}![]Fan {
    var node_layer = try a.alloc(u32, lg.nodes.len);
    @memset(node_layer, 0);
    for (lg.layers, 0..) |row, li| {
        const lu: u32 = @intCast(li);
        for (row) |idx| node_layer[idx] = lu;
    }

    var fans: std.ArrayListUnmanaged(Fan) = .empty;

    var pivot: u32 = 0;
    while (pivot < lg.nodes.len) : (pivot += 1) {
        const pivot_id = switch (lg.nodes[pivot]) {
            .real => |id| id,
            .virtual => continue,
        };
        const p_layer = node_layer[pivot];
        if (try collectFanOut(a, graph, lg, node_layer, pivot, pivot_id, p_layer)) |all| {
            for (try byKey(a, graph, .out, pivot_id, all)) |part| {
                const found: Fan = .{
                    .direction = .out,
                    .pivot = pivot_id,
                    .pivot_idx = pivot,
                    .source_layer = p_layer,
                    .peers = part.peers,
                    .labeled = anyPeerLabeled(graph, part.peers),
                    .share_key = part.key,
                };
                assertPivotConsistency(found, lg);
                try fans.append(a, found);
            }
        }
    }
    pivot = 0;
    while (pivot < lg.nodes.len) : (pivot += 1) {
        const pivot_id = switch (lg.nodes[pivot]) {
            .real => |id| id,
            .virtual => continue,
        };
        const p_layer = node_layer[pivot];
        if (p_layer == 0) continue;
        if (try collectFanIn(a, graph, lg, node_layer, pivot, pivot_id, p_layer - 1)) |all| {
            for (try byKey(a, graph, .in, pivot_id, all)) |part| {
                const found: Fan = .{
                    .direction = .in,
                    .pivot = pivot_id,
                    .pivot_idx = pivot,
                    .source_layer = p_layer - 1,
                    .peers = part.peers,
                    .labeled = anyPeerLabeled(graph, part.peers),
                    .share_key = part.key,
                };
                assertPivotConsistency(found, lg);
                try fans.append(a, found);
            }
        }
    }

    return try fans.toOwnedSlice(a);
}

const Part = struct { key: ?u8, peers: []FanEdge };

/// The fans at one pivot end: one, or in a graph with no sharing by place one per share key whose relations form a
/// rail, the first also holding every peer no rail takes, in the pivot's peer order.
fn byKey(a: std.mem.Allocator, graph: sg.SemGraph, direction: ledger.BundleDirection, pivot: sg.NodeId, all: []FanEdge) error{OutOfMemory}![]const Part {
    if (graph.sharing_by_place) {
        const one = try a.alloc(Part, 1);
        one[0] = .{ .key = 0, .peers = all };
        return one;
    }
    const part_of = try a.alloc(?usize, all.len);
    @memset(part_of, null);
    var keys: std.ArrayListUnmanaged(?u8) = .empty;
    for (all) |p| {
        const k = graph.edgeById(p.edge_id).?.share_key orelse continue;
        if (std.mem.indexOfScalar(?u8, keys.items, k) != null) continue;
        var ids: std.ArrayListUnmanaged(ledger.EdgeId) = .empty;
        for (all) |q| if (graph.edgeById(q.edge_id).?.share_key == k) try ids.append(a, q.edge_id);
        const shared = try permits.prepareRailMembers(a, graph, direction, pivot, ids.items);
        if (shared.len < 2) continue;
        for (all, part_of) |q, *at| if (ledger.containsEdge(shared, q.edge_id)) {
            at.* = keys.items.len;
        };
        try keys.append(a, k);
    }
    if (keys.items.len == 0) try keys.append(a, null);
    const parts = try a.alloc(Part, keys.items.len);
    for (parts, keys.items, 0..) |*part, k, pi| {
        var peers: std.ArrayListUnmanaged(FanEdge) = .empty;
        for (all, part_of) |p, at| if (at == pi or (pi == 0 and at == null)) {
            var q = p;
            q.shared = at != null;
            try peers.append(a, q);
        };
        part.* = .{ .key = k, .peers = peers.items };
    }
    return parts;
}

fn assertPivotConsistency(f: Fan, lg: sugiyama.LayeredGraph) void {
    std.debug.assert(f.pivot_idx < lg.nodes.len);
    switch (lg.nodes[f.pivot_idx]) {
        .real => |id| std.debug.assert(id == f.pivot),
        .virtual => unreachable,
    }
}

fn anyPeerLabeled(graph: sg.SemGraph, peers: []const FanEdge) bool {
    for (peers) |p| {
        if (p.long) continue;
        if (peerLabel(graph, p.edge_id) != null) return true;
    }
    return false;
}

fn peerLabel(graph: sg.SemGraph, edge_id: u32) ?[]const u8 {
    const edge = graph.edgeById(edge_id) orelse return null;
    return edge.labelText();
}

pub fn refreshLabelWidths(graph: sg.SemGraph, fans: []Fan) void {
    for (fans) |*f| {
        f.labeled = false;
        for (f.peers) |*p| {
            p.label_width = if (p.long) 0 else if (peerLabel(graph, p.edge_id)) |label| prim.displayWidth(label) else 0;
            if (p.label_width != 0) f.labeled = true;
        }
    }
}

pub fn gateFanInSharedLabels(comptime G: type, fans: []Fan, geom: []const G) void {
    for (fans) |*f| {
        if (f.direction != .in) continue;
        var infeasible = false;
        for (f.peers) |p| {
            if (!p.shared or p.label_width == 0) continue;
            const cx = centerX(G, geom, p.peer_idx);
            for (f.peers) |q| {
                if (q.peer_idx == p.peer_idx or !q.shared) continue;
                if (labelsOverlap(cx, p.label_width, centerX(G, geom, q.peer_idx), q.label_width)) infeasible = true;
            }
            for (fans) |g| {
                if (g.source_layer != f.source_layer or g.pivot_idx == f.pivot_idx) continue;
                if (labelsOverlap(cx, p.label_width, centerX(G, geom, g.pivot_idx), 0)) infeasible = true;
                for (g.peers) |q| {
                    if (!q.shared) continue;
                    if (labelsOverlap(cx, p.label_width, centerX(G, geom, q.peer_idx), 0)) infeasible = true;
                }
            }
        }
        if (!infeasible) continue;
        for (f.peers) |*p| {
            if (p.label_width != 0) p.shared = false;
        }
    }
}

fn centerX(comptime G: type, geom: []const G, idx: u32) i32 {
    const g = geom[idx];
    return g.x + @as(i32, @intCast(g.w / 2));
}

fn collectFanOut(
    a: std.mem.Allocator,
    graph: sg.SemGraph,
    lg: sugiyama.LayeredGraph,
    node_layer: []const u32,
    src_idx: u32,
    pivot: sg.NodeId,
    src_layer: u32,
) error{OutOfMemory}!?[]FanEdge {
    var candidates: std.ArrayListUnmanaged(FanEdge) = .empty;
    defer candidates.deinit(a);

    for (lg.edges) |le| {
        if (le.from != src_idx) continue;
        if (le.reversed) continue;
        if (node_layer[le.to] != src_layer + 1) continue;
        const long = switch (lg.nodes[le.to]) {
            .real => false,
            .virtual => true,
        };
        try candidates.append(a, .{
            .edge_id = le.edge,
            .peer_idx = le.to,
            .role = .middle,
            .long = long,
        });
    }
    return preparePeers(a, graph, .out, pivot, candidates.items);
}

fn collectFanIn(
    a: std.mem.Allocator,
    graph: sg.SemGraph,
    lg: sugiyama.LayeredGraph,
    node_layer: []const u32,
    tgt_idx: u32,
    pivot: sg.NodeId,
    want_src_layer: u32,
) error{OutOfMemory}!?[]FanEdge {
    var candidates: std.ArrayListUnmanaged(FanEdge) = .empty;
    defer candidates.deinit(a);

    for (lg.edges) |le| {
        if (le.to != tgt_idx) continue;
        if (le.reversed) continue;
        if (node_layer[le.from] != want_src_layer) continue;
        const long = switch (lg.nodes[le.from]) {
            .real => false,
            .virtual => true,
        };
        try candidates.append(a, .{
            .edge_id = le.edge,
            .peer_idx = le.from,
            .role = .middle,
            .long = long,
        });
    }
    return preparePeers(a, graph, .in, pivot, candidates.items);
}

fn preparePeers(a: std.mem.Allocator, graph: sg.SemGraph, direction: ledger.BundleDirection, pivot: sg.NodeId, candidates: []const FanEdge) error{OutOfMemory}!?[]FanEdge {
    if (candidates.len < 2) return null;
    const out = try a.dupe(FanEdge, candidates);
    if (graph.edges.len == 0) return out;
    const ids = try a.alloc(ledger.EdgeId, candidates.len);
    for (candidates, ids) |candidate, *id| id.* = candidate.edge_id;
    const shared_ids = try permits.prepareRailMembers(a, graph, direction, pivot, ids);
    for (out) |*candidate| {
        candidate.label_width = if (!candidate.long) (if (peerLabel(graph, candidate.edge_id)) |label| prim.displayWidth(label) else 0) else 0;
        candidate.shared = ledger.containsEdge(shared_ids, candidate.edge_id);
    }
    return out;
}

pub fn wrapWideFanOut(comptime G: type, fans: []Fan, geom: []G, budget: u32, h: u32, v: u32) void {
    wrapGated(G, .out, fans, geom, budget, h, v);
}

pub fn wrapWideFanIn(comptime G: type, fans: []Fan, geom: []G, budget: u32, h: u32, v: u32) void {
    wrapGated(G, .in, fans, geom, budget, h, v);
}

fn wrapGated(comptime G: type, direction: Direction, fans: []Fan, geom: []G, budget: u32, h: u32, v: u32) void {
    for (fans) |*f| {
        var has_private = false;
        for (f.peers) |peer| if (!peer.shared) {
            has_private = true;
        };
        if (has_private) continue;
        var one = [_]Fan{f.*};
        if (direction == .out) fan_grid.wrapWideFanOut(G, &one, geom, budget, h, v) else fan_grid.wrapWideFanIn(G, &one, geom, budget, h, v);
        f.* = one[0];
    }
}

pub fn assignRoles(fans: []Fan, center_x: []const i32) void {
    for (fans) |*f| {
        const Ctx = struct {
            cx: []const i32,
            fn lt(c: @This(), a_e: FanEdge, b_e: FanEdge) bool {
                const ax = c.cx[a_e.peer_idx];
                const bx = c.cx[b_e.peer_idx];
                if (ax != bx) return ax < bx;
                return a_e.edge_id < b_e.edge_id;
            }
        };
        std.mem.sort(FanEdge, f.peers, Ctx{ .cx = center_x }, Ctx.lt);

        const pivot_cx = center_x[f.pivot_idx];
        const n = f.peers.len;
        for (f.peers, 0..) |*p, i| {
            const px = center_x[p.peer_idx];
            if (i == 0) {
                p.role = .leftmost;
            } else if (i == n - 1) {
                p.role = .rightmost;
            } else if (px == pivot_cx) {
                p.role = .center;
            } else {
                p.role = .middle;
            }
        }
    }
}

pub const LookupHit = struct {
    fan: *const Fan,
    peer: *const FanEdge,
};

pub fn lookup(fans: []const Fan, edge_id: sg.EdgeId) ?LookupHit {
    for (fans) |*f| {
        for (f.peers) |*p| {
            if (p.edge_id == edge_id) return .{ .fan = f, .peer = p };
        }
    }
    return null;
}

pub fn coSets(
    a: std.mem.Allocator,
    fans: []const Fan,
) error{OutOfMemory}![]const bundle_mod.Bundle {
    var out: std.ArrayListUnmanaged(bundle_mod.Bundle) = .empty;
    var members: std.ArrayListUnmanaged(ledger.EdgeId) = .empty;
    defer members.deinit(a);
    for (fans) |f| {
        for (f.peers, 0..) |seed, i| {
            if (!seed.shared) continue;
            const seed_lane = effectiveLane(f, seed.lane);
            var already = false;
            for (f.peers[0..i]) |earlier| {
                if (earlier.shared and effectiveLane(f, earlier.lane) == seed_lane) already = true;
            }
            if (already) continue;

            members.clearRetainingCapacity();
            for (f.peers) |p| {
                if (!p.shared) continue;
                if (effectiveLane(f, p.lane) == seed_lane) try members.append(a, p.edge_id);
            }
            if (members.items.len < 2) continue;
            try out.append(a, .{
                .origin = .fan_rail,
                .members = try a.dupe(ledger.EdgeId, members.items),
            });
        }
    }
    return out.toOwnedSlice(a);
}

pub fn fanInCentroid(
    comptime G: type,
    geom: []const G,
    lg: sugiyama.LayeredGraph,
    idx: u32,
) ?i32 {
    switch (lg.nodes[idx]) {
        .real => {},
        .virtual => return null,
    }
    const tgt_layer = geom[idx].layer;
    if (tgt_layer == 0) return null;
    const want_src_layer = tgt_layer - 1;

    var sum: i64 = 0;
    var n: u32 = 0;
    for (lg.edges) |e| {
        if (e.to != idx) continue;
        if (e.reversed) continue;
        if (geom[e.from].layer != want_src_layer) continue;
        switch (lg.nodes[e.from]) {
            .real => {},
            .virtual => return null,
        }
        const g = geom[e.from];
        sum += g.x + @divTrunc(@as(i32, @intCast(g.w)), 2);
        n += 1;
    }
    if (n < 2) return null;
    return @intCast(@divTrunc(sum, @as(i64, @intCast(n))));
}

test {
    _ = @import("fan_test.zig");
    _ = @import("fan_provenance_test.zig");
}
