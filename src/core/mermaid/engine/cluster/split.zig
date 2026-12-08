const std = @import("std");
const prim = @import("prim");
const sg = @import("../sem_graph.zig");
const sketch = @import("../sketch.zig");
const bridge_types = @import("bridge_types.zig");
const part_index = @import("part_index.zig");

pub const Crossing = bridge_types.Crossing;
pub const PartIndex = part_index.PartIndex;

/// `end_w` is the display width of the end label at this end, 0 for none.
/// `edge` is the boundary-crossing edge's name; an arrival is its target end.
pub const Arrival = struct { to: sg.NodeId, side: sketch.Dir4, label_w: u32 = 0, end_w: u32 = 0, head: bool = true, edge: sg.EdgeId };

/// `edge` is the boundary-crossing edge's name; a departure is its source end.
pub const Departure = struct { from: sg.NodeId, side: sketch.Dir4, label_w: u32 = 0, tail: bool = false, end_w: u32 = 0, edge: sg.EdgeId };

pub const Inherited = struct {
    arrivals: []const Arrival = &.{},
    departures: []const Departure = &.{},
};

pub fn exitSide(dir: sg.Direction) sketch.Dir4 {
    return switch (dir) {
        .TD => .south,
        .BT => .north,
        .LR => .east,
        .RL => .west,
    };
}

pub fn entrySide(dir: sg.Direction) sketch.Dir4 {
    return switch (dir) {
        .TD => .north,
        .BT => .south,
        .LR => .west,
        .RL => .east,
    };
}

pub const Piece = struct {
    graph: sg.SemGraph,
    cluster_id: ?sg.ClusterId,
    index: PartIndex,
};

pub const SuperNode = struct {
    outer_node: sg.NodeId,
    cluster_id: sg.ClusterId,
    child_piece: usize,
    synthetic: bool = false,
};

pub const SplitResult = struct {
    pieces: []const Piece,
    supers: []const SuperNode,
    crossings: []const Crossing,
    arrivals: []const Arrival,
    departures: []const Departure,
    /// The cut graph's end labels.
    end_labels: []const prim.EndLabels = &.{},
    /// The cut graph's end sides.
    end_side: []const bool = &.{},

    pub fn childArrivals(self: SplitResult, arena: std.mem.Allocator, piece_idx: usize) error{OutOfMemory}![]const Arrival {
        var out: std.ArrayListUnmanaged(Arrival) = .empty;
        for (self.arrivals) |a| if (self.pieces[piece_idx].index.holds(a.to)) try out.append(arena, a);
        return out.toOwnedSlice(arena);
    }

    pub fn childDepartures(self: SplitResult, arena: std.mem.Allocator, piece_idx: usize) error{OutOfMemory}![]const Departure {
        var out: std.ArrayListUnmanaged(Departure) = .empty;
        for (self.departures) |d| if (self.pieces[piece_idx].index.holds(d.from)) try out.append(arena, d);
        return out.toOwnedSlice(arena);
    }

    pub fn childInherited(self: SplitResult, arena: std.mem.Allocator, piece_idx: usize) error{OutOfMemory}!Inherited {
        return .{ .arrivals = try self.childArrivals(arena, piece_idx), .departures = try self.childDepartures(arena, piece_idx) };
    }

    pub fn isFlat(self: SplitResult) bool {
        return self.pieces.len == 1 and self.supers.len == 0;
    }

    pub fn superIndex(self: SplitResult, outer_node: sg.NodeId) ?usize {
        for (self.supers, 0..) |s, i| {
            if (s.outer_node == outer_node) return i;
        }
        return null;
    }

    pub fn isSuper(self: SplitResult, outer_node: sg.NodeId) bool {
        return self.superIndex(outer_node) != null;
    }
};

pub fn split(arena: std.mem.Allocator, graph: sg.SemGraph, inherited: Inherited) error{OutOfMemory}!SplitResult {
    if (cuttable(graph)) return cut(arena, graph, inherited);
    return identity(arena, graph, inherited);
}

