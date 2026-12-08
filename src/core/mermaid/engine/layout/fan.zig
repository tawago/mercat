const std = @import("std");
const prim = @import("prim");
const sg = @import("../sem_graph.zig");
const ledger = @import("../base/ledger.zig");
const bundle_mod = @import("../base/bundle.zig");
const permits = @import("../ledger/permits.zig");
const sugiyama = @import("sugiyama.zig");
const NodeGeom = @import("node_geom.zig").NodeGeom;

pub const Direction = enum { out, in };

pub const ChildRole = enum { leftmost, rightmost, middle, center };

pub const FanEdge = struct {
    edge_id: sg.EdgeId,
    peer_idx: u32,
    role: ChildRole = .middle,
    lane: u32 = 0,
    shared: bool = true,
    label_width: u32 = 0,
    long: bool = false,
};

pub const Fan = struct {
    direction: Direction,
    pivot: sg.NodeId = 0,
    pivot_idx: u32,
    source_layer: u32 = 0,
    peers: []FanEdge,
    rows: u32 = 1,
    lane: u32 = 0,
    labeled: bool = false,
    end_rise: u32 = 0,
    end_only: bool = false,
    share_key: ?u8 = 0,
};

pub fn effectiveLane(f: Fan, peer_lane: u32) u32 {
    return @max(f.lane, peer_lane);
}

pub const LABEL_RUN_EXTRA_ROWS: u32 = 3;

pub fn labelsOverlap(cx: i32, w: u32, qx: i32, qw: u32) bool {
    const wi: i32 = @intCast(w);
    const left = cx - @divTrunc(wi - 1, 2);
    const right = cx + @divTrunc(wi, 2);
    if (qw == 0) return left - 2 < qx and qx < right + 2;
    const qwi: i32 = @intCast(qw);
    return !(right + 3 <= qx - @divTrunc(qwi - 1, 2) or qx + @divTrunc(qwi, 2) + 3 <= left);
}

pub fn detect(a: std.mem.Allocator, graph: sg.SemGraph, lg: sugiyama.LayeredGraph) error{OutOfMemory}![]Fan {
    const node_layer = try a.alloc(u32, lg.nodes.len);
    @memset(node_layer, 0);
    for (lg.layers, 0..) |row, li| for (row) |idx| {
        node_layer[idx] = @intCast(li);
    };
    var fans: std.ArrayListUnmanaged(Fan) = .empty;
    for ([_]Direction{ .out, .in }) |direction| for (lg.nodes, 0..) |n, i| {
        const out = direction == .out;
        const pivot: u32 = @intCast(i);
        const pivot_id = switch (n) {
            .real => |id| id,
            .virtual => continue,
        };
        const layer = node_layer[pivot];
        if (!out and layer == 0) continue;
        const peer_layer = if (out) layer + 1 else layer - 1;
        var candidates: std.ArrayListUnmanaged(FanEdge) = .empty;
        for (lg.edges) |le| {
            const far = if (out) le.to else le.from;
            if ((if (out) le.from else le.to) != pivot or le.reversed or node_layer[far] != peer_layer) continue;
            try candidates.append(a, .{ .edge_id = le.edge, .peer_idx = far, .long = lg.nodes[far] == .virtual });
        }
        const side: ledger.BundleDirection = if (out) .out else .in;
        const all = (try preparePeers(a, graph, side, pivot_id, candidates.items)) orelse continue;
        for (try byKey(a, graph, side, pivot_id, all)) |part| {
            var labeled = false;
            for (part.peers) |p| labeled = labeled or (!p.long and peerLabel(graph, p.edge_id) != null);
            try fans.append(a, .{ .direction = direction, .pivot = pivot_id, .pivot_idx = pivot, .source_layer = @min(layer, peer_layer), .peers = part.peers, .labeled = labeled, .share_key = part.key });
        }
    };
    return fans.toOwnedSlice(a);
}

const Part = struct { key: ?u8, peers: []FanEdge };

