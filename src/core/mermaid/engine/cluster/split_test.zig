const std = @import("std");
const sg = @import("../sem_graph.zig");
const split = @import("split.zig");
const bundle_commit = @import("../layout/bundle_commit.zig");
const prim = @import("prim");
const census = @import("../layout/gap_rows_census.zig");

fn crossingGraph(
    nodes: *[3]sg.Node,
    edges: *[2]sg.Edge,
    members: *[2]sg.NodeId,
    clusters: *[1]sg.Cluster,
    first_arrow: sg.ArrowEnd,
    second_arrow: sg.ArrowEnd,
) sg.SemGraph {
    nodes[0] = .{ .id = 0, .raw_id = "P", .label = "P", .shape = .rect, .classes = &.{}, .cluster = null };
    nodes[1] = .{ .id = 1, .raw_id = "a", .label = "a", .shape = .rect, .classes = &.{}, .cluster = 100 };
    nodes[2] = .{ .id = 2, .raw_id = "b", .label = "b", .shape = .rect, .classes = &.{}, .cluster = 100 };
    edges[0] = .{ .id = 0, .from = 0, .to = 1, .kind = .solid, .arrow_from = .none, .arrow_to = first_arrow, .label = null };
    edges[1] = .{ .id = 1, .from = 0, .to = 2, .kind = .solid, .arrow_from = .none, .arrow_to = second_arrow, .label = null };
    members[0] = 1;
    members[1] = 2;
    clusters[0] = .{ .id = 100, .raw_id = "S", .label = "S", .parent = null, .members = members, .sub_clusters = &.{} };
    return .{ .direction = .TD, .nodes = nodes, .edges = edges, .clusters = clusters, .classes = &.{}, .arena = null };
}

fn outerEdges(sr: split.SplitResult) []const sg.Edge {
    for (sr.pieces) |p| {
        if (p.cluster_id == null) return p.graph.edges;
    }
    return &.{};
}

test "a placement edge records the directedness of the crossings it stands for" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    var nodes: [3]sg.Node = undefined;
    var edges: [2]sg.Edge = undefined;
    var members: [2]sg.NodeId = undefined;
    var clusters: [1]sg.Cluster = undefined;

    const Row = struct { first: sg.ArrowEnd, second: sg.ArrowEnd, stands_for: sg.StandsFor, arrow_free: bool, one_way: bool };
    const rows = [_]Row{
        .{ .first = .filled, .second = .filled, .stands_for = .forward_one_way, .arrow_free = false, .one_way = true },
        .{ .first = .circle, .second = .circle, .stands_for = .arrow_free, .arrow_free = true, .one_way = false },
        .{ .first = .none, .second = .none, .stands_for = .arrow_free, .arrow_free = true, .one_way = false },
        // One directed crossing is enough to mark the deduped placement edge.
        .{ .first = .none, .second = .filled, .stands_for = .directed, .arrow_free = false, .one_way = false },
    };
    for (rows) |row| {
        const g = crossingGraph(&nodes, &edges, &members, &clusters, row.first, row.second);
        const outer = outerEdges(try split.split(a, g, .{}));
        try std.testing.expectEqual(@as(usize, 1), outer.len);
        try std.testing.expectEqual(sg.ArrowEnd.none, outer[0].arrow_to);
        try std.testing.expectEqual(row.stands_for, outer[0].stands_for);
        try std.testing.expectEqual(row.arrow_free, sg.arrowFree(outer[0]));
        try std.testing.expectEqual(row.one_way, sg.forwardOneWayHead(outer[0]));
    }
}

test "every piece edge carries its root origin; pre-stitching edges carry none" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const nodes = [_]sg.Node{
        .{ .id = 0, .raw_id = "T0", .label = "T0", .shape = .rect, .classes = &.{}, .cluster = null },
        .{ .id = 1, .raw_id = "T1", .label = "T1", .shape = .rect, .classes = &.{}, .cluster = null },
        .{ .id = 2, .raw_id = "A", .label = "A", .shape = .rect, .classes = &.{}, .cluster = 7 },
        .{ .id = 3, .raw_id = "B", .label = "B", .shape = .rect, .classes = &.{}, .cluster = 7 },
    };
    const edges = [_]sg.Edge{
        .{ .id = 0, .from = 2, .to = 3, .kind = .dotted, .arrow_from = .none, .arrow_to = .filled, .label = "x" },
        .{ .id = 1, .from = 0, .to = 1, .kind = .solid, .arrow_from = .none, .arrow_to = .open, .label = "y" },
        .{ .id = 2, .from = 0, .to = 2, .kind = .solid, .arrow_from = .none, .arrow_to = .filled, .label = null },
    };
    const members = [_]sg.NodeId{ 2, 3 };
    const clusters = [_]sg.Cluster{
        .{ .id = 7, .raw_id = "S", .label = "S", .parent = null, .members = &members, .sub_clusters = &.{} },
    };
    const g: sg.SemGraph = .{ .direction = .TD, .nodes = &nodes, .edges = &edges, .clusters = &clusters, .classes = &.{}, .arena = null };

    const sr = try split.split(a, g, .{});
    for (sr.pieces) |p| {
        for (p.graph.edges) |e| {
            if (e.isStandIn()) {
                try std.testing.expectEqual(sg.SENTINEL, e.origin);
                try std.testing.expect(p.cluster_id == null);
                try std.testing.expect(sr.isSuper(e.from) or sr.isSuper(e.to));
                continue;
            }
            const root = edges[e.origin];
            try std.testing.expectEqual(root.id, e.id);
            try std.testing.expectEqual(root.from, e.from);
            try std.testing.expectEqual(root.to, e.to);
            try std.testing.expectEqual(root.kind, e.kind);
            try std.testing.expectEqual(root.arrow_from, e.arrow_from);
            try std.testing.expectEqual(root.arrow_to, e.arrow_to);
            try std.testing.expectEqual(root.label, e.label);
        }
    }
}