pub fn giveRoom(arena: std.mem.Allocator, graph: sg.SemGraph, sr: SplitResult, inherited: Inherited, ranks: []const u32) error{OutOfMemory}!SplitResult {
    var out = sr;
    const legs = try legsOf(arena, graph, sr.crossings, inherited, .{
        .graph = graph,
        .crossings = sr.crossings,
        .inherited = inherited,
        .supers = sr.supers,
        .outer = sr.pieces[0].index,
        .ranks = ranks,
    });
    out.arrivals = legs.arrivals;
    out.departures = legs.departures;
    return out;
}

fn identity(arena: std.mem.Allocator, graph: sg.SemGraph, inherited: Inherited) error{OutOfMemory}!SplitResult {
    const pieces = try arena.alloc(Piece, 1);
    var part = graph;
    part.nodes = try withMolecules(arena, graph, graph.nodes, &.{});
    pieces[0] = .{ .graph = part, .cluster_id = null, .index = .{} };
    return .{ .pieces = pieces, .supers = &.{}, .crossings = &.{}, .arrivals = inherited.arrivals, .departures = inherited.departures };
}

fn cuttable(graph: sg.SemGraph) bool {
    for (graph.clusters) |c| {
        if (c.parent == null) return true;
    }
    return false;
}

fn parentOf(graph: sg.SemGraph, cid: sg.ClusterId) ?sg.ClusterId {
    for (graph.clusters) |c| {
        if (c.id == cid) return c.parent;
    }
    return null;
}

fn topAncestor(graph: sg.SemGraph, cid: sg.ClusterId) sg.ClusterId {
    var cur = cid;
    while (parentOf(graph, cur)) |p| cur = p;
    return cur;
}

fn isDescendant(graph: sg.SemGraph, d: sg.ClusterId, anc: sg.ClusterId) bool {
    if (d == anc) return false;
    var cur: ?sg.ClusterId = d;
    while (cur) |c| : (cur = parentOf(graph, c)) {
        if (c == anc) return true;
    }
    return false;
}

fn inSubtree(graph: sg.SemGraph, id: sg.NodeId, c: sg.ClusterId) bool {
    const nc = graph.clusterOf(id) orelse return false;
    return nc == c or isDescendant(graph, nc, c);
}

fn topClusterOf(graph: sg.SemGraph, id: sg.NodeId) ?sg.ClusterId {
    const nc = graph.clusterOf(id) orelse return null;
    return topAncestor(graph, nc);
}

fn cut(arena: std.mem.Allocator, graph: sg.SemGraph, inherited: Inherited) error{OutOfMemory}!SplitResult {
    var tops: std.ArrayListUnmanaged(usize) = .empty;
    for (graph.clusters, 0..) |c, ci| {
        if (c.parent == null) try tops.append(arena, ci);
    }
    const ntop = tops.items.len;

    const pieces = try arena.alloc(Piece, ntop + 1);
    const supers = try arena.alloc(SuperNode, ntop);

    for (tops.items, 0..) |ci, k| {
        pieces[k + 1] = try buildChild(arena, graph, graph.clusters[ci]);
        supers[k] = .{
            .outer_node = undefined,
            .cluster_id = graph.clusters[ci].id,
            .child_piece = k + 1,
            .synthetic = graph.clusters[ci].synthetic,
        };
    }

    const ob = try buildOuter(arena, graph, tops.items, supers);
    pieces[0] = ob.piece;

    const legs = try legsOf(arena, graph, ob.crossings, inherited, null);

    return .{
        .pieces = pieces,
        .supers = supers,
        .crossings = ob.crossings,
        .arrivals = legs.arrivals,
        .departures = legs.departures,
        .end_labels = graph.end_labels,
        .end_side = graph.end_side,
    };
}

const LegLists = struct { arrivals: []const Arrival, departures: []const Departure };

