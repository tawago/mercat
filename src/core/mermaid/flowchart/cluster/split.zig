const std = @import("std");
const prim = @import("prim");
const sg = @import("../sem_graph.zig");
const sketch = @import("../sketch.zig");
const bridge_types = @import("bridge_types.zig");

pub const Crossing = bridge_types.Crossing;

/// `end_w` is the display width of the end label at this end, 0 for none.
pub const Arrival = struct { to: sg.NodeId, side: sketch.Dir4, label_w: u32 = 0, end_w: u32 = 0, head: bool = true };

pub const Departure = struct { from: sg.NodeId, side: sketch.Dir4, label_w: u32 = 0, tail: bool = false, end_w: u32 = 0 };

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
    orig_ids: []const sg.NodeId,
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
    orig_node_count: usize,
    /// The cut graph's end labels, their nodes as that graph numbers them.
    end_labels: []const prim.EndLabels = &.{},

    pub fn childArrivals(self: SplitResult, arena: std.mem.Allocator, piece_idx: usize) error{OutOfMemory}![]const Arrival {
        var out: std.ArrayListUnmanaged(Arrival) = .empty;
        for (self.arrivals) |a| {
            for (self.pieces[piece_idx].orig_ids, 0..) |o, i| {
                if (o == a.to) {
                    var local = a;
                    local.to = @intCast(i);
                    try out.append(arena, local);
                }
            }
        }
        return out.toOwnedSlice(arena);
    }

    pub fn childDepartures(self: SplitResult, arena: std.mem.Allocator, piece_idx: usize) error{OutOfMemory}![]const Departure {
        var out: std.ArrayListUnmanaged(Departure) = .empty;
        for (self.departures) |d| {
            for (self.pieces[piece_idx].orig_ids, 0..) |o, i| {
                if (o == d.from) {
                    var local = d;
                    local.from = @intCast(i);
                    try out.append(arena, local);
                }
            }
        }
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
        .outer_ids = sr.pieces[0].orig_ids,
        .ranks = ranks,
    });
    out.arrivals = legs.arrivals;
    out.departures = legs.departures;
    return out;
}

fn identity(arena: std.mem.Allocator, graph: sg.SemGraph, inherited: Inherited) error{OutOfMemory}!SplitResult {
    const pieces = try arena.alloc(Piece, 1);
    pieces[0] = .{ .graph = graph, .cluster_id = null, .orig_ids = &.{} };
    return .{ .pieces = pieces, .supers = &.{}, .crossings = &.{}, .arrivals = inherited.arrivals, .departures = inherited.departures, .orig_node_count = graph.nodes.len };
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
        .orig_node_count = graph.nodes.len,
        .end_labels = graph.end_labels,
    };
}

/// `labels` with each node as the piece numbers it; an end whose node the piece does not hold is dropped.
fn pieceEndLabels(arena: std.mem.Allocator, labels: []const prim.EndLabels, orig: []const sg.NodeId) error{OutOfMemory}![]const prim.EndLabels {
    if (labels.len == 0) return labels;
    const out = try arena.dupe(prim.EndLabels, labels);
    for (out) |*pair| for (pair) |*maybe| if (maybe.*) |*el| {
        if (std.mem.indexOfScalar(sg.NodeId, orig, el.node)) |local| el.node = @intCast(local) else maybe.* = null;
    };
    return out;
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
            try arrivals.append(arena, .{ .to = c.to, .side = entry, .label_w = at_arrival, .end_w = c.end_w[1] });
        } else if (c.private and topClusterOf(graph, c.to) != null) {
            try arrivals.append(arena, .{ .to = c.to, .side = entry, .end_w = c.end_w[1], .head = false });
        }
        if (from_top != null) try departures.append(arena, .{ .from = c.from, .side = exit, .label_w = at_departure, .tail = c.arrow_from != .none, .end_w = c.end_w[0] });
    }
    return .{ .arrivals = try arrivals.toOwnedSlice(arena), .departures = try departures.toOwnedSlice(arena) };
}