test "origin chains through a nested cut to the root id" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const nodes = [_]sg.Node{
        .{ .id = 0, .raw_id = "A1", .label = "A1", .shape = .rect, .classes = &.{}, .cluster = 1 },
        .{ .id = 1, .raw_id = "A2", .label = "A2", .shape = .rect, .classes = &.{}, .cluster = 1 },
        .{ .id = 2, .raw_id = "X", .label = "X", .shape = .rect, .classes = &.{}, .cluster = null },
        .{ .id = 3, .raw_id = "Y", .label = "Y", .shape = .rect, .classes = &.{}, .cluster = null },
    };
    const edges = [_]sg.Edge{
        .{ .id = 0, .from = 2, .to = 3, .kind = .solid, .arrow_from = .none, .arrow_to = .filled, .label = "top" },
        .{ .id = 1, .from = 0, .to = 1, .kind = .thick, .arrow_from = .none, .arrow_to = .filled, .label = "deep" },
    };
    const mt = [_]sg.NodeId{ 0, 1 };
    const clusters = [_]sg.Cluster{
        .{ .id = 0, .raw_id = "S", .label = "S", .parent = null, .members = &.{}, .sub_clusters = &.{} },
        .{ .id = 1, .raw_id = "T", .label = "T", .parent = 0, .members = &mt, .sub_clusters = &.{} },
    };
    const g: sg.SemGraph = .{ .direction = .TD, .nodes = &nodes, .edges = &edges, .clusters = &clusters, .classes = &.{}, .arena = null };

    const sr = try split.split(a, g, .{});
    const child = sr.pieces[1].graph;
    try std.testing.expectEqual(@as(usize, 1), child.edges.len);
    try std.testing.expectEqual(@as(sg.EdgeId, 1), child.edges[0].origin);

    const sr2 = try split.split(a, child, .{});
    const grandchild = sr2.pieces[1].graph;
    try std.testing.expectEqual(@as(usize, 1), grandchild.edges.len);
    try std.testing.expectEqual(@as(sg.EdgeId, 1), grandchild.edges[0].origin);
    try std.testing.expectEqualStrings("deep", grandchild.edges[0].label.?);
}

test "single-level disjoint subgraphs cut into outer + children" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const nodes = [_]sg.Node{
        .{ .id = 0, .raw_id = "A", .label = "A", .shape = .rect, .classes = &.{}, .cluster = 0 },
        .{ .id = 1, .raw_id = "B", .label = "B", .shape = .rect, .classes = &.{}, .cluster = 0 },
        .{ .id = 2, .raw_id = "C", .label = "C", .shape = .rect, .classes = &.{}, .cluster = 1 },
        .{ .id = 3, .raw_id = "D", .label = "D", .shape = .rect, .classes = &.{}, .cluster = 1 },
        .{ .id = 4, .raw_id = "T", .label = "T", .shape = .rect, .classes = &.{}, .cluster = null },
    };
    const edges = [_]sg.Edge{
        .{ .id = 0, .from = 0, .to = 1, .kind = .solid, .arrow_from = .none, .arrow_to = .filled, .label = null },
        .{ .id = 1, .from = 2, .to = 3, .kind = .solid, .arrow_from = .none, .arrow_to = .filled, .label = null },
    };
    const m0 = [_]sg.NodeId{ 0, 1 };
    const m1 = [_]sg.NodeId{ 2, 3 };
    const clusters = [_]sg.Cluster{
        .{ .id = 0, .raw_id = "c0", .label = "C0", .parent = null, .members = &m0, .sub_clusters = &.{} },
        .{ .id = 1, .raw_id = "c1", .label = "C1", .parent = null, .members = &m1, .sub_clusters = &.{} },
    };
    const g: sg.SemGraph = .{ .direction = .TD, .nodes = &nodes, .edges = &edges, .clusters = &clusters, .classes = &.{}, .arena = null };

    const r = try split.split(a, g, .{});
    try std.testing.expect(!r.isFlat());
    try std.testing.expectEqual(@as(usize, 3), r.pieces.len);
    try std.testing.expectEqual(@as(usize, 2), r.supers.len);

    try std.testing.expectEqual(@as(usize, 2), r.pieces[1].graph.nodes.len);
    try std.testing.expectEqual(@as(usize, 1), r.pieces[1].graph.edges.len);
    try std.testing.expectEqual(@as(usize, 3), r.pieces[0].graph.nodes.len);
    try std.testing.expectEqual(@as(usize, 0), r.pieces[0].graph.edges.len);
    try std.testing.expectEqual(@as(usize, 1), r.supers[0].child_piece);
    try std.testing.expectEqual(@as(usize, 2), r.supers[1].child_piece);
}