fn legsOf(arena: std.mem.Allocator, graph: sg.SemGraph, crossings: []const Crossing, inherited: Inherited, room: ?Legs) error{OutOfMemory}!LegLists {
    var arrivals: std.ArrayListUnmanaged(Arrival) = .empty;
    try arrivals.appendSlice(arena, inherited.arrivals);
    var departures: std.ArrayListUnmanaged(Departure) = .empty;
    try departures.appendSlice(arena, inherited.departures);
    for (crossings) |c| {
        const to_top = if (c.arrow_to != .none) topClusterOf(graph, c.to) else null;
        const from_top = topClusterOf(graph, c.from);
        var at_arrival: u32 = 0;
        var at_departure: u32 = 0;
        const w: u32 = if (c.label) |label| prim.displayWidth(label) else 0;
        if (room) |legs| {
            if (w > 0 and legs.forward(c)) {
                if (to_top != null and (c.private or legs.lone(c.to, true))) {
                    at_arrival = w;
                } else if (from_top != null and (c.private or legs.lone(c.from, false))) {
                    at_departure = w;
                }
            }
        }
        const against = c.private and if (room) |legs| legs.backward(c) else false;
        const entry = if (against) exitSide(graph.direction) else entrySide(graph.direction);
        const exit = if (against) entrySide(graph.direction) else exitSide(graph.direction);
        if (c.arrow_to != .none) {
            try arrivals.append(arena, .{ .to = c.to, .side = entry, .label_w = at_arrival, .end_w = c.end_w[1], .edge = c.id });
        } else if (c.private and topClusterOf(graph, c.to) != null) {
            try arrivals.append(arena, .{ .to = c.to, .side = entry, .end_w = c.end_w[1], .head = false, .edge = c.id });
        }
        if (from_top != null) try departures.append(arena, .{ .from = c.from, .side = exit, .label_w = at_departure, .tail = c.arrow_from != .none, .end_w = c.end_w[0], .edge = c.id });
    }
    return .{ .arrivals = try arrivals.toOwnedSlice(arena), .departures = try departures.toOwnedSlice(arena) };
}

const Legs = struct {
    graph: sg.SemGraph,
    crossings: []const Crossing,
    inherited: Inherited,
    supers: []const SuperNode,
    outer: PartIndex,
    ranks: []const u32,

    fn rank(self: Legs, node: sg.NodeId) u32 {
        return self.ranks[self.outer.slotOf(outerRepr(self.graph, self.supers, node)).?];
    }

    fn forward(self: Legs, c: Crossing) bool {
        return self.rank(c.to) > self.rank(c.from);
    }

    /// The crossing runs against the flow: its target stands in an earlier layer than its source.
    fn backward(self: Legs, c: Crossing) bool {
        return self.rank(c.to) < self.rank(c.from);
    }

    fn lone(self: Legs, member: sg.NodeId, arrival: bool) bool {
        var n: usize = 0;
        for (self.crossings) |c| {
            if (arrival and c.arrow_to == .none) continue;
            if (!self.forward(c)) continue;
            n += @intFromBool((if (arrival) c.to else c.from) == member);
        }
        if (arrival) {
            for (self.inherited.arrivals) |a| n += @intFromBool(a.to == member);
        } else {
            for (self.inherited.departures) |d| n += @intFromBool(d.from == member);
        }
        return n == 1;
    }
};

pub fn hasLabelledCrossing(graph: sg.SemGraph) bool {
    for (graph.edges) |e| {
        if (e.labelText() == null or e.from == e.to) continue;
        if (graph.clusterOf(e.from) != graph.clusterOf(e.to)) return true;
    }
    return false;
}

const OuterBuild = struct { piece: Piece, crossings: []const Crossing };

fn buildChild(arena: std.mem.Allocator, graph: sg.SemGraph, c: sg.Cluster) error{OutOfMemory}!Piece {
    var ids: std.ArrayListUnmanaged(sg.NodeId) = .empty;
    for (c.members) |mid| try ids.append(arena, mid);
    for (graph.nodes) |n| {
        const nc = n.cluster orelse continue;
        if (nc != c.id and isDescendant(graph, nc, c.id)) try ids.append(arena, n.id);
    }
    const k = ids.items.len;

    const nodes = try arena.alloc(sg.Node, k);
    for (ids.items, nodes) |name, *n| {
        const src = graph.nodeById(name).?;
        n.* = pieceNode(src, withoutRoot(src.cluster, c.id));
    }

    var child_clusters: std.ArrayListUnmanaged(sg.Cluster) = .empty;
    for (graph.clusters) |d| {
        if (!isDescendant(graph, d.id, c.id)) continue;
        try child_clusters.append(arena, .{
            .id = d.id,
            .raw_id = d.raw_id,
            .label = d.label,
            .parent = withoutRoot(d.parent, c.id),
            .members = d.members,
            .sub_clusters = d.sub_clusters,
            .direction = d.direction,
            .synthetic = d.synthetic,
        });
    }

    var edges: std.ArrayListUnmanaged(sg.Edge) = .empty;
    for (graph.edges) |e| {
        if (inSubtree(graph, e.from, c.id) and inSubtree(graph, e.to, c.id)) {
            try edges.append(arena, pieceEdge(e));
        }
    }

    var child_graph = graph;
    child_graph.direction = c.direction orelse graph.direction;
    child_graph.nodes = nodes;
    child_graph.edges = try edges.toOwnedSlice(arena);
    child_graph.clusters = try child_clusters.toOwnedSlice(arena);
    child_graph.arena = null;
    return .{ .graph = child_graph, .cluster_id = c.id, .index = .{ .names = ids.items } };
}