fn byKey(a: std.mem.Allocator, graph: sg.SemGraph, direction: ledger.BundleDirection, pivot: sg.NodeId, all: []FanEdge) error{OutOfMemory}![]const Part {
    if (graph.sharing_by_place) return try a.dupe(Part, &.{.{ .key = 0, .peers = all }});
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

fn peerLabel(graph: sg.SemGraph, edge_id: u32) ?[]const u8 {
    return (graph.edgeById(edge_id) orelse return null).labelText();
}

fn labelWidth(graph: sg.SemGraph, p: FanEdge) u32 {
    return if (p.long) 0 else if (peerLabel(graph, p.edge_id)) |label| prim.displayWidth(label) else 0;
}

pub fn refreshLabelWidths(graph: sg.SemGraph, fans: []Fan) void {
    for (fans) |*f| {
        f.labeled = false;
        for (f.peers) |*p| {
            p.label_width = labelWidth(graph, p.*);
            if (p.label_width != 0) f.labeled = true;
        }
    }
}

pub fn gateFanInSharedLabels(fans: []Fan, geom: []const NodeGeom) void {
    for (fans) |*f| {
        if (f.direction != .in) continue;
        var infeasible = false;
        for (f.peers) |p| {
            if (!p.shared or p.label_width == 0) continue;
            const cx = geom[p.peer_idx].centerX();
            for (f.peers) |q| {
                if (q.peer_idx != p.peer_idx and q.shared and labelsOverlap(cx, p.label_width, geom[q.peer_idx].centerX(), q.label_width)) infeasible = true;
            }
            for (fans) |g| {
                if (g.source_layer != f.source_layer or g.pivot_idx == f.pivot_idx) continue;
                if (labelsOverlap(cx, p.label_width, geom[g.pivot_idx].centerX(), 0)) infeasible = true;
                for (g.peers) |q| {
                    if (q.shared and labelsOverlap(cx, p.label_width, geom[q.peer_idx].centerX(), 0)) infeasible = true;
                }
            }
        }
        if (infeasible) for (f.peers) |*p| {
            if (p.label_width != 0) p.shared = false;
        };
    }
}

fn preparePeers(a: std.mem.Allocator, graph: sg.SemGraph, direction: ledger.BundleDirection, pivot: sg.NodeId, candidates: []const FanEdge) error{OutOfMemory}!?[]FanEdge {
    if (candidates.len < 2) return null;
    const out = try a.dupe(FanEdge, candidates);
    if (graph.edges.len == 0) return out;
    const ids = try a.alloc(ledger.EdgeId, candidates.len);
    for (candidates, ids) |candidate, *id| id.* = candidate.edge_id;
    const shared_ids = try permits.prepareRailMembers(a, graph, direction, pivot, ids);
    for (out) |*candidate| {
        candidate.label_width = labelWidth(graph, candidate.*);
        candidate.shared = ledger.containsEdge(shared_ids, candidate.edge_id);
    }
    return out;
}

pub const GRID_GAP_ROWS: i32 = 3;

pub fn rowStep(max_child_h: u32, v_spacing: u32) i32 {
    return @as(i32, @intCast(max_child_h)) + @max(@as(i32, @intCast(v_spacing)) + 1, GRID_GAP_ROWS);
}

fn rowWidth(peers: []const FanEdge, geom: []const NodeGeom, gap: u32) u32 {
    var w: u32 = 0;
    for (peers, 0..) |p, i| w += geom[p.peer_idx].w + (if (i + 1 < peers.len) gap else 0);
    return w;
}

fn packFits(peers: []const FanEdge, geom: []const NodeGeom, cols: u32, gap: u32, budget: u32) bool {
    var at: usize = 0;
    while (at < peers.len) : (at += cols) {
        if (rowWidth(peers[at..@min(at + cols, peers.len)], geom, gap) > budget) return false;
    }
    return true;
}

pub fn wrapWide(want: Direction, fans: []Fan, geom: []NodeGeom, budget: u32, h_spacing: u32, v_spacing: u32) void {
    fans: for (fans) |*f| {
        if (f.direction != want or f.peers.len < 2) continue;
        for (f.peers) |peer| if (!peer.shared) continue :fans;
        std.mem.sort(FanEdge, f.peers, @as([]const NodeGeom, geom), struct {
            fn lt(g: []const NodeGeom, x: FanEdge, y: FanEdge) bool {
                return if (g[x.peer_idx].x != g[y.peer_idx].x) g[x.peer_idx].x < g[y.peer_idx].x else x.edge_id < y.edge_id;
            }
        }.lt);
        const in = want == .in;
        const gap: u32 = if (in) @max(h_spacing, 3) else h_spacing;
        if (rowWidth(f.peers, geom, if (in) 1 else h_spacing) <= budget) continue;
        var max_w: u32 = 0;
        var max_h: u32 = 0;
        for (f.peers) |p| {
            max_w = @max(max_w, geom[p.peer_idx].w);
            max_h = @max(max_h, geom[p.peer_idx].h);
        }
        const n: u32 = @intCast(f.peers.len);
        const uniform_cols: u32 = @max(1, if (max_w + gap == 0) 1 else (budget + gap) / (max_w + gap));
        const uniform = !in and uniform_cols >= 2 and uniform_cols < n;
        var cols: u32 = if (uniform) uniform_cols else @min(n - 1, 256);
        while (!uniform and cols >= 2 and !packFits(f.peers, geom, cols, gap, budget)) cols -= 1;
        cols = @max(cols, 1);
        f.rows = (n + cols - 1) / cols;
        const row_step = rowStep(max_h, v_spacing);
        const base_y = geom[f.peers[0].peer_idx].y;
        for (geom) |*g| {
            if (g.y > base_y) g.y += @as(i32, @intCast(f.rows - 1)) * row_step;
        }
        const pivot_cx = geom[f.pivot_idx].centerX();
        var col_w: [256]u32 = @splat(0);
        var col_x: [256]i32 = undefined;
        var cursor: i32 = 0;
        if (!uniform) {
            for (f.peers, 0..) |p, i| col_w[i % cols] = @max(col_w[i % cols], geom[p.peer_idx].w);
            var block_w: u32 = (cols - 1) * gap;
            for (col_w[0..cols]) |w| block_w += w;
            cursor = pivot_cx - @divTrunc(@as(i32, @intCast(block_w)), 2);
            for (col_w[0..cols], col_x[0..cols]) |w, *x| {
                x.* = cursor;
                cursor += @intCast(w + gap);
            }
        }
        for (f.peers, 0..) |p, i| {
            const g = &geom[p.peer_idx];
            const c = i % cols;
            g.y = base_y + @as(i32, @intCast(i / cols)) * row_step;
            if (uniform) {
                if (c == 0) cursor = pivot_cx - @divTrunc(@as(i32, @intCast(rowWidth(f.peers[i..@min(i + cols, n)], geom, gap))), 2);
                g.x = cursor;
                cursor += @intCast(g.w + gap);
            } else g.x = col_x[c] + @divTrunc(@as(i32, @intCast(col_w[c])), 2) - @divTrunc(@as(i32, @intCast(g.w)), 2);
        }
    }
}

pub fn assignRoles(fans: []Fan, center_x: []const i32) void {
    for (fans) |*f| {
        std.mem.sort(FanEdge, f.peers, center_x, struct {
            fn lt(cx: []const i32, x: FanEdge, y: FanEdge) bool {
                return if (cx[x.peer_idx] != cx[y.peer_idx]) cx[x.peer_idx] < cx[y.peer_idx] else x.edge_id < y.edge_id;
            }
        }.lt);
        for (f.peers, 0..) |*p, i| {
            p.role = if (i == 0) .leftmost else if (i == f.peers.len - 1) .rightmost else if (center_x[p.peer_idx] == center_x[f.pivot_idx]) .center else .middle;
        }
    }
}

pub const LookupHit = struct { fan: *const Fan, peer: *const FanEdge };

pub fn lookup(fans: []const Fan, edge_id: sg.EdgeId) ?LookupHit {
    for (fans) |*f| for (f.peers) |*p| {
        if (p.edge_id == edge_id) return .{ .fan = f, .peer = p };
    };
    return null;
}

pub fn coSets(a: std.mem.Allocator, fans: []const Fan) error{OutOfMemory}![]const bundle_mod.Bundle {
    var out: std.ArrayListUnmanaged(bundle_mod.Bundle) = .empty;
    for (fans) |f| seeds: for (f.peers, 0..) |seed, i| {
        if (!seed.shared) continue;
        const lane = effectiveLane(f, seed.lane);
        for (f.peers[0..i]) |earlier| if (earlier.shared and effectiveLane(f, earlier.lane) == lane) continue :seeds;
        var members: std.ArrayListUnmanaged(ledger.EdgeId) = .empty;
        for (f.peers) |p| if (p.shared and effectiveLane(f, p.lane) == lane) try members.append(a, p.edge_id);
        if (members.items.len >= 2) try out.append(a, .{ .origin = .fan_rail, .members = members.items });
    };
    return out.toOwnedSlice(a);
}

pub fn fanInCentroid(geom: []const NodeGeom, lg: sugiyama.LayeredGraph, idx: u32) ?i32 {
    if (lg.nodes[idx] == .virtual or geom[idx].layer == 0) return null;
    var sum: i64 = 0;
    var n: u32 = 0;
    for (lg.edges) |e| {
        if (e.to != idx or e.reversed or geom[e.from].layer != geom[idx].layer - 1) continue;
        if (lg.nodes[e.from] == .virtual) return null;
        sum += geom[e.from].centerX();
        n += 1;
    }
    if (n < 2) return null;
    return @intCast(@divTrunc(sum, @as(i64, @intCast(n))));
}