test "a crossing label's room goes to the arrival when its member is lone, else to a lone departure, never to a leg against the flow" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const nodes = [_]sg.Node{
        .{ .id = 0, .raw_id = "A", .label = "A", .shape = .rect, .classes = &.{}, .cluster = 0 },
        .{ .id = 1, .raw_id = "B", .label = "B", .shape = .rect, .classes = &.{}, .cluster = 1 },
        .{ .id = 2, .raw_id = "C", .label = "C", .shape = .rect, .classes = &.{}, .cluster = 1 },
        .{ .id = 3, .raw_id = "T", .label = "T", .shape = .rect, .classes = &.{}, .cluster = null },
    };
    const edges = [_]sg.Edge{
        .{ .id = 0, .from = 0, .to = 1, .kind = .solid, .arrow_from = .none, .arrow_to = .filled, .label = "ab" },
        .{ .id = 1, .from = 3, .to = 2, .kind = .solid, .arrow_from = .none, .arrow_to = .filled, .label = "tcc" },
    };
    const m0 = [_]sg.NodeId{0};
    const m1 = [_]sg.NodeId{ 1, 2 };
    const clusters = [_]sg.Cluster{
        .{ .id = 0, .raw_id = "c0", .label = "C0", .parent = null, .members = &m0, .sub_clusters = &.{} },
        .{ .id = 1, .raw_id = "c1", .label = "C1", .parent = null, .members = &m1, .sub_clusters = &.{} },
    };
    const g: sg.SemGraph = .{ .direction = .TD, .nodes = &nodes, .edges = &edges, .clusters = &clusters, .classes = &.{}, .arena = null };

    const flow = [_]u32{ 0, 0, 1 };
    const members = try split.giveRoom(a, g, try split.split(a, g, .{}), .{}, &flow);
    try std.testing.expectEqual(@as(usize, 2), members.arrivals.len);
    try std.testing.expectEqual(@as(u32, 2), members.arrivals[0].label_w);
    try std.testing.expectEqual(@as(u32, 3), members.arrivals[1].label_w);
    try std.testing.expectEqual(@as(u32, 0), members.departures[0].label_w);

    const into_b = [_]sg.Edge{ edges[0], .{ .id = 1, .from = 3, .to = 1, .kind = .solid, .arrow_from = .none, .arrow_to = .filled, .label = "tcc" } };
    const same: sg.SemGraph = .{ .direction = .TD, .nodes = &nodes, .edges = &into_b, .clusters = &clusters, .classes = &.{}, .arena = null };
    const shared = try split.giveRoom(a, same, try split.split(a, same, .{}), .{}, &flow);
    for (shared.arrivals) |arr| try std.testing.expectEqual(@as(u32, 0), arr.label_w);
    try std.testing.expectEqual(@as(usize, 1), shared.departures.len);
    try std.testing.expectEqual(@as(u32, 2), shared.departures[0].label_w);

    const one: sg.SemGraph = .{ .direction = .TD, .nodes = &nodes, .edges = edges[0..1], .clusters = &clusters, .classes = &.{}, .arena = null };
    const lone = try split.giveRoom(a, one, try split.split(a, one, .{}), .{}, &flow);
    try std.testing.expectEqual(@as(u32, 2), lone.arrivals[0].label_w);
    try std.testing.expectEqual(@as(u32, 0), lone.departures[0].label_w);

    const against = [_]u32{ 0, 1, 0 };
    const back = try split.giveRoom(a, one, try split.split(a, one, .{}), .{}, &against);
    try std.testing.expectEqual(@as(u32, 0), back.arrivals[0].label_w);
    try std.testing.expectEqual(@as(u32, 0), back.departures[0].label_w);

    const off = try split.split(a, g, .{});
    for (off.arrivals) |arr| try std.testing.expectEqual(@as(u32, 0), arr.label_w);
    for (off.departures) |d| try std.testing.expectEqual(@as(u32, 0), d.label_w);
}

test "a node's compartments survive into its piece, inside and outside a cluster" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var nodes: [3]sg.Node = undefined;
    var edges: [2]sg.Edge = undefined;
    var members: [2]sg.NodeId = undefined;
    var clusters: [1]sg.Cluster = undefined;
    const g = crossingGraph(&nodes, &edges, &members, &clusters, .filled, .filled);
    nodes[0].label = "P\n+x";
    nodes[0].compartment_starts = &.{1};
    nodes[1].label = "a\n+y\n+z()";
    nodes[1].compartment_starts = &.{ 1, 2 };
    const sr = try split.split(arena.allocator(), g, .{});
    var seen: usize = 0;
    for (sr.pieces) |p| {
        for (p.graph.nodes) |n| {
            if (sr.isSuper(n.id)) continue;
            try std.testing.expectEqualSlices(u32, nodes[n.id].compartment_starts, n.compartment_starts);
            try std.testing.expectEqualStrings(nodes[n.id].label, n.label);
            if (n.compartment_starts.len != 0) seen += 1;
        }
    }
    try std.testing.expectEqual(@as(usize, 2), seen);
}

