const std = @import("std");
const sg = @import("../sem_graph.zig");
const prim = @import("prim");
const pb = @import("../base/ledger.zig");
const rail_closure = @import("../base/rail_closure.zig");
const sugiyama = @import("sugiyama.zig");
const fan_mod = @import("fan.zig");
const fan_rail = @import("fan_rail.zig");
const port_plan = @import("port_plan.zig");
const rt = @import("routing_terminal.zig");
const pack_mod = @import("gap_rows_pack.zig");
const NodeGeom = @import("node_geom.zig").NodeGeom;
const bridge = @import("gap_rows_bridge.zig");
const census_mod = @import("gap_rows_census.zig");
const fans_mod = @import("gap_rows_fans.zig");

pub const Kind = pack_mod.Kind;
pub const End = pack_mod.End;
pub const Claim = pack_mod.Claim;
pub const Post = pack_mod.Post;
pub const Ledger = pack_mod.Ledger;
pub const Super = census_mod.Super;
const edgeClaim = pack_mod.edgeClaim;
const Census = census_mod.Census;
const drawnByEligible = fans_mod.drawnByEligible;

fn shaftClaim(a: std.mem.Allocator, gap: u32, col: i32, edge: sg.EdgeId) error{OutOfMemory}!Claim {
    var claim = try edgeClaim(a, gap, col, col, .run, .exit, false, false, edge);
    claim.height = 1;
    return claim;
}

/// Who gets room in the gaps: mid labels, and end labels, which keep theirs unless denied.
pub const Room = struct {
    mid: bool = true,
    denied: []const sg.EdgeId = &.{},
};

fn edgeClaims(a: std.mem.Allocator, c: Census, fans: []const fan_mod.Fan, eligible: []const bool, bundles: pb.RealizedBundles, per_peer: std.AutoHashMapUnmanaged(sg.EdgeId, void), room: Room, claims: *std.ArrayListUnmanaged(Claim), posts: *std.ArrayListUnmanaged(Post)) error{OutOfMemory}!void {
    for (c.graph.edges) |e| {
        if (e.kind == .invisible or e.from == e.to or c.isReversed(e.id) or c.isPlacement(e)) continue;
        if (rail_closure.contains(bundles.discharged, e.id) or per_peer.contains(e.id)) continue;
        if (drawnByEligible(fans, eligible, e.id, .out, bundles.discharged) or drawnByEligible(fans, eligible, e.id, .in, bundles.discharged)) continue;
        if (fusedAnywhere(bundles, e.id)) continue;
        const sl = c.layerOfNode(e.from) orelse continue;
        const tl = c.layerOfNode(e.to) orelse continue;
        const target_gap = c.gapOf(sl, tl) orelse continue;
        const scol = c.portCol(e, .source_exit);
        const tcol = c.portCol(e, .target_entry);
        const virtuals = try rt.collectVirtuals(a, c.lg, e.id);
        if (virtuals.len == 0) {
            const si = c.lg.real_index.get(e.from) orelse continue;
            const ti = c.lg.real_index.get(e.to) orelse continue;
            const exit_gap = if (c.flow_down) c.gapAbove(ti) orelse continue else target_gap;
            var from_col = scol;
            if (c.flow_down) if (c.stackedObstacle(si, ti, scol)) |ob| {
                const entry_gap = c.gapAbove(ob) orelse continue;
                from_col = c.corridorColumn(si, ti, tcol, true);
                if (from_col != scol) try claims.append(a, plainBase(c, bundles, e, try edgeClaim(a, entry_gap, scol, from_col, .corridor_entry, .entry, e.arrow_from == .none, e.arrow_from != .none, e.id)));
            };
            const kept_ends = c.endLabelled(e) and !e.isStandIn();
            const roomed = ((room.mid and (e.labelText() != null or c.endLabelled(e))) or kept_ends) and !sharedArrival(c, e, tcol);
            if (from_col != tcol) {
                var claim = try edgeClaim(a, exit_gap, from_col, tcol, if (from_col == scol) .run else .corridor_exit, .exit, e.arrow_to == .none and e.arrow_from == .none and from_col == scol, e.arrow_from != .none and from_col == scol, e.id);
                if (roomed) claim.base_ok = false;
                try claims.append(a, if (from_col == scol) plainBase(c, bundles, e, claim) else claim);
            } else {
                if (e.arrow_to != .none or roomed) try posts.append(a, .{ .gap = exit_gap, .x = tcol });
                if (!roomed and e.arrow_to != .none and e.arrow_from != .none) try claims.append(a, try shaftClaim(a, exit_gap, tcol, e.id));
            }
            if (roomed) if (labelRoom(c, e, exit_gap, tcol, from_col == tcol, room.mid)) |claim| try claims.append(a, claim);
            continue;
        }
        if (!c.flow_down) continue;
        const corridor = c.geom[virtuals[0]].centerX();
        if (scol != corridor) try claims.append(a, plainBase(c, bundles, e, try edgeClaim(a, sl, scol, corridor, .corridor_entry, .entry, e.arrow_from == .none, e.arrow_from != .none, e.id)));
        if (corridor != tcol) {
            try claims.append(a, try edgeClaim(a, target_gap, corridor, tcol, .corridor_exit, .exit, e.arrow_to == .none, false, e.id));
        } else if (e.arrow_to != .none) try posts.append(a, .{ .gap = target_gap, .x = tcol });
    }
}

