const std = @import("std");
const prim = @import("prim");

pub const NodeId = prim.NodeId;
pub const EdgeId = prim.EdgeId;
pub const ClusterId = prim.ClusterId;
pub const ClassId = u32;

pub const SENTINEL: u32 = std.math.maxInt(u32);

pub const Direction = prim.Direction;

pub const NodeShape = enum {
    rect,
    round,
    stadium,
    subroutine,
    cylinder,
    circle,
    double_circle,
    asymmetric_right,
    rhombus,
    hexagon,
    parallelogram,
    parallelogram_alt,
    trapezoid,
    trapezoid_alt,
};

pub const EdgeKind = prim.EdgeKind;

pub const ArrowEnd = prim.ArrowKind;

pub const Node = struct {
    id: NodeId,
    raw_id: []const u8,
    label: []const u8,
    shape: NodeShape,
    classes: []const ClassId,
    cluster: ?ClusterId,
    outline: ?prim.Rgb = null,
    compartment_starts: []const u32 = &.{},
    head_breaks: HeadBreaks = .anywhere,
    named: u32 = 0,
    graph_molecule: u32 = 0,
    molecule: u32 = 0,
};

pub const HeadBreaks = enum { anywhere, at_spaces };

pub const Edge = struct {
    id: EdgeId,
    from: NodeId,
    to: NodeId,
    kind: EdgeKind,
    arrow_from: ArrowEnd,
    arrow_to: ArrowEnd,
    label: ?[]const u8,
    stands_for: StandsFor = .arrow_free,
    stands_for_edges: []const EdgeId = &.{},
    origin: EdgeId = SENTINEL,
    share_key: ?u8 = 0,
    fusion_closed: bool = false,
    earlier: ?NodeId = null,

    pub fn declaredId(self: Edge) EdgeId {
        return if (self.origin == SENTINEL) self.id else self.origin;
    }

    pub fn isStandIn(self: Edge) bool {
        return self.stands_for_edges.len != 0;
    }

    pub fn answersAs(self: Edge) ?EdgeId {
        return switch (self.stands_for_edges.len) {
            0 => self.declaredId(),
            1 => self.stands_for_edges[0],
            else => null,
        };
    }

    pub fn endLabelsOf(self: Edge, end_labels: []const prim.EndLabels) prim.EndLabels {
        const id = self.answersAs() orelse return .{ null, null };
        if (id >= end_labels.len) return .{ null, null };
        var out = end_labels[id];
        for (&out) |*maybe| if (maybe.*) |el| {
            if (el.node != self.from and el.node != self.to) maybe.* = null;
        };
        return out;
    }

    pub fn endLabelOf(self: Edge, end_labels: []const prim.EndLabels, node: NodeId) ?prim.EndLabel {
        for (self.endLabelsOf(end_labels)) |maybe| if (maybe) |el| if (el.node == node) return el;
        return null;
    }

    pub fn labelText(self: Edge) ?[]const u8 {
        const label = self.label orelse return null;
        return if (label.len == 0) null else label;
    }
};

pub const StandsFor = prim.StandsFor;

pub fn standsForClass(arrow_from: ArrowEnd, arrow_to: ArrowEnd) StandsFor {
    if (!prim.directional(arrow_from) and !prim.directional(arrow_to)) return .arrow_free;
    if (prim.directional(arrow_to) and !prim.directional(arrow_from)) return .forward_one_way;
    if (prim.directional(arrow_from) and !prim.directional(arrow_to)) return .backward_one_way;
    return .directed;
}

pub fn mergeStandsFor(a: StandsFor, b: StandsFor) StandsFor {
    return if (a == b) a else .directed;
}

pub fn arrowFree(e: Edge) bool {
    return prim.memberArrowFree(e.arrow_from, e.arrow_to, e.stands_for);
}

pub fn undecorated(e: Edge) bool {
    return e.arrow_from == .none and e.arrow_to == .none and e.stands_for == .arrow_free;
}

pub fn forwardOneWayHead(e: Edge) bool {
    if (e.stands_for != .arrow_free) return e.stands_for == .forward_one_way;
    return prim.directional(e.arrow_to) and !prim.directional(e.arrow_from);
}

pub const Cluster = struct {
    id: ClusterId,
    raw_id: []const u8,
    label: []const u8,
    parent: ?ClusterId,
    members: []const NodeId,
    sub_clusters: []const ClusterId,
    direction: ?Direction = null,
    synthetic: bool = false,
};

pub const ClassDef = struct {
    id: ClassId,
    name: []const u8,
    style: []const u8,
};