test "a keyed graph's parts keep each end label under the Graph's names and keep each crossing's label widths" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var nodes: [3]sg.Node = undefined;
    var edges: [2]sg.Edge = undefined;
    var members: [2]sg.NodeId = undefined;
    var clusters: [1]sg.Cluster = undefined;
    var g = crossingGraph(&nodes, &edges, &members, &clusters, .filled, .none);
    edges[1] = .{ .id = 1, .from = 1, .to = 2, .kind = .solid, .arrow_from = .none, .arrow_to = .filled, .label = null };
    g.sharing_by_place = false;
    g.end_labels = &.{
        .{ .{ .node = 0, .text = "1" }, .{ .node = 1, .text = "0..n" } },
        .{ .{ .node = 1, .text = "x" }, .{ .node = 2, .text = "yy" } },
    };
    const sr = try split.split(a, g, .{});

    try std.testing.expectEqual(@as(usize, 1), sr.crossings.len);
    try std.testing.expectEqual([2]u32{ 1, 4 }, sr.crossings[0].end_w);
    try std.testing.expectEqual(@as(u32, 4), sr.arrivals[0].end_w);

    const outer = sr.pieces[0].graph;
    const inner = sr.pieces[1].graph;
    try std.testing.expectEqual(g.end_labels.ptr, outer.end_labels.ptr);
    try std.testing.expectEqual(g.end_labels.ptr, inner.end_labels.ptr);
    const pre = outer.edges[0];
    try std.testing.expectEqualStrings("1", pre.endLabelOf(outer.end_labels, 0).?.text);
    try std.testing.expect(pre.endLabelOf(outer.end_labels, pre.to) == null);
    const within = inner.edges[0];
    try std.testing.expectEqualStrings("x", within.endLabelOf(inner.end_labels, 1).?.text);
    try std.testing.expectEqualStrings("yy", within.endLabelOf(inner.end_labels, 2).?.text);
}

test "a keyed graph's crossing with no head still arrives; a licensed graph's does not" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var nodes: [3]sg.Node = undefined;
    var edges: [2]sg.Edge = undefined;
    var members: [2]sg.NodeId = undefined;
    var clusters: [1]sg.Cluster = undefined;
    var g = crossingGraph(&nodes, &edges, &members, &clusters, .filled, .none);
    try std.testing.expectEqual(@as(usize, 1), (try split.split(a, g, .{})).arrivals.len);
    g.sharing_by_place = false;
    for (&edges) |*e| e.share_key = null;
    const keyed = try split.split(a, g, .{});
    try std.testing.expectEqual(@as(usize, 2), keyed.arrivals.len);
    try std.testing.expect(keyed.arrivals[0].head);
    try std.testing.expect(!keyed.arrivals[1].head);
}

test "every labelled crossing of a keyed graph gets its label room, also two into one node" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var nodes: [3]sg.Node = undefined;
    var edges: [2]sg.Edge = undefined;
    var members: [2]sg.NodeId = undefined;
    var clusters: [1]sg.Cluster = undefined;
    var g = crossingGraph(&nodes, &edges, &members, &clusters, .filled, .filled);
    edges[0].label = "uses";
    edges[1] = .{ .id = 1, .from = 0, .to = 1, .kind = .dotted, .arrow_from = .none, .arrow_to = .filled, .label = "owns it" };
    const flow = [_]u32{ 0, 1 };
    const licensed = try split.giveRoom(a, g, try split.split(a, g, .{}), .{}, &flow);
    for (licensed.arrivals) |arr| try std.testing.expectEqual(@as(u32, 0), arr.label_w);
    g.sharing_by_place = false;
    for (&edges) |*e| e.share_key = null;
    const keyed = try split.giveRoom(a, g, try split.split(a, g, .{}), .{}, &flow);
    try std.testing.expectEqual(@as(u32, 4), keyed.arrivals[0].label_w);
    try std.testing.expectEqual(@as(u32, 7), keyed.arrivals[1].label_w);
}

test "a pre-stitching edge lists the declared names of the crossings it stands for, and a real edge lists none" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    var nodes: [3]sg.Node = undefined;
    var edges: [2]sg.Edge = undefined;
    var members: [2]sg.NodeId = undefined;
    var clusters: [1]sg.Cluster = undefined;
    const g = crossingGraph(&nodes, &edges, &members, &clusters, .filled, .none);
    edges[0].origin = 5;
    edges[1].origin = 9;
    const sr = try split.split(a, g, .{});
    const outer = outerEdges(sr);
    try std.testing.expectEqual(@as(usize, 1), outer.len);
    try std.testing.expectEqualSlices(sg.EdgeId, &.{ 5, 9 }, outer[0].stands_for_edges);
    for (sr.pieces) |p| for (p.graph.edges) |e| {
        if (p.cluster_id != null) try std.testing.expect(!e.isStandIn());
    };
}