/// Where the members of one tree turn onto its rail on one line, they run on one trunk; under the
/// plain-base rule a decorated source on it keeps one plain cell before the first turn, and a
/// decorated target one before its last.
fn plainBase(c: Census, bundles: pb.RealizedBundles, e: sg.Edge, claim: Claim) Claim {
    if (!c.graph.one_rail_line) return claim;
    for (bundles.memberships) |m| if (m.edge == e.id) {
        var out = claim;
        inline for (.{ m.source, m.target }) |at| if (at) |d| switch (d) {
            .selected => |id| out.fuse = tree_fuse + id,
            .independent => {},
        };
        if (out.fuse == null or !c.graph.plain_base) return out;
        if (e.arrow_from != .none) out.height += 1;
        if (e.arrow_to != .none) out.base_ok = false;
        return out;
    };
    return claim;
}

const tree_fuse: u32 = 1 << 20;

fn sharedArrival(c: Census, e: sg.Edge, tcol: i32) bool {
    for (c.graph.edges) |o| {
        if (o.id == e.id or o.to != e.to or o.kind == .invisible or o.from == o.to) continue;
        if (c.portCol(o, .target_entry) == tcol) return true;
    }
    return false;
}

fn labelRoom(c: Census, e: sg.Edge, gap: u32, tcol: i32, straight: bool, mid_room: bool) ?Claim {
    const w: i32 = if (!mid_room) 0 else if (e.labelText()) |label| @intCast(prim.displayWidth(label)) else 0;
    const ends = c.endRoom(e);
    const mid: u32 = if (c.graph.direction == .TD) @intFromBool(w > 0) else @intCast(w);
    const heads = @as(u32, @intFromBool(e.arrow_to != .none)) + @intFromBool(straight and e.arrow_from != .none);
    const along = @max(mid + ends.along + @intFromBool(mid > 0 and ends.along > 0), if (straight) ends.half -| (heads + 3) else 0);
    const side: i32 = @intCast(prim.label_side_clearance);
    const lo = if (c.graph.direction == .TD) tcol - @divTrunc(w - 1, 2) - side else tcol;
    const hi = if (c.graph.direction == .TD) tcol + @divTrunc(w, 2) + side else tcol;
    return .{ .gap = gap, .lo = lo, .hi = @max(hi, tcol + ends.across), .height = prim.labelRunCells(along, heads) - 2 * prim.label_run_margin, .kind = .run, .pin = 0 };
}

fn fusedAnywhere(bundles: pb.RealizedBundles, edge: sg.EdgeId) bool {
    for (bundles.fused) |union_edges| if (pb.containsEdge(union_edges, edge)) return true;
    return false;
}