const Legs = struct {
    graph: sg.SemGraph,
    crossings: []const Crossing,
    inherited: Inherited,
    supers: []const SuperNode,
    outer_ids: []const sg.NodeId,
    ranks: []const u32,

    fn forward(self: Legs, c: Crossing) bool {
        const rf = outerRepr(self.graph, self.supers, self.outer_ids, c.from);
        const rt = outerRepr(self.graph, self.supers, self.outer_ids, c.to);
        return self.ranks[rt] > self.ranks[rf];
    }

    /// The crossing runs against the flow: its target stands in an earlier layer than its source.
    fn backward(self: Legs, c: Crossing) bool {
        const rf = outerRepr(self.graph, self.supers, self.outer_ids, c.from);
        const rt = outerRepr(self.graph, self.supers, self.outer_ids, c.to);
        return self.ranks[rt] < self.ranks[rf];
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
    const orig = try arena.alloc(sg.NodeId, k);
    for (ids.items, 0..) |oid, new_id| {
        const src = graph.nodeById(oid) orelse graph.nodes[0];
        orig[new_id] = oid;
        nodes[new_id] = pieceNode(src, @intCast(new_id), withoutRoot(src.cluster, c.id));
    }

    var child_clusters: std.ArrayListUnmanaged(sg.Cluster) = .empty;
    for (graph.clusters) |d| {
        if (!isDescendant(graph, d.id, c.id)) continue;
        const new_members = try arena.alloc(sg.NodeId, d.members.len);
        for (d.members, 0..) |m, i| new_members[i] = localId(orig, m);
        try child_clusters.append(arena, .{
            .id = d.id,
            .raw_id = d.raw_id,
            .label = d.label,
            .parent = withoutRoot(d.parent, c.id),
            .members = new_members,
            .sub_clusters = d.sub_clusters,
            .direction = d.direction,
            .synthetic = d.synthetic,
        });
    }

    var edges: std.ArrayListUnmanaged(sg.Edge) = .empty;
    for (graph.edges) |e| {
        if (inSubtree(graph, e.from, c.id) and inSubtree(graph, e.to, c.id)) {
            try edges.append(arena, pieceEdge(e, @intCast(edges.items.len), localId(orig, e.from), localId(orig, e.to)));
        }
    }

    var child_graph = graph;
    child_graph.direction = c.direction orelse graph.direction;
    child_graph.nodes = nodes;
    child_graph.edges = try edges.toOwnedSlice(arena);
    child_graph.clusters = try child_clusters.toOwnedSlice(arena);
    child_graph.end_labels = try pieceEndLabels(arena, graph.end_labels, orig);
    child_graph.arena = null;
    return .{ .graph = child_graph, .cluster_id = c.id, .orig_ids = orig };
}

fn buildOuter(arena: std.mem.Allocator, graph: sg.SemGraph, tops: []const usize, supers: []SuperNode) error{OutOfMemory}!OuterBuild {
    var nodes: std.ArrayListUnmanaged(sg.Node) = .empty;
    var orig: std.ArrayListUnmanaged(sg.NodeId) = .empty;

    for (graph.nodes) |n| {
        if (n.cluster != null) continue;
        try orig.append(arena, n.id);
        try nodes.append(arena, pieceNode(n, @intCast(nodes.items.len), null));
    }

    for (tops, 0..) |ci, k| {
        const c = graph.clusters[ci];
        const super_id: sg.NodeId = @intCast(nodes.items.len);
        try orig.append(arena, sg.SENTINEL);
        try nodes.append(arena, .{
            .id = super_id,
            .raw_id = c.raw_id,
            .label = c.label,
            .shape = .rect,
            .classes = &.{},
            .cluster = null,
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
            try edges.append(arena, pieceEdge(e, @intCast(edges.items.len), localId(orig.items, e.from), localId(orig.items, e.to)));
        } else if (sameCluster(fa, ta)) {} else {
            try crossings.append(arena, .{
                .id = @intCast(crossings.items.len),
                .from = e.from,
                .to = e.to,
                .kind = e.kind,
                .arrow_from = e.arrow_from,
                .arrow_to = e.arrow_to,
                .label = e.label,
                .origin = e.declaredId(),
                .private = e.share_key == null,
                .share_key = e.share_key,
                .end_w = endWidths(graph, e),
            });
            const rf = outerRepr(graph, supers, orig.items, e.from);
            const rt = outerRepr(graph, supers, orig.items, e.to);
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
                .id = @intCast(edges.items.len),
                .from = rf,
                .to = rt,
                .kind = e.kind,
                .arrow_from = .none,
                .arrow_to = .none,
                .label = null,
                .stands_for = class,
                .share_key = e.share_key,
            });
        }
    }
    for (seen.items) |p| edges.items[p.edge].stands_for_edges = p.members.items;

    var outer_graph = graph;
    outer_graph.nodes = try nodes.toOwnedSlice(arena);
    outer_graph.edges = try edges.toOwnedSlice(arena);
    outer_graph.clusters = &.{};
    outer_graph.end_labels = try pieceEndLabels(arena, graph.end_labels, orig.items);
    outer_graph.arena = null;
    return .{
        .piece = .{ .graph = outer_graph, .cluster_id = null, .orig_ids = try orig.toOwnedSlice(arena) },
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

fn pieceNode(src: sg.Node, id: sg.NodeId, cluster: ?sg.ClusterId) sg.Node {
    var n = src;
    n.id = id;
    n.cluster = cluster;
    return n;
}

fn pieceEdge(e: sg.Edge, id: sg.EdgeId, from: sg.NodeId, to: sg.NodeId) sg.Edge {
    return .{
        .id = id,
        .from = from,
        .to = to,
        .kind = e.kind,
        .arrow_from = e.arrow_from,
        .arrow_to = e.arrow_to,
        .label = e.label,
        .stands_for = e.stands_for,
        .stands_for_edges = e.stands_for_edges,
        .origin = e.declaredId(),
        .share_key = e.share_key,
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

fn outerRepr(graph: sg.SemGraph, supers: []const SuperNode, orig: []const sg.NodeId, id: sg.NodeId) sg.NodeId {
    if (topClusterOf(graph, id)) |cid| {
        for (supers) |s| {
            if (s.cluster_id == cid) return s.outer_node;
        }
    }
    return localId(orig, id);
}

fn localId(orig: []const sg.NodeId, original: sg.NodeId) sg.NodeId {
    for (orig, 0..) |o, i| {
        if (o == original) return @intCast(i);
    }
    return 0;
}

pub fn pieceId(piece_orig_ids: []const sg.NodeId, child_input_of: []const sketch.NodeId, sketch_id: sketch.NodeId) sketch.NodeId {
    const child_graph_id = idAt(child_input_of, sketch_id);
    return idAt(piece_orig_ids, child_graph_id);
}

pub fn idAt(map: []const sketch.NodeId, i: sketch.NodeId) sketch.NodeId {
    if (i == sg.SENTINEL or i >= map.len) return sg.SENTINEL;
    return map[i];
}