test "an outer part made only of pre-stitching edges still keeps them out of closure backers" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const nodes = [_]sg.Node{
        .{ .id = 0, .raw_id = "a", .label = "a", .shape = .rect, .classes = &.{}, .cluster = 0 },
        .{ .id = 1, .raw_id = "b", .label = "b", .shape = .rect, .classes = &.{}, .cluster = 1 },
        .{ .id = 2, .raw_id = "c", .label = "c", .shape = .rect, .classes = &.{}, .cluster = 2 },
    };
    const edges = [_]sg.Edge{
        .{ .id = 0, .from = 0, .to = 1, .kind = .solid, .arrow_from = .none, .arrow_to = .none, .label = null },
        .{ .id = 1, .from = 1, .to = 2, .kind = .solid, .arrow_from = .none, .arrow_to = .none, .label = null },
        .{ .id = 2, .from = 0, .to = 2, .kind = .solid, .arrow_from = .none, .arrow_to = .none, .label = null },
    };
    const in_s = [_]sg.NodeId{0};
    const in_t = [_]sg.NodeId{1};
    const in_u = [_]sg.NodeId{2};
    const clusters = [_]sg.Cluster{
        .{ .id = 0, .raw_id = "S", .label = "S", .parent = null, .members = &in_s, .sub_clusters = &.{} },
        .{ .id = 1, .raw_id = "T", .label = "T", .parent = null, .members = &in_t, .sub_clusters = &.{} },
        .{ .id = 2, .raw_id = "U", .label = "U", .parent = null, .members = &in_u, .sub_clusters = &.{} },
    };
    const g: sg.SemGraph = .{ .direction = .TD, .nodes = &nodes, .edges = &edges, .clusters = &clusters, .classes = &.{}, .arena = null };

    const sr = try split.split(a, g, .{});
    var outer: ?sg.SemGraph = null;
    for (sr.pieces) |p| if (p.cluster_id == null) {
        outer = p.graph;
    };
    try std.testing.expectEqual(@as(usize, 3), outer.?.edges.len);
    for (outer.?.edges) |e| try std.testing.expect(e.isStandIn());
    try std.testing.expectEqual(@as(usize, 0), (try bundle_commit.backersOf(a, outer.?, &.{})).len);
    try std.testing.expectEqual(@as(usize, 3), (try bundle_commit.backersOf(a, g, &.{})).len);
}

fn foldedByKeys(a: std.mem.Allocator, first: ?u8, second: ?u8) !split.SplitResult {
    const nodes = try a.create([3]sg.Node);
    const edges = try a.create([2]sg.Edge);
    const members = try a.create([2]sg.NodeId);
    const clusters = try a.create([1]sg.Cluster);
    const g = crossingGraph(nodes, edges, members, clusters, .filled, .filled);
    edges[0].share_key = first;
    edges[1].share_key = second;
    return split.split(a, g, .{});
}

test "two crossings in no sharing group on one pair get a pre-stitching edge each" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const sr = try foldedByKeys(arena.allocator(), null, null);
    const outer = outerEdges(sr);
    try std.testing.expectEqual(@as(usize, 2), outer.len);
    try std.testing.expectEqualSlices(sg.EdgeId, &.{0}, outer[0].stands_for_edges);
    try std.testing.expectEqualSlices(sg.EdgeId, &.{1}, outer[1].stands_for_edges);
    for (sr.crossings) |c| try std.testing.expect(c.private);
}

test "two crossings of one sharing group on one pair fold into one pre-stitching edge" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const sr = try foldedByKeys(arena.allocator(), 0, 0);
    const outer = outerEdges(sr);
    try std.testing.expectEqual(@as(usize, 1), outer.len);
    try std.testing.expectEqualSlices(sg.EdgeId, &.{ 0, 1 }, outer[0].stands_for_edges);
    for (sr.crossings) |c| try std.testing.expect(!c.private);
}

test "a pre-stitching edge holds only a sharing group its members hold" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const Row = struct { first: ?u8, second: ?u8 };
    for ([_]Row{ .{ .first = 0, .second = 0 }, .{ .first = 1, .second = 2 }, .{ .first = null, .second = 3 }, .{ .first = null, .second = null } }) |row| {
        const sr = try foldedByKeys(a, row.first, row.second);
        const keys = [2]?u8{ row.first, row.second };
        for (outerEdges(sr)) |e| for (e.stands_for_edges) |m| {
            try std.testing.expectEqual(keys[m], e.share_key);
        };
        for (sr.crossings, keys) |c, k| try std.testing.expectEqual(k, c.share_key);
    }
}

