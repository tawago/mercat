const std = @import("std");
const prim = @import("prim");
const sg = @import("../sem_graph.zig");
const sketch = @import("../sketch.zig");

pub const Crossing = @import("bridge_types.zig").Crossing;

pub const PartIndex = struct {
    names: []const sg.NodeId = &.{},

    pub fn slotOf(self: PartIndex, name: sg.NodeId) ?u32 {
        return @intCast(std.mem.indexOfScalar(sg.NodeId, self.names, name) orelse return null);
    }

    pub fn holds(self: PartIndex, name: sg.NodeId) bool {
        return self.slotOf(name) != null;
    }
};

pub const Arrival = struct { to: sg.NodeId, side: sketch.Dir4, label_w: u32 = 0, end_w: u32 = 0, head: bool = true, edge: sg.EdgeId };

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

pub const Piece = struct { graph: sg.SemGraph, cluster_id: ?sg.ClusterId, index: PartIndex };

pub const SuperNode = struct { outer_node: sg.NodeId, cluster_id: sg.ClusterId, child_piece: usize, synthetic: bool = false };

pub const SplitResult = struct {
    pieces: []const Piece,
    supers: []const SuperNode,
    crossings: []const Crossing,
    arrivals: []const Arrival,
    departures: []const Departure,
    end_labels: []const prim.EndLabels = &.{},
    end_side: []const bool = &.{},

    pub fn childInherited(self: SplitResult, arena: std.mem.Allocator, piece_idx: usize) error{OutOfMemory}!Inherited {
        const index = self.pieces[piece_idx].index;
        var arrivals: std.ArrayListUnmanaged(Arrival) = .empty;
        var departures: std.ArrayListUnmanaged(Departure) = .empty;
        for (self.arrivals) |a| if (index.holds(a.to)) try arrivals.append(arena, a);
        for (self.departures) |d| if (index.holds(d.from)) try departures.append(arena, d);
        return .{ .arrivals = arrivals.items, .departures = departures.items };
    }

    pub fn isFlat(self: SplitResult) bool {
        return self.pieces.len == 1 and self.supers.len == 0;
    }

    pub fn superIndex(self: SplitResult, outer_node: sg.NodeId) ?usize {
        for (self.supers, 0..) |s, i| if (s.outer_node == outer_node) return i;
        return null;
    }

    pub fn isSuper(self: SplitResult, outer_node: sg.NodeId) bool {
        return self.superIndex(outer_node) != null;
    }
};

pub fn split(arena: std.mem.Allocator, graph: sg.SemGraph, inherited: Inherited) error{OutOfMemory}!SplitResult {
    var tops: std.ArrayListUnmanaged(usize) = .empty;
    for (graph.clusters, 0..) |c, ci| if (c.parent == null) try tops.append(arena, ci);
    const pieces = try arena.alloc(Piece, tops.items.len + 1);
    if (tops.items.len == 0) {
        var part = graph;
        part.nodes = try withMolecules(arena, graph, graph.nodes, &.{});
        pieces[0] = .{ .graph = part, .cluster_id = null, .index = .{} };
        return .{ .pieces = pieces, .supers = &.{}, .crossings = &.{}, .arrivals = inherited.arrivals, .departures = inherited.departures };
    }
    const supers = try arena.alloc(SuperNode, tops.items.len);
    for (tops.items, 0..) |ci, k| {
        pieces[k + 1] = try buildChild(arena, graph, graph.clusters[ci]);
        supers[k] = .{ .outer_node = undefined, .cluster_id = graph.clusters[ci].id, .child_piece = k + 1, .synthetic = graph.clusters[ci].synthetic };
    }
    const crossings = try buildOuter(arena, graph, tops.items, supers, &pieces[0]);
    const legs = try legsOf(arena, graph, crossings, inherited, null);
    return .{ .pieces = pieces, .supers = supers, .crossings = crossings, .arrivals = legs.arrivals, .departures = legs.departures, .end_labels = graph.end_labels, .end_side = graph.end_side };
}

pub fn giveRoom(arena: std.mem.Allocator, graph: sg.SemGraph, sr: SplitResult, inherited: Inherited, ranks: []const u32) error{OutOfMemory}!SplitResult {
    var out = sr;
    const legs = try legsOf(arena, graph, sr.crossings, inherited, .{ .graph = graph, .crossings = sr.crossings, .inherited = inherited, .supers = sr.supers, .outer = sr.pieces[0].index, .ranks = ranks });
    out.arrivals = legs.arrivals;
    out.departures = legs.departures;
    return out;
}

fn parentOf(graph: sg.SemGraph, cid: sg.ClusterId) ?sg.ClusterId {
    for (graph.clusters) |c| if (c.id == cid) return c.parent;
    return null;
}

fn isDescendant(graph: sg.SemGraph, d: sg.ClusterId, anc: sg.ClusterId) bool {
    var cur = parentOf(graph, d);
    while (cur) |c| : (cur = parentOf(graph, c)) if (c == anc) return true;
    return false;
}

