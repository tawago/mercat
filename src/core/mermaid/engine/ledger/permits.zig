const std = @import("std");
const prim = @import("prim");
const pb = @import("../base/ledger.zig");
const tie_break = @import("../base/tie_break.zig");
const sg = @import("../sem_graph.zig");

pub const BuildError = error{ OutOfMemory, InvalidSemGraph };

pub const BuildResult = struct { plan: pb.BundlePermits };

pub fn prepareRailMembers(a: std.mem.Allocator, graph: sg.SemGraph, direction: pb.BundleDirection, pivot: sg.NodeId, source: []const pb.EdgeId) error{OutOfMemory}![]const pb.EdgeId {
    var pool: std.ArrayListUnmanaged(pb.EdgeId) = .empty;
    for (source) |id| {
        const edge = graph.edgeById(id) orelse continue;
        if (edge.kind == .invisible or edge.from == edge.to or edge.share_key == null or pivotOf(direction, edge) != pivot) continue;
        if (!pb.containsEdge(pool.items, id)) try pool.append(a, id);
    }
    std.mem.sort(pb.EdgeId, pool.items, EdgeSort{ .graph = graph }, EdgeSort.idLessThan);
    var deco: ?sg.ArrowEnd = null;
    var key: ?u8 = null;
    var widest: usize = 0;
    for (pool.items) |id| {
        const seed = graph.edgeById(id).?;
        const end = pivotArrow(direction, seed);
        const width = (try firstPerLeaf(a, graph, direction, pool.items, end, null, seed.share_key)).len;
        if (width > widest) {
            deco = end;
            key = seed.share_key;
            widest = width;
        }
    }
    var rail: []const pb.EdgeId = &.{};
    for (pool.items) |id| {
        const edge = graph.edgeById(id).?;
        if (pivotArrow(direction, edge) != deco or edge.share_key != key) continue;
        const kept = try firstPerLeaf(a, graph, direction, pool.items, deco, edge.kind, key);
        if (kept.len > rail.len) rail = kept;
    }
    if (rail.len < 2) return &.{};
    var all_free = true;
    var all_block = true;
    for (rail) |id| {
        const edge = graph.edgeById(id).?;
        all_free = all_free and sg.arrowFree(edge);
        all_block = all_block and prim.memberBlocks(edge.arrow_from, edge.arrow_to, edge.stands_for);
    }
    return if (all_free or all_block) rail else &.{};
}

fn firstPerLeaf(a: std.mem.Allocator, graph: sg.SemGraph, direction: pb.BundleDirection, pool: []const pb.EdgeId, deco: ?sg.ArrowEnd, kind: ?sg.EdgeKind, key: ?u8) error{OutOfMemory}![]const pb.EdgeId {
    var out: std.ArrayListUnmanaged(pb.EdgeId) = .empty;
    var leaves: std.ArrayListUnmanaged(sg.NodeId) = .empty;
    defer leaves.deinit(a);
    for (pool) |id| {
        const edge = graph.edgeById(id).?;
        if (pivotArrow(direction, edge) != deco or edge.share_key != key or (kind != null and edge.kind != kind.?)) continue;
        const leaf = if (direction == .out) edge.to else edge.from;
        if (std.mem.indexOfScalar(sg.NodeId, leaves.items, leaf) != null) continue;
        if (graph.related_divergent_apart and relatedToAny(graph, leaf, leaves.items, key)) continue;
        try leaves.append(a, leaf);
        try out.append(a, id);
    }
    return out.toOwnedSlice(a);
}

fn relatedToAny(graph: sg.SemGraph, leaf: sg.NodeId, kept: []const sg.NodeId, key: ?u8) bool {
    for (graph.edges) |e| {
        if (e.kind == .invisible or (e.share_key == key and sg.arrowFree(e))) continue;
        const other = if (e.from == leaf) e.to else if (e.to == leaf) e.from else continue;
        if (std.mem.indexOfScalar(sg.NodeId, kept, other) != null) return true;
    }
    return false;
}

fn pivotOf(direction: pb.BundleDirection, edge: sg.Edge) sg.NodeId {
    return if (direction == .out) edge.from else edge.to;
}

fn pivotArrow(direction: pb.BundleDirection, edge: sg.Edge) sg.ArrowEnd {
    return if (direction == .out) edge.arrow_from else edge.arrow_to;
}