pub const SemGraph = struct {
    direction: Direction,
    nodes: []const Node,
    edges: []const Edge,
    clusters: []const Cluster,
    classes: []const ClassDef,
    edge_colours: []const ?prim.Rgb = &.{},
    end_labels: []const prim.EndLabels = &.{},
    end_side: []const bool = &.{},
    skipped_lines: u32 = 0,
    sharing_by_place: bool = true,
    plain_base: bool = false,
    plain_member_base: bool = false,
    one_rail_line: bool = false,
    related_divergent_apart: bool = false,
    degradation: prim.Degradation = .{},
    arena: ?*std.heap.ArenaAllocator,

    pub fn nodeById(self: SemGraph, id: NodeId) ?Node {
        for (self.nodes) |node| if (node.id == id) return node;
        return null;
    }

    pub fn edgeById(self: SemGraph, id: EdgeId) ?Edge {
        for (self.edges) |edge| if (edge.id == id) return edge;
        return null;
    }

    pub fn clusterOf(self: SemGraph, id: NodeId) ?ClusterId {
        return if (self.nodeById(id)) |node| node.cluster else null;
    }

    pub fn deinit(self: *SemGraph, allocator: std.mem.Allocator) void {
        if (self.arena) |a| {
            a.deinit();
            allocator.destroy(a);
        }
        self.* = undefined;
    }
};

pub fn stampMolecules(arena: std.mem.Allocator, graph: SemGraph) error{OutOfMemory}!SemGraph {
    var span: usize = 0;
    for (graph.nodes) |n| span = @max(span, @as(usize, n.id) + 1);
    const slot = try arena.alloc(u32, span);
    @memset(slot, SENTINEL);
    for (graph.nodes, 0..) |n, i| slot[n.id] = @intCast(i);
    const parent = try arena.alloc(u32, graph.nodes.len);
    for (parent, 0..) |*p, i| p.* = @intCast(i);
    for (graph.edges) |e| {
        if (e.from == e.to or e.from >= span or e.to >= span) continue;
        const a = slot[e.from];
        const b = slot[e.to];
        if (a == SENTINEL or b == SENTINEL) continue;
        unite(parent, a, b);
    }
    const nodes = try arena.dupe(Node, graph.nodes);
    for (nodes, 0..) |*n, i| n.graph_molecule = root(parent, @intCast(i));
    var out = graph;
    out.nodes = nodes;
    return out;
}

pub fn partMolecules(arena: std.mem.Allocator, stamps: []const []const u32, named: []const u32) error{OutOfMemory}![]u32 {
    const n = stamps.len;
    var span: usize = 0;
    for (stamps) |held| for (held) |s| {
        span = @max(span, @as(usize, s) + 1);
    };
    const first = try arena.alloc(u32, span);
    @memset(first, SENTINEL);
    const parent = try arena.alloc(u32, n);
    for (parent, 0..) |*p, i| p.* = @intCast(i);
    for (stamps, 0..) |held, i| for (held) |s| {
        if (first[s] == SENTINEL) first[s] = @intCast(i) else unite(parent, first[s], @intCast(i));
    };
    const earliest = try arena.alloc(u32, n);
    @memset(earliest, SENTINEL);
    for (0..n) |i| {
        const r = root(parent, @intCast(i));
        earliest[r] = @min(earliest[r], named[i]);
    }
    var roots: std.ArrayListUnmanaged(u32) = .empty;
    for (0..n) |i| if (parent[i] == i) try roots.append(arena, @intCast(i));
    std.mem.sort(u32, roots.items, earliest, namedFirst);
    const number = try arena.alloc(u32, n);
    for (roots.items, 0..) |r, k| number[r] = @intCast(k);
    const out = try arena.alloc(u32, n);
    for (out, 0..) |*m, i| m.* = number[root(parent, @intCast(i))];
    return out;
}

fn namedFirst(earliest: []const u32, a: u32, b: u32) bool {
    return earliest[a] < earliest[b] or (earliest[a] == earliest[b] and a < b);
}

fn root(parent: []u32, x: u32) u32 {
    var r = x;
    while (parent[r] != r) r = parent[r];
    return r;
}

fn unite(parent: []u32, a: u32, b: u32) void {
    const ra = root(parent, a);
    const rb = root(parent, b);
    if (ra < rb) parent[rb] = ra else if (rb < ra) parent[ra] = rb;
}

test "stands-for classes: backward one-way blocks but is never a forward head" {
    try std.testing.expectEqual(StandsFor.backward_one_way, standsForClass(.filled, .none));
    try std.testing.expectEqual(StandsFor.forward_one_way, standsForClass(.none, .open));
    try std.testing.expectEqual(StandsFor.arrow_free, standsForClass(.circle, .cross));
    try std.testing.expectEqual(StandsFor.directed, standsForClass(.filled, .filled));
    try std.testing.expectEqual(StandsFor.directed, mergeStandsFor(.forward_one_way, .backward_one_way));

    try std.testing.expect(prim.memberBlocks(.none, .none, .backward_one_way));
    const proxy: Edge = .{
        .id = 0,
        .from = 0,
        .to = 1,
        .kind = .solid,
        .arrow_from = .none,
        .arrow_to = .none,
        .label = null,
        .stands_for = .backward_one_way,
    };
    try std.testing.expect(!forwardOneWayHead(proxy));
    try std.testing.expect(!arrowFree(proxy));
    try std.testing.expect(!undecorated(proxy));
}