fn inSubtree(graph: sg.SemGraph, id: sg.NodeId, c: sg.ClusterId) bool {
    const nc = graph.clusterOf(id) orelse return false;
    return nc == c or isDescendant(graph, nc, c);
}

fn topClusterOf(graph: sg.SemGraph, id: sg.NodeId) ?sg.ClusterId {
    var cur = graph.clusterOf(id) orelse return null;
    while (parentOf(graph, cur)) |p| cur = p;
    return cur;
}

fn legsOf(arena: std.mem.Allocator, graph: sg.SemGraph, crossings: []const Crossing, inherited: Inherited, room: ?Legs) error{OutOfMemory}!Inherited {
    var arrivals: std.ArrayListUnmanaged(Arrival) = .empty;
    try arrivals.appendSlice(arena, inherited.arrivals);
    var departures: std.ArrayListUnmanaged(Departure) = .empty;
    try departures.appendSlice(arena, inherited.departures);
    for (crossings) |c| {
        const head = c.arrow_to != .none;
        const to_top = topClusterOf(graph, c.to);
        const from_top = topClusterOf(graph, c.from);
        var at_arrival: u32 = 0;
        var at_departure: u32 = 0;
        const w: u32 = if (c.label) |label| prim.displayWidth(label) else 0;
        if (room) |legs| if (w > 0 and legs.forward(c)) {
            if (head and to_top != null and (c.private or legs.lone(c.to, true))) {
                at_arrival = w;
            } else if (from_top != null and (c.private or legs.lone(c.from, false))) {
                at_departure = w;
            }
        };
        const against = c.private and if (room) |legs| legs.backward(c) else false;
        const exit = if (against) exitSide(graph.direction).reverse() else exitSide(graph.direction);
        if (head or (c.private and to_top != null)) try arrivals.append(arena, .{ .to = c.to, .side = exit.reverse(), .label_w = at_arrival, .end_w = c.end_w[1], .head = head, .edge = c.id });
        if (from_top != null) try departures.append(arena, .{ .from = c.from, .side = exit, .label_w = at_departure, .tail = c.arrow_from != .none, .end_w = c.end_w[0], .edge = c.id });
    }
    return .{ .arrivals = arrivals.items, .departures = departures.items };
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

    fn backward(self: Legs, c: Crossing) bool {
        return self.rank(c.to) < self.rank(c.from);
    }

    fn lone(self: Legs, member: sg.NodeId, arrival: bool) bool {
        var n: usize = 0;
        for (self.crossings) |c| {
            if ((arrival and c.arrow_to == .none) or !self.forward(c)) continue;
            n += @intFromBool((if (arrival) c.to else c.from) == member);
        }
        if (arrival) {
            for (self.inherited.arrivals) |a| n += @intFromBool(a.to == member);
        } else for (self.inherited.departures) |d| n += @intFromBool(d.from == member);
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

fn buildChild(arena: std.mem.Allocator, graph: sg.SemGraph, c: sg.Cluster) error{OutOfMemory}!Piece {
    var ids: std.ArrayListUnmanaged(sg.NodeId) = .empty;
    try ids.appendSlice(arena, c.members);
    for (graph.nodes) |n| if (n.cluster) |nc| if (isDescendant(graph, nc, c.id)) try ids.append(arena, n.id);
    const nodes = try arena.alloc(sg.Node, ids.items.len);
    for (ids.items, nodes) |name, *n| {
        n.* = graph.nodeById(name).?;
        if (n.cluster == c.id) n.cluster = null;
    }
    var clusters: std.ArrayListUnmanaged(sg.Cluster) = .empty;
    for (graph.clusters) |d| if (isDescendant(graph, d.id, c.id)) {
        try clusters.append(arena, d);
        if (d.parent == c.id) clusters.items[clusters.items.len - 1].parent = null;
    };
    var edges: std.ArrayListUnmanaged(sg.Edge) = .empty;
    for (graph.edges) |e| if (inSubtree(graph, e.from, c.id) and inSubtree(graph, e.to, c.id)) try edges.append(arena, pieceEdge(e));
    var child = graph;
    child.direction = c.direction orelse graph.direction;
    child.nodes = nodes;
    child.edges = edges.items;
    child.clusters = clusters.items;
    child.arena = null;
    return .{ .graph = child, .cluster_id = c.id, .index = .{ .names = ids.items } };
}

const Seen = struct { from: sg.NodeId, to: sg.NodeId, key: ?u8, edge: u32, members: std.ArrayListUnmanaged(sg.EdgeId) = .empty };

fn buildOuter(arena: std.mem.Allocator, graph: sg.SemGraph, tops: []const usize, supers: []SuperNode, piece: *Piece) error{OutOfMemory}![]const Crossing {
    var nodes: std.ArrayListUnmanaged(sg.Node) = .empty;
    var names: std.ArrayListUnmanaged(sg.NodeId) = .empty;
    var first_free: sg.NodeId = 0;
    for (graph.nodes) |n| {
        first_free = @max(first_free, n.id + 1);
        if (n.cluster != null) continue;
        try names.append(arena, n.id);
        try nodes.append(arena, n);
    }
    for (tops, supers, first_free..) |ci, *super, id| {
        const c = graph.clusters[ci];
        super.outer_node = @intCast(id);
        try names.append(arena, super.outer_node);
        try nodes.append(arena, .{ .id = super.outer_node, .raw_id = c.raw_id, .label = c.label, .shape = .rect, .classes = &.{}, .cluster = null, .named = firstNamed(graph, c.id) });
    }

    var edges: std.ArrayListUnmanaged(sg.Edge) = .empty;
    var crossings: std.ArrayListUnmanaged(Crossing) = .empty;
    var seen: std.ArrayListUnmanaged(Seen) = .empty;
    next: for (graph.edges) |e| {
        const fa = topClusterOf(graph, e.from);
        const ta = topClusterOf(graph, e.to);
        if (fa == null and ta == null) try edges.append(arena, pieceEdge(e));
        if (fa == ta) continue;
        const id = e.declaredId();
        try crossings.append(arena, .{ .id = id, .from = e.from, .to = e.to, .kind = e.kind, .arrow_from = e.arrow_from, .arrow_to = e.arrow_to, .label = e.label, .private = e.share_key == null, .share_key = e.share_key, .end_w = endWidths(graph, e) });
        const rf = outerRepr(graph, supers, e.from);
        const rt = outerRepr(graph, supers, e.to);
        if (rf == rt) continue;
        const class = sg.standsForClass(e.arrow_from, e.arrow_to);
        if (e.share_key != null) for (seen.items) |*pair| {
            if (pair.from != rf or pair.to != rt or pair.key != e.share_key) continue;
            edges.items[pair.edge].stands_for = sg.mergeStandsFor(edges.items[pair.edge].stands_for, class);
            try pair.members.append(arena, id);
            continue :next;
        };
        try seen.append(arena, .{ .from = rf, .to = rt, .key = e.share_key, .edge = @intCast(edges.items.len) });
        try seen.items[seen.items.len - 1].members.append(arena, id);
        try edges.append(arena, .{ .id = id, .from = rf, .to = rt, .kind = e.kind, .arrow_from = .none, .arrow_to = .none, .label = null, .stands_for = class, .share_key = e.share_key, .earlier = if (e.earlier) |n| (if (n == e.from) rf else rt) else null });
    }
    for (seen.items) |p| edges.items[p.edge].stands_for_edges = p.members.items;

    var outer = graph;
    outer.nodes = try withMolecules(arena, graph, nodes.items, supers);
    outer.edges = edges.items;
    outer.clusters = &.{};
    outer.arena = null;
    piece.* = .{ .graph = outer, .cluster_id = null, .index = .{ .names = names.items } };
    return crossings.items;
}

fn endWidths(graph: sg.SemGraph, e: sg.Edge) [2]u32 {
    var out: [2]u32 = .{ 0, 0 };
    if (e.declaredId() >= graph.end_labels.len) return out;
    for (graph.end_labels[e.declaredId()]) |maybe| if (maybe) |el| {
        out[@intFromBool(el.node != e.from)] = @intCast(prim.displayWidth(el.text));
    };
    return out;
}

fn firstNamed(graph: sg.SemGraph, top: sg.ClusterId) u32 {
    var first: u32 = std.math.maxInt(u32);
    for (graph.nodes) |n| if (topClusterOf(graph, n.id) == top) {
        first = @min(first, n.named);
    };
    return first;
}

fn withMolecules(arena: std.mem.Allocator, graph: sg.SemGraph, part: []const sg.Node, supers: []const SuperNode) error{OutOfMemory}![]sg.Node {
    const stamps = try arena.alloc([]const u32, part.len);
    const named = try arena.alloc(u32, part.len);
    for (part, stamps, named) |n, *held, *at| {
        at.* = n.named;
        var all: std.ArrayListUnmanaged(u32) = .empty;
        for (supers) |s| {
            if (s.outer_node != n.id) continue;
            for (graph.nodes) |m| if (topClusterOf(graph, m.id) == s.cluster_id) try all.append(arena, m.graph_molecule);
            break;
        } else try all.append(arena, n.graph_molecule);
        held.* = all.items;
    }
    const out = try arena.dupe(sg.Node, part);
    for (out, try sg.partMolecules(arena, stamps, named)) |*n, m| n.molecule = m;
    return out;
}

fn pieceEdge(e: sg.Edge) sg.Edge {
    var out = e;
    out.id = e.declaredId();
    out.origin = e.declaredId();
    out.fusion_closed = false;
    return out;
}

fn outerRepr(graph: sg.SemGraph, supers: []const SuperNode, id: sg.NodeId) sg.NodeId {
    const cid = topClusterOf(graph, id) orelse return id;
    for (supers) |s| if (s.cluster_id == cid) return s.outer_node;
    return id;
}