pub fn build(allocator: std.mem.Allocator, graph: sg.SemGraph, policy: pb.BundlePolicy) BuildError!BuildResult {
    if (graph.clusters.len != 0) return .{ .plan = .{ .policy = policy, .scope = .skipped_clustered } };
    for (graph.nodes, 0..) |node, i| for (graph.nodes[0..i]) |prior| {
        if (prior.id == node.id or std.mem.eql(u8, prior.raw_id, node.raw_id)) return error.InvalidSemGraph;
    };
    for (graph.edges, 0..) |edge, i| {
        if (graph.nodeById(edge.from) == null or graph.nodeById(edge.to) == null) return error.InvalidSemGraph;
        for (graph.edges[0..i]) |prior| if (prior.id == edge.id) return error.InvalidSemGraph;
    }
    const by: EdgeSort = .{ .graph = graph };
    var groups: std.ArrayListUnmanaged(pb.CandidateBundle) = .empty;
    for (graph.nodes) |node| for ([_]pb.BundleDirection{ .out, .in }) |direction| {
        var members: std.ArrayListUnmanaged(pb.EdgeId) = .empty;
        var keys: std.ArrayListUnmanaged(?u8) = .empty;
        for (graph.edges) |edge| if (edge.from != edge.to and edge.share_key != null and pivotOf(direction, edge) == node.id) try members.append(allocator, edge.id);
        if (members.items.len < 2) continue;
        std.mem.sort(pb.EdgeId, members.items, by, EdgeSort.idLessThan);
        for (members.items) |id| {
            const key = graph.edgeById(id).?.share_key;
            if (std.mem.indexOfScalar(?u8, keys.items, key) != null) continue;
            try keys.append(allocator, key);
            var keyed: std.ArrayListUnmanaged(pb.EdgeId) = .empty;
            for (members.items) |m| if (graph.edgeById(m).?.share_key == key) try keyed.append(allocator, m);
            if (keyed.items.len >= 2) try groups.append(allocator, .{ .id = 0, .direction = direction, .pivot = node.id, .members = keyed.items });
        }
    };
    std.mem.sort(pb.CandidateBundle, groups.items, graph, groupLessThan);
    for (groups.items, 0..) |*group, i| group.id = @intCast(i);
    const memberships = try allocator.alloc(pb.BundleMembership, graph.edges.len);
    for (graph.edges, memberships) |edge, *m| m.* = .{ .edge = edge.id, .source_group = groupOf(groups.items, edge.id, .out), .target_group = groupOf(groups.items, edge.id, .in) };
    std.mem.sort(pb.BundleMembership, memberships, by, EdgeSort.membershipLessThan);
    return .{ .plan = .{ .policy = policy, .groups = groups.items, .memberships = memberships } };
}

pub fn buildPiece(allocator: std.mem.Allocator, graph: sg.SemGraph) BuildError!BuildResult {
    std.debug.assert(graph.clusters.len == 0);
    var edges: std.ArrayListUnmanaged(sg.Edge) = .empty;
    for (graph.edges) |e| if (!e.isStandIn()) try edges.append(allocator, e);
    var shadow = graph;
    shadow.edges = edges.items;
    var result = try build(allocator, shadow, .joined);
    result.plan.scope = .piece;
    return result;
}

fn groupOf(groups: []const pb.CandidateBundle, edge: pb.EdgeId, direction: pb.BundleDirection) ?pb.CandidateBundleId {
    for (groups) |group| if (group.direction == direction and pb.containsEdge(group.members, edge)) return group.id;
    return null;
}

fn groupLessThan(graph: sg.SemGraph, a: pb.CandidateBundle, b: pb.CandidateBundle) bool {
    if (a.direction != b.direction) return a.direction == .out;
    const order = tie_break.nodeKeyOrder(graph.nodeById(a.pivot).?.raw_id, graph.nodeById(b.pivot).?.raw_id);
    if (order != .eq) return order == .lt;
    return (graph.edgeById(a.members[0]).?.share_key orelse 0) < (graph.edgeById(b.members[0]).?.share_key orelse 0);
}

const EdgeSort = struct {
    graph: sg.SemGraph,

    fn idLessThan(self: EdgeSort, a: pb.EdgeId, b: pb.EdgeId) bool {
        const order = tie_break.edgeKeyOrder(self.key(a) orelse return a < b, self.key(b) orelse return a < b);
        return if (order == .eq) a < b else order == .lt;
    }

    fn membershipLessThan(self: EdgeSort, a: pb.BundleMembership, b: pb.BundleMembership) bool {
        return self.idLessThan(a.edge, b.edge);
    }

    fn key(self: EdgeSort, id: pb.EdgeId) ?tie_break.EdgeKey {
        const edge = self.graph.edgeById(id) orelse return null;
        const from = self.graph.nodeById(edge.from) orelse return null;
        const to = self.graph.nodeById(edge.to) orelse return null;
        return .{ .from = from.raw_id, .to = to.raw_id, .kind = @intFromEnum(edge.kind), .arrow_from = @intFromEnum(edge.arrow_from), .arrow_to = @intFromEnum(edge.arrow_to), .label = edge.label };
    }
};
