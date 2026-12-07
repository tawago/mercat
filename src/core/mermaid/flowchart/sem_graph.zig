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
    /// Its place in the order the source first names the nodes; the node list may keep another.
    named: u32 = 0,
    /// The molecule nodes of the whole Graph it is in, stamped once at the top; a node cut into a
    /// part keeps it.
    graph_molecule: u32 = 0,
    /// Its molecule nodes in its part, numbered in the order the source names them. The cut sets
    /// it from the stamps, never from the cut Graph's edges.
    molecule: u32 = 0,
};

/// Where the head lines (all lines, without compartments) may break to fit a width.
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
    /// The declared edges a pre-stitching edge stands for; empty for every other edge.
    stands_for_edges: []const EdgeId = &.{},
    origin: EdgeId = SENTINEL,
    /// Edges share ink only with edges of the same key; null never shares.
    share_key: ?u8 = 0,
    /// The fusion licence is closed to this edge's sharing group.
    fusion_closed: bool = false,
    /// The node that goes on the earlier layer; null for the source.
    earlier: ?NodeId = null,

    pub fn declaredId(self: Edge) EdgeId {
        return if (self.origin == SENTINEL) self.id else self.origin;
    }

    pub fn isStandIn(self: Edge) bool {
        return self.stands_for_edges.len != 0;
    }

    /// The declared edge this edge answers as: itself, or the one edge it stands for; null when it stands for several.
    pub fn answersAs(self: Edge) ?EdgeId {
        return switch (self.stands_for_edges.len) {
            0 => self.declaredId(),
            1 => self.stands_for_edges[0],
            else => null,
        };
    }

    /// The end labels of the edge it answers as, at the ends this edge holds.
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
    /// Indexed by declared edge id; empty when no edge is coloured.
    edge_colours: []const ?prim.Rgb = &.{},
    /// Indexed by declared edge id; empty when no edge has end labels.
    end_labels: []const prim.EndLabels = &.{},
    /// Indexed by declared edge id: the edge's ends read on the end side, right of a vertical end
    /// run and below a horizontal one, so no other text stands where it reads as one of them.
    /// Empty when no edge's ends do.
    end_side: []const bool = &.{},
    skipped_lines: u32 = 0,
    /// Two edges' ink may run together where their routes meet, outside a rail the plan records.
    sharing_by_place: bool = true,
    /// The decoration at a shared tree's convergent node keeps one plain rail cell as its base.
    plain_base: bool = false,
    /// A decorated member of a rail keeps one plain cell between its decoration and the rail.
    plain_member_base: bool = false,
    /// The members of one realized bundle turn onto their rail on one line.
    one_rail_line: bool = false,
    /// Two divergent nodes related by an edge the closure licence does not judge share no rail.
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

/// The Graph with each node stamped with the molecule nodes of the whole Graph it is in. An edge
/// connects its two nodes, read without direction, whatever its kind; an edge from a node to
/// itself connects nothing.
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

/// A part's molecule nodes, one number for each of its nodes. `stamps[i]` are the whole Graph's
/// molecule nodes node `i` stands for: its own, or for a pre-cluster those of every node its
/// cluster holds. Two nodes sharing a stamp are in one molecule nodes, and so through any node of
/// the part. They are numbered in the order the source names them (`named`), ties in list order.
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

/// The smaller index stays the root, so a root is the first node of its molecule nodes.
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