test "a pre-stitching edge answers as the one edge it stands for, and as none when it stands for several" {
    const labels = [_]prim.EndLabels{
        .{ .{ .node = 0, .text = "zero" }, null },
        .{ .{ .node = 0, .text = "m" }, .{ .node = 5, .text = "n" } },
    };
    const real: sg.Edge = .{ .id = 0, .from = 0, .to = 1, .kind = .solid, .arrow_from = .none, .arrow_to = .none, .label = null };
    var one = real;
    one.to = 9;
    one.stands_for_edges = &.{1};
    var several = one;
    several.stands_for_edges = &.{ 0, 1 };

    try std.testing.expectEqual(@as(?sg.EdgeId, 0), real.answersAs());
    try std.testing.expectEqual(@as(?sg.EdgeId, 1), one.answersAs());
    try std.testing.expectEqual(@as(?sg.EdgeId, null), several.answersAs());

    try std.testing.expectEqualStrings("m", one.endLabelOf(&labels, 0).?.text);
    try std.testing.expect(one.endLabelsOf(&labels)[1] == null);
    try std.testing.expect(several.endLabelOf(&labels, 0) == null);
}

test "a room denial on one declared edge never reaches a pre-stitching edge that stands for another" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const nodes = [_]sg.Node{
        .{ .id = 0, .raw_id = "A", .label = "A", .shape = .rect, .classes = &.{}, .cluster = 7 },
        .{ .id = 1, .raw_id = "B", .label = "B", .shape = .rect, .classes = &.{}, .cluster = 7 },
        .{ .id = 2, .raw_id = "X", .label = "X", .shape = .rect, .classes = &.{}, .cluster = null },
        .{ .id = 3, .raw_id = "Z", .label = "Z", .shape = .rect, .classes = &.{}, .cluster = null },
    };
    const edges = [_]sg.Edge{
        .{ .id = 0, .from = 1, .to = 0, .kind = .solid, .arrow_from = .none, .arrow_to = .open, .label = null },
        .{ .id = 1, .from = 2, .to = 0, .kind = .solid, .arrow_from = .none, .arrow_to = .open, .label = null, .share_key = null },
        .{ .id = 2, .from = 2, .to = 3, .kind = .solid, .arrow_from = .none, .arrow_to = .open, .label = null },
    };
    const end_labels = [_]prim.EndLabels{ .{ null, null }, .{ .{ .node = 2, .text = "qqqq" }, .{ .node = 0, .text = "1" } }, .{ null, null } };
    const members = [_]sg.NodeId{ 0, 1 };
    const clusters = [_]sg.Cluster{
        .{ .id = 7, .raw_id = "N", .label = "N", .parent = null, .members = &members, .sub_clusters = &.{} },
    };
    const g: sg.SemGraph = .{ .direction = .TD, .nodes = &nodes, .edges = &edges, .clusters = &clusters, .classes = &.{}, .end_labels = &end_labels, .sharing_by_place = false, .arena = null };
    const sr = try split.split(a, g, .{});
    var outer: sg.SemGraph = undefined;
    for (sr.pieces) |p| if (p.cluster_id == null) {
        outer = p.graph;
    };
    const pre = outer.edges[0];
    try std.testing.expectEqualSlices(sg.EdgeId, &.{1}, pre.stands_for_edges);
    try std.testing.expectEqual(@as(sg.EdgeId, 1), pre.id);
    try std.testing.expectEqualStrings("qqqq", pre.endLabelOf(outer.end_labels, pre.from).?.text);
    try std.testing.expect(pre.endLabelOf(outer.end_labels, pre.to) == null);

    var c: census.Census = .{ .graph = outer, .lg = undefined, .geom = &.{}, .plan = undefined, .sub_gaps = &.{}, .supers = &.{}, .departures = &.{}, .room_denied = &.{0}, .flow_down = true, .ngaps = 0 };
    try std.testing.expect(c.endLabelled(pre));
    c.room_denied = &.{1};
    try std.testing.expect(!c.endLabelled(pre));
}