fn buildOuter(arena: std.mem.Allocator, graph: sg.SemGraph, tops: []const usize, supers: []SuperNode) error{OutOfMemory}!OuterBuild {
    var nodes: std.ArrayListUnmanaged(sg.Node) = .empty;
    var names: std.ArrayListUnmanaged(sg.NodeId) = .empty;

    for (graph.nodes) |n| {
        if (n.cluster != null) continue;
        try names.append(arena, n.id);
        try nodes.append(arena, pieceNode(n, null));
    }

    const first_free: sg.NodeId = @intCast(part_index.nameSpan(graph.nodes));
    for (tops, 0..) |ci, k| {
        const c = graph.clusters[ci];
        const super_id: sg.NodeId = first_free + @as(sg.NodeId, @intCast(k));
        try names.append(arena, super_id);
        try nodes.append(arena, .{
            .id = super_id,
            .raw_id = c.raw_id,
            .label = c.label,
            .shape = .rect,
            .classes = &.{},
            .cluster = null,
            .named = firstNamed(graph, c.id),
        });
        supers[k].outer_node = super_id;
    }

    var edges: std.ArrayListUnmanaged(sg.Edge) = .empty;
    var crossings: std.ArrayListUnmanaged(Crossing) = .empty;
    var seen: std.ArrayListUnmanaged(SeenPair) = .empty;

    for (graph.edges) |e| {
        const fa = topClusterOf(graph, e.from);
        const ta = topClusterOf(graph, e.to);
        if (fa == null and ta == null) {
            try edges.append(arena, pieceEdge(e));
        } else if (sameCluster(fa, ta)) {} else {
            try crossings.append(arena, .{
                .id = e.declaredId(),
                .from = e.from,
                .to = e.to,
                .kind = e.kind,
                .arrow_from = e.arrow_from,
                .arrow_to = e.arrow_to,
                .label = e.label,
                .private = e.share_key == null,
                .share_key = e.share_key,
                .end_w = endWidths(graph, e),
            });
            const rf = outerRepr(graph, supers, e.from);
            const rt = outerRepr(graph, supers, e.to);
            if (rf == rt) continue;
            const class = sg.standsForClass(e.arrow_from, e.arrow_to);
            if (seenIndex(seen.items, rf, rt, e.share_key)) |i| {
                const pair = &seen.items[i];
                edges.items[pair.edge].stands_for =
                    sg.mergeStandsFor(edges.items[pair.edge].stands_for, class);
                try pair.members.append(arena, e.declaredId());
                continue;
            }
            var members: std.ArrayListUnmanaged(sg.EdgeId) = .empty;
            try members.append(arena, e.declaredId());
            try seen.append(arena, .{ .from = rf, .to = rt, .key = e.share_key, .edge = @intCast(edges.items.len), .members = members });
            try edges.append(arena, .{
                .id = e.declaredId(),
                .from = rf,
                .to = rt,
                .kind = e.kind,
                .arrow_from = .none,
                .arrow_to = .none,
                .label = null,
                .stands_for = class,
                .share_key = e.share_key,
                .earlier = if (e.earlier) |n| (if (n == e.from) rf else rt) else null,
            });
        }
    }
    for (seen.items) |p| edges.items[p.edge].stands_for_edges = p.members.items;

    var outer_graph = graph;
    outer_graph.nodes = try withMolecules(arena, graph, nodes.items, supers);
    outer_graph.edges = try edges.toOwnedSlice(arena);
    outer_graph.clusters = &.{};
    outer_graph.arena = null;
    return .{
        .piece = .{ .graph = outer_graph, .cluster_id = null, .index = .{ .names = try names.toOwnedSlice(arena) } },
        .crossings = try crossings.toOwnedSlice(arena),
    };
}