fn returnClaims(a: std.mem.Allocator, c: Census, claims: *std.ArrayListUnmanaged(Claim)) error{OutOfMemory}!void {
    for (c.graph.edges) |e| {
        if (!c.isPlacement(e) or e.from == e.to or !c.isReversed(e.id)) continue;
        const upper = c.layerOfNode(e.to) orelse continue;
        const gap = c.gapBelow(upper) orelse continue;
        const ui = c.lg.real_index.get(e.to) orelse continue;
        const li = c.lg.real_index.get(e.from) orelse continue;
        const port = c.geom[ui].centerX();
        const corridor = c.geom[li].centerX();
        const edges = try a.alloc(sg.EdgeId, 1);
        edges[0] = e.id;
        try claims.append(a, .{ .gap = gap, .lo = @min(port, corridor), .hi = @max(port, corridor), .height = 2, .kind = .bridge_return, .end = .entry, .edges = edges });
    }
}

fn departureClaims(a: std.mem.Allocator, c: Census, claims: *std.ArrayListUnmanaged(Claim)) error{OutOfMemory}!void {
    var lo: i32 = std.math.maxInt(i32);
    var hi: i32 = std.math.minInt(i32);
    for (c.lg.nodes, 0..) |ln, i| if (ln == .real) {
        lo = @min(lo, c.geom[i].x);
        hi = @max(hi, c.geom[i].right() - 1);
    };
    for (c.departures, 0..) |node, di| {
        if (std.mem.indexOfScalar(sg.NodeId, c.departures[0..di], node) != null) continue;
        const mi = c.lg.real_index.get(node) orelse continue;
        const layer = c.geom[mi].layer;
        const gap = c.gapBelow(layer) orelse continue;
        const col = c.geom[mi].centerX();
        var pierced = false;
        for (c.lg.nodes, 0..) |ln, i| {
            if (ln != .real or i == mi) continue;
            const below = if (c.geom[i].layer == layer) c.geom[i].y > c.geom[mi].y else if (c.flow_down) c.geom[i].layer > layer else c.geom[i].layer < layer;
            if (below and c.geom[i].x <= col and col < c.geom[i].right()) pierced = true;
        }
        if (!pierced) continue;
        try claims.append(a, .{ .gap = gap, .lo = lo, .hi = hi, .kind = .bridge_return, .end = .entry });
    }
}

pub fn buildPiece(
    a: std.mem.Allocator,
    graph: sg.SemGraph,
    lg: sugiyama.LayeredGraph,
    geom: []const NodeGeom,
    fans: []const fan_mod.Fan,
    bundles: pb.RealizedBundles,
    plan: port_plan.Plan,
    bases: []const u32,
    supers: []const Super,
    departures: []const sg.NodeId,
    room: Room,
) error{OutOfMemory}!Ledger {
    if (bases.len == 0) return .{};
    const c = try Census.init(a, graph, lg, geom, plan, supers, departures, room.denied, bases.len);
    const all_bases = try a.alloc(u32, bases.len + c.sub_gaps.len);
    @memcpy(all_bases[0..bases.len], bases);
    for (c.sub_gaps) |s| all_bases[s.gap] = s.base;

    const eligible = try a.alloc(bool, fans.len);
    for (fans, eligible) |f, *ok| ok.* = fan_rail.eligible(f, graph, bundles);

    var claims: std.ArrayListUnmanaged(Claim) = .empty;
    var posts: std.ArrayListUnmanaged(Post) = .empty;
    var per_peer: std.AutoHashMapUnmanaged(sg.EdgeId, void) = .empty;
    var proxies: std.ArrayListUnmanaged(sg.EdgeId) = .empty;
    for (graph.edges) |e| if (c.isPlacement(e)) try proxies.append(a, e.id);
    try fans_mod.fanClaims(a, c, fans, eligible, bundles, &claims, &per_peer);
    try fans_mod.strokeClaims(a, c, fans, eligible, bundles, &claims);
    try edgeClaims(a, c, fans, eligible, bundles, per_peer, room, &claims, &posts);
    try returnClaims(a, c, &claims);
    try bridge.jogClaims(a, c, &claims);
    try departureClaims(a, c, &claims);
    var out = try pack_mod.pack(a, claims.items, posts.items, all_bases, c.sub_gaps);
    out.proxies = try proxies.toOwnedSlice(a);
    return out;
}

test {
    _ = @import("gap_rows_test.zig");
}