test "a cluster-free part keeps the Graph's node and edge names, in today's order" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const nodes = [_]sg.Node{
        .{ .id = 0, .raw_id = "T", .label = "T", .shape = .rect, .classes = &.{}, .cluster = null },
        .{ .id = 1, .raw_id = "D", .label = "D", .shape = .rect, .classes = &.{}, .cluster = 8 },
        .{ .id = 2, .raw_id = "B", .label = "B", .shape = .rect, .classes = &.{}, .cluster = 7 },
        .{ .id = 3, .raw_id = "U", .label = "U", .shape = .rect, .classes = &.{}, .cluster = null },
        .{ .id = 4, .raw_id = "A", .label = "A", .shape = .rect, .classes = &.{}, .cluster = 7 },
    };
    const edges = [_]sg.Edge{
        .{ .id = 0, .from = 0, .to = 3, .kind = .solid, .arrow_from = .none, .arrow_to = .filled, .label = null },
        .{ .id = 1, .from = 4, .to = 2, .kind = .solid, .arrow_from = .none, .arrow_to = .filled, .label = null },
        .{ .id = 2, .from = 3, .to = 4, .kind = .solid, .arrow_from = .none, .arrow_to = .filled, .label = null },
        .{ .id = 3, .from = 2, .to = 1, .kind = .solid, .arrow_from = .none, .arrow_to = .filled, .label = null },
    };
    const in_s = [_]sg.NodeId{ 4, 2 };
    const in_t = [_]sg.NodeId{1};
    const clusters = [_]sg.Cluster{
        .{ .id = 7, .raw_id = "S", .label = "S", .parent = null, .members = &in_s, .sub_clusters = &.{8} },
        .{ .id = 8, .raw_id = "T2", .label = "T2", .parent = 7, .members = &in_t, .sub_clusters = &.{} },
    };
    const g: sg.SemGraph = .{ .direction = .TD, .nodes = &nodes, .edges = &edges, .clusters = &clusters, .classes = &.{}, .arena = null };
    const sr = try split.giveRoom(a, g, try split.split(a, g, .{}), .{}, &[_]u32{ 0, 1, 1 });

    const outer = sr.pieces[0];
    try std.testing.expectEqualSlices(sg.NodeId, &.{ 0, 3, 5 }, outer.index.names);
    for (outer.graph.nodes, outer.index.names) |n, name| try std.testing.expectEqual(name, n.id);
    try std.testing.expectEqual(@as(sg.NodeId, 5), sr.supers[0].outer_node);
    try std.testing.expectEqual(@as(usize, 2), outer.graph.edges.len);
    try std.testing.expectEqual(@as(sg.EdgeId, 0), outer.graph.edges[0].id);
    try std.testing.expectEqual(@as(sg.EdgeId, 2), outer.graph.edges[1].id);
    try std.testing.expectEqualSlices(sg.EdgeId, &.{2}, outer.graph.edges[1].stands_for_edges);

    const inner = sr.pieces[1];
    try std.testing.expectEqualSlices(sg.NodeId, &.{ 4, 2, 1 }, inner.index.names);
    for (inner.graph.nodes, inner.index.names) |n, name| try std.testing.expectEqual(name, n.id);
    try std.testing.expectEqualSlices(sg.NodeId, &in_t, inner.graph.clusters[0].members);
    try std.testing.expectEqual(@as(usize, 2), inner.graph.edges.len);
    for (inner.graph.edges, [_]sg.EdgeId{ 1, 3 }) |e, name| {
        try std.testing.expectEqual(name, e.id);
        try std.testing.expectEqual(edges[name].from, e.from);
        try std.testing.expectEqual(edges[name].to, e.to);
    }

    try std.testing.expectEqual(@as(sg.EdgeId, 2), sr.crossings[0].id);
    try std.testing.expectEqual(@as(sg.EdgeId, 2), sr.arrivals[0].edge);
    const handed = try sr.childArrivals(a, 1);
    try std.testing.expectEqual(@as(sg.NodeId, 4), handed[0].to);

    const deeper = try split.split(a, inner.graph, try sr.childInherited(a, 1));
    try std.testing.expectEqualSlices(sg.NodeId, &.{ 4, 2, 5 }, deeper.pieces[0].index.names);
    try std.testing.expectEqualSlices(sg.NodeId, &.{1}, deeper.pieces[1].index.names);
    try std.testing.expectEqual(@as(sg.EdgeId, 3), deeper.crossings[0].id);
    try std.testing.expectEqual(@as(sg.NodeId, 4), deeper.arrivals[0].to);
}

test "a pre-cluster is named where the source first names a node its cluster holds, at any depth" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const nodes = [_]sg.Node{
        .{ .id = 0, .raw_id = "T", .label = "T", .shape = .rect, .classes = &.{}, .cluster = null, .named = 3 },
        .{ .id = 1, .raw_id = "A", .label = "A", .shape = .rect, .classes = &.{}, .cluster = 0, .named = 2 },
        .{ .id = 2, .raw_id = "B", .label = "B", .shape = .rect, .classes = &.{}, .cluster = 1, .named = 0 },
        .{ .id = 3, .raw_id = "U", .label = "U", .shape = .rect, .classes = &.{}, .cluster = null, .named = 1 },
    };
    const m0 = [_]sg.NodeId{1};
    const m1 = [_]sg.NodeId{2};
    const clusters = [_]sg.Cluster{
        .{ .id = 0, .raw_id = "K", .label = "K", .parent = null, .members = &m0, .sub_clusters = &[_]sg.ClusterId{1} },
        .{ .id = 1, .raw_id = "L", .label = "L", .parent = 0, .members = &m1, .sub_clusters = &.{} },
    };
    const g: sg.SemGraph = .{ .direction = .TD, .nodes = &nodes, .edges = &.{}, .clusters = &clusters, .classes = &.{}, .arena = null };

    const r = try split.split(a, g, .{});
    const outer = r.pieces[0].graph.nodes;
    // The list keeps plain nodes first; the naming order puts K, named through B, before them.
    const want = [_]struct { []const u8, u32 }{ .{ "T", 3 }, .{ "U", 1 }, .{ "K", 0 } };
    try std.testing.expectEqual(want.len, outer.len);
    for (outer, want) |n, w| {
        try std.testing.expectEqualStrings(w[0], n.raw_id);
        try std.testing.expectEqual(w[1], n.named);
    }
    for (r.pieces[1].graph.nodes) |n| try std.testing.expectEqual(nodes[n.id].named, n.named);
}

fn plainNode(id: sg.NodeId, name: []const u8, cluster: ?sg.ClusterId, named: u32) sg.Node {
    return .{ .id = id, .raw_id = name, .label = name, .shape = .rect, .classes = &.{}, .cluster = cluster, .named = named };
}