fn endWidths(graph: sg.SemGraph, e: sg.Edge) [2]u32 {
    var out: [2]u32 = .{ 0, 0 };
    const id = e.declaredId();
    if (id >= graph.end_labels.len) return out;
    for (graph.end_labels[id]) |maybe| if (maybe) |el| {
        out[@intFromBool(el.node != e.from)] = @intCast(prim.displayWidth(el.text));
    };
    return out;
}

fn sameCluster(a: ?sg.ClusterId, b: ?sg.ClusterId) bool {
    return a != null and b != null and a.? == b.?;
}

fn withoutRoot(cluster: ?sg.ClusterId, root: sg.ClusterId) ?sg.ClusterId {
    return if (cluster == root) null else cluster;
}

/// A pre-cluster is named where the source first names a node its cluster holds.
fn firstNamed(graph: sg.SemGraph, top: sg.ClusterId) u32 {
    var first: u32 = std.math.maxInt(u32);
    for (graph.nodes) |n| {
        if (topClusterOf(graph, n.id) == top) first = @min(first, n.named);
    }
    return first;
}

/// The part's nodes with their molecule nodes set from the stamps: a plain node holds its own, a
/// pre-cluster those of every node its cluster holds.
fn withMolecules(arena: std.mem.Allocator, graph: sg.SemGraph, part: []const sg.Node, supers: []const SuperNode) error{OutOfMemory}![]sg.Node {
    const stamps = try arena.alloc([]const u32, part.len);
    const named = try arena.alloc(u32, part.len);
    for (part, stamps, named) |n, *held, *at| {
        at.* = n.named;
        held.* = try heldStamps(arena, graph, supers, n);
    }
    const molecules = try sg.partMolecules(arena, stamps, named);
    const out = try arena.dupe(sg.Node, part);
    for (out, molecules) |*n, m| n.molecule = m;
    return out;
}

fn heldStamps(arena: std.mem.Allocator, graph: sg.SemGraph, supers: []const SuperNode, n: sg.Node) error{OutOfMemory}![]const u32 {
    for (supers) |s| {
        if (s.outer_node != n.id) continue;
        var held: std.ArrayListUnmanaged(u32) = .empty;
        for (graph.nodes) |m| {
            if (topClusterOf(graph, m.id) == s.cluster_id) try held.append(arena, m.graph_molecule);
        }
        return held.toOwnedSlice(arena);
    }
    return arena.dupe(u32, &.{n.graph_molecule});
}

fn pieceNode(src: sg.Node, cluster: ?sg.ClusterId) sg.Node {
    var n = src;
    n.cluster = cluster;
    return n;
}

fn pieceEdge(e: sg.Edge) sg.Edge {
    return .{
        .id = e.declaredId(),
        .from = e.from,
        .to = e.to,
        .kind = e.kind,
        .arrow_from = e.arrow_from,
        .arrow_to = e.arrow_to,
        .label = e.label,
        .stands_for = e.stands_for,
        .stands_for_edges = e.stands_for_edges,
        .origin = e.declaredId(),
        .share_key = e.share_key,
        .earlier = e.earlier,
    };
}

const SeenPair = struct { from: sg.NodeId, to: sg.NodeId, key: ?u8, edge: u32, members: std.ArrayListUnmanaged(sg.EdgeId) };

fn seenIndex(seen: []const SeenPair, f: sg.NodeId, t: sg.NodeId, key: ?u8) ?u32 {
    const k = key orelse return null;
    for (seen, 0..) |p, i| {
        if (p.from == f and p.to == t and p.key == k) return @intCast(i);
    }
    return null;
}

fn outerRepr(graph: sg.SemGraph, supers: []const SuperNode, id: sg.NodeId) sg.NodeId {
    if (topClusterOf(graph, id)) |cid| {
        for (supers) |s| {
            if (s.cluster_id == cid) return s.outer_node;
        }
    }
    return id;
}