fn plainEdge(id: sg.EdgeId, from: sg.NodeId, to: sg.NodeId, kind: sg.EdgeKind) sg.Edge {
    return .{ .id = id, .from = from, .to = to, .kind = kind, .arrow_from = .none, .arrow_to = .filled, .label = null };
}

fn expectMolecules(nodes: []const sg.Node, want: []const struct { []const u8, u32 }) !void {
    try std.testing.expectEqual(want.len, nodes.len);
    for (nodes, want) |n, w| {
        try std.testing.expectEqualStrings(w[0], n.raw_id);
        try std.testing.expectEqual(w[1], n.molecule);
    }
}

test "an edge connects its two nodes whatever its kind; an edge from a node to itself connects nothing" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const nodes = [_]sg.Node{
        plainNode(0, "A", null, 0), plainNode(1, "B", null, 1), plainNode(2, "C", null, 2),
        plainNode(3, "D", null, 3), plainNode(4, "E", null, 4), plainNode(5, "F", null, 5),
    };
    var anchor = plainEdge(2, 4, 3, .dotted);
    anchor.arrow_to = .none;
    const edges = [_]sg.Edge{ plainEdge(0, 1, 0, .solid), plainEdge(1, 2, 3, .invisible), anchor, plainEdge(3, 5, 5, .solid) };
    const g: sg.SemGraph = .{ .direction = .TD, .nodes = &nodes, .edges = &edges, .clusters = &.{}, .classes = &.{}, .arena = null };

    const r = try split.split(a, try sg.stampMolecules(a, g), .{});
    // An invisible edge and a note's anchor connect; F, with only an edge to itself, stands alone.
    try expectMolecules(r.pieces[0].graph.nodes, &.{ .{ "A", 0 }, .{ "B", 0 }, .{ "C", 1 }, .{ "D", 1 }, .{ "E", 1 }, .{ "F", 2 } });
}

test "a pre-cluster connects as every node its cluster holds, though those nodes are unrelated inside it" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // X --> a and Y --> b, with a and b in K; Z is related to nothing.
    const nodes = [_]sg.Node{
        plainNode(0, "Z", null, 0), plainNode(1, "X", null, 1), plainNode(2, "Y", null, 2),
        plainNode(3, "a", 0, 3),    plainNode(4, "b", 0, 4),
    };
    const members = [_]sg.NodeId{ 3, 4 };
    const clusters = [_]sg.Cluster{.{ .id = 0, .raw_id = "K", .label = "K", .parent = null, .members = &members, .sub_clusters = &.{} }};
    const edges = [_]sg.Edge{ plainEdge(0, 1, 3, .solid), plainEdge(1, 2, 4, .solid) };
    const g: sg.SemGraph = .{ .direction = .TD, .nodes = &nodes, .edges = &edges, .clusters = &clusters, .classes = &.{}, .arena = null };

    const r = try split.split(a, try sg.stampMolecules(a, g), .{});
    try expectMolecules(r.pieces[0].graph.nodes, &.{ .{ "Z", 0 }, .{ "X", 1 }, .{ "Y", 1 }, .{ "K", 1 } });
    const inner = try split.split(a, r.pieces[1].graph, try r.childInherited(a, 1));
    try expectMolecules(inner.pieces[0].graph.nodes, &.{ .{ "a", 0 }, .{ "b", 1 } });
}

test "two members of a cluster fed from one node outside it are one molecule nodes of its part, though no edge of the part joins them" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // P --> a and P --> b feed K from outside; c in K is related to nothing; d in L inside K is fed by P.
    const nodes = [_]sg.Node{
        plainNode(0, "P", null, 0), plainNode(1, "c", 0, 1), plainNode(2, "a", 0, 2),
        plainNode(3, "b", 0, 3),    plainNode(4, "d", 1, 4),
    };
    const k_members = [_]sg.NodeId{ 1, 2, 3 };
    const l_members = [_]sg.NodeId{4};
    const clusters = [_]sg.Cluster{
        .{ .id = 0, .raw_id = "K", .label = "K", .parent = null, .members = &k_members, .sub_clusters = &[_]sg.ClusterId{1} },
        .{ .id = 1, .raw_id = "L", .label = "L", .parent = 0, .members = &l_members, .sub_clusters = &.{} },
    };
    const edges = [_]sg.Edge{ plainEdge(0, 0, 2, .solid), plainEdge(1, 0, 3, .solid), plainEdge(2, 0, 4, .solid) };
    const g: sg.SemGraph = .{ .direction = .TD, .nodes = &nodes, .edges = &edges, .clusters = &clusters, .classes = &.{}, .arena = null };

    const r = try split.split(a, try sg.stampMolecules(a, g), .{});
    const inner = try split.split(a, r.pieces[1].graph, try r.childInherited(a, 1));
    try std.testing.expectEqual(@as(usize, 0), inner.pieces[0].graph.edges.len);
    // a, b and the pre-cluster L are fed from P; c is named first and stands alone.
    try expectMolecules(inner.pieces[0].graph.nodes, &.{ .{ "c", 0 }, .{ "a", 1 }, .{ "b", 1 }, .{ "L", 1 } });
}
