const std = @import("std");
const kit = @import("../../kit_test.zig");
const sg = @import("../sem_graph.zig");
const split = @import("split.zig");
const bundle_commit = @import("../layout/bundle_commit.zig");
const prim = @import("prim");
const census = @import("../layout/gap_rows_census.zig");

const t = std.testing;
const node = kit.mkNodeIn;
const edge = kit.mkEdge;

fn cluster(id: sg.ClusterId, raw: []const u8, parent: ?sg.ClusterId, members: []const sg.NodeId, subs: []const sg.ClusterId) sg.Cluster {
    return .{ .id = id, .raw_id = raw, .label = raw, .parent = parent, .members = members, .sub_clusters = subs };
}

fn graphOf(nodes: []const sg.Node, edges: []const sg.Edge, clusters: []const sg.Cluster) sg.SemGraph {
    var g = kit.mkGraph(.TD, nodes, edges);
    g.clusters = clusters;
    return g;
}

fn cut(g: sg.SemGraph) !split.SplitResult {
    return split.split(kit.arena(), g, .{});
}

fn room(g: sg.SemGraph, flow: []const u32) !split.SplitResult {
    return split.giveRoom(kit.arena(), g, try cut(g), .{}, flow);
}

fn pair(first: []const u8, second: []const u8) !sg.SemGraph {
    var g = try kit.graph(try std.fmt.allocPrint(kit.arena(), "flowchart TD\nP\nsubgraph S\na\nb\nend\n{s}\n{s}", .{ first, second }));
    g.edges = try kit.arena().dupe(sg.Edge, g.edges);
    g.nodes = try kit.arena().dupe(sg.Node, g.nodes);
    return g;
}

fn keyed(g: sg.SemGraph, first: ?u8, second: ?u8) sg.SemGraph {
    const edges = @constCast(g.edges);
    edges[0].share_key = first;
    edges[1].share_key = second;
    return g;
}

test "a placement edge records the directedness of the crossings it stands for" {
    defer @import("../../kit_test.zig").reset();
    const rows = [_]struct { []const u8, []const u8, sg.StandsFor, bool, bool }{
        .{ "P --> a", "P --> b", .forward_one_way, false, true },
        .{ "P --o a", "P --o b", .arrow_free, true, false },
        .{ "P --- a", "P --- b", .arrow_free, true, false },
        .{ "P --- a", "P --> b", .directed, false, false },
    };
    for (rows) |row| {
        const outer = (try cut(try pair(row[0], row[1]))).pieces[0].graph.edges;
        try t.expectEqual(.{ @as(usize, 1), sg.ArrowEnd.none, row[2], row[3] }, .{ outer.len, outer[0].arrow_to, outer[0].stands_for, sg.arrowFree(outer[0]) });
        try t.expectEqual(row[4], sg.forwardOneWayHead(outer[0]));
    }
}

test "every piece edge carries its root origin; pre-stitching edges carry none" {
    defer @import("../../kit_test.zig").reset();
    const g = try kit.graph("flowchart TD\nT0\nT1\nsubgraph S\nA -. x .-> B\nend\nT0 -- y --o T1\nT0 --> A");
    const sr = try cut(g);
    for (sr.pieces) |p| for (p.graph.edges) |e| {
        if (e.isStandIn()) {
            try t.expectEqual(sg.SENTINEL, e.origin);
            try t.expect(p.cluster_id == null);
            try t.expect(sr.isSuper(e.from) or sr.isSuper(e.to));
            continue;
        }
        const root = g.edges[e.origin];
        try t.expectEqual(.{ root.id, root.from, root.to, root.kind }, .{ e.id, e.from, e.to, e.kind });
        try t.expectEqual(.{ root.arrow_from, root.arrow_to, root.label }, .{ e.arrow_from, e.arrow_to, e.label });
    };
}

test "origin chains through a nested cut to the root id" {
    defer @import("../../kit_test.zig").reset();
    const sr = try cut(try kit.graph("flowchart TD\nX -- top --> Y\nsubgraph S\nsubgraph T\nA1 == deep ==> A2\nend\nend"));
    const child = sr.pieces[1].graph;
    try t.expectEqual(.{ 1, 1 }, .{ child.edges.len, child.edges[0].origin });
    const grandchild = (try cut(child)).pieces[1].graph;
    try t.expectEqual(.{ 1, 1 }, .{ grandchild.edges.len, grandchild.edges[0].origin });
    try t.expectEqualStrings("deep", grandchild.edges[0].label.?);
}

test "single-level disjoint subgraphs cut into outer + children" {
    defer @import("../../kit_test.zig").reset();
    const r = try cut(try kit.graph("flowchart TD\nsubgraph c0\nA --> B\nend\nsubgraph c1\nC --> D\nend\nT"));
    try t.expect(!r.isFlat());
    try t.expectEqual(.{ 3, 2, 2, 1 }, .{ r.pieces.len, r.supers.len, r.pieces[1].graph.nodes.len, r.pieces[1].graph.edges.len });
    try t.expectEqual(.{ 3, 0, 1, 2 }, .{ r.pieces[0].graph.nodes.len, r.pieces[0].graph.edges.len, r.supers[0].child_piece, r.supers[1].child_piece });
}

test "a crossing label's room goes to the arrival when its member is lone, else to a lone departure, never to a leg against the flow" {
    defer @import("../../kit_test.zig").reset();
    const head = "flowchart TD\nsubgraph c0\nA\nend\nsubgraph c1\nB\nC\nend\nA -- ab --> B\n";
    const g = try kit.graph(head ++ "T -- tcc --> C");
    const flow = [_]u32{ 0, 0, 1 };
    const members = try room(g, &flow);
    try t.expectEqual(.{ 2, 2, 3, 0 }, .{ members.arrivals.len, members.arrivals[0].label_w, members.arrivals[1].label_w, members.departures[0].label_w });

    const shared = try room(try kit.graph(head ++ "T -- tcc --> B"), &flow);
    for (shared.arrivals) |arr| try t.expectEqual(@as(u32, 0), arr.label_w);
    try t.expectEqual(.{ 1, 2 }, .{ shared.departures.len, shared.departures[0].label_w });

    const one = try kit.graph(head ++ "T");
    const lone = try room(one, &flow);
    try t.expectEqual(.{ 2, 0 }, .{ lone.arrivals[0].label_w, lone.departures[0].label_w });
    const back = try room(one, &.{ 0, 1, 0 });
    try t.expectEqual(.{ 0, 0 }, .{ back.arrivals[0].label_w, back.departures[0].label_w });

    const off = try cut(g);
    for (off.arrivals) |arr| try t.expectEqual(@as(u32, 0), arr.label_w);
    for (off.departures) |d| try t.expectEqual(@as(u32, 0), d.label_w);
}

test "a node's compartments survive into its piece, inside and outside a cluster" {
    defer @import("../../kit_test.zig").reset();
    const g = try pair("P --> a", "P --> b");
    const nodes = @constCast(g.nodes);
    nodes[0].label = "P\n+x";
    nodes[0].compartment_starts = &.{1};
    nodes[1].label = "a\n+y\n+z()";
    nodes[1].compartment_starts = &.{ 1, 2 };
    const sr = try cut(g);
    var seen: usize = 0;
    for (sr.pieces) |p| for (p.graph.nodes) |n| {
        if (sr.isSuper(n.id)) continue;
        try t.expectEqualSlices(u32, nodes[n.id].compartment_starts, n.compartment_starts);
        try t.expectEqualStrings(nodes[n.id].label, n.label);
        seen += @intFromBool(n.compartment_starts.len != 0);
    };
    try t.expectEqual(@as(usize, 2), seen);
}

test "a keyed graph's parts keep each end label under the Graph's names and keep each crossing's label widths" {
    defer @import("../../kit_test.zig").reset();
    var g = try pair("P --> a", "a --> b");
    g.sharing_by_place = false;
    g.end_labels = &.{
        .{ .{ .node = 0, .text = "1" }, .{ .node = 1, .text = "0..n" } },
        .{ .{ .node = 1, .text = "x" }, .{ .node = 2, .text = "yy" } },
    };
    const sr = try cut(g);
    try t.expectEqual(@as(usize, 1), sr.crossings.len);
    try t.expectEqual([2]u32{ 1, 4 }, sr.crossings[0].end_w);
    try t.expectEqual(@as(u32, 4), sr.arrivals[0].end_w);

    const outer = sr.pieces[0].graph;
    const inner = sr.pieces[1].graph;
    try t.expectEqual(.{ g.end_labels.ptr, g.end_labels.ptr }, .{ outer.end_labels.ptr, inner.end_labels.ptr });
    const pre = outer.edges[0];
    try t.expectEqualStrings("1", pre.endLabelOf(outer.end_labels, 0).?.text);
    try t.expect(pre.endLabelOf(outer.end_labels, pre.to) == null);
    const within = inner.edges[0];
    try t.expectEqualStrings("x", within.endLabelOf(inner.end_labels, 1).?.text);
    try t.expectEqualStrings("yy", within.endLabelOf(inner.end_labels, 2).?.text);
}

test "a keyed graph's crossing with no head still arrives; a licensed graph's does not" {
    defer @import("../../kit_test.zig").reset();
    var g = try pair("P --> a", "P --- b");
    try t.expectEqual(@as(usize, 1), (try cut(g)).arrivals.len);
    g.sharing_by_place = false;
    const arrivals = (try cut(keyed(g, null, null))).arrivals;
    try t.expectEqual(@as(usize, 2), arrivals.len);
    try t.expect(arrivals[0].head);
    try t.expect(!arrivals[1].head);
}

test "every labelled crossing of a keyed graph gets its label room, also two into one node" {
    defer @import("../../kit_test.zig").reset();
    var g = try pair("P -- uses --> a", "P -. owns it .-> a");
    for ((try room(g, &.{ 0, 1 })).arrivals) |arr| try t.expectEqual(@as(u32, 0), arr.label_w);
    g.sharing_by_place = false;
    const arrivals = (try room(keyed(g, null, null), &.{ 0, 1 })).arrivals;
    try t.expectEqual(.{ 4, 7 }, .{ arrivals[0].label_w, arrivals[1].label_w });
}

test "a pre-stitching edge lists the declared names of the crossings it stands for, and a real edge lists none" {
    defer @import("../../kit_test.zig").reset();
    const g = try pair("P --> a", "P --- b");
    const edges = @constCast(g.edges);
    edges[0].origin = 5;
    edges[1].origin = 9;
    const sr = try cut(g);
    const outer = sr.pieces[0].graph.edges;
    try t.expectEqual(@as(usize, 1), outer.len);
    try t.expectEqualSlices(sg.EdgeId, &.{ 5, 9 }, outer[0].stands_for_edges);
    for (sr.pieces[1..]) |p| for (p.graph.edges) |e| try t.expect(!e.isStandIn());
}

test "an outer part made only of pre-stitching edges still keeps them out of closure backers" {
    defer @import("../../kit_test.zig").reset();
    const a = kit.arena();
    const g = try kit.graph("flowchart TD\nsubgraph S\na\nend\nsubgraph T\nb\nend\nsubgraph U\nc\nend\na --- b\nb --- c\na --- c");
    const outer = (try cut(g)).pieces[0].graph;
    try t.expectEqual(@as(usize, 3), outer.edges.len);
    for (outer.edges) |e| try t.expect(e.isStandIn());
    try t.expectEqual(@as(usize, 0), (try bundle_commit.backersOf(a, outer, &.{})).len);
    try t.expectEqual(@as(usize, 3), (try bundle_commit.backersOf(a, g, &.{})).len);
}

fn foldedByKeys(first: ?u8, second: ?u8) !split.SplitResult {
    return cut(keyed(try pair("P --> a", "P --> b"), first, second));
}

test "two crossings in no sharing group on one pair get a pre-stitching edge each" {
    defer @import("../../kit_test.zig").reset();
    const sr = try foldedByKeys(null, null);
    const outer = sr.pieces[0].graph.edges;
    try t.expectEqual(@as(usize, 2), outer.len);
    try t.expectEqualSlices(sg.EdgeId, &.{0}, outer[0].stands_for_edges);
    try t.expectEqualSlices(sg.EdgeId, &.{1}, outer[1].stands_for_edges);
    for (sr.crossings) |c| try t.expect(c.private);
}

test "two crossings of one sharing group on one pair fold into one pre-stitching edge" {
    defer @import("../../kit_test.zig").reset();
    const sr = try foldedByKeys(0, 0);
    const outer = sr.pieces[0].graph.edges;
    try t.expectEqual(@as(usize, 1), outer.len);
    try t.expectEqualSlices(sg.EdgeId, &.{ 0, 1 }, outer[0].stands_for_edges);
    for (sr.crossings) |c| try t.expect(!c.private);
}

test "a pre-stitching edge holds only a sharing group its members hold" {
    defer @import("../../kit_test.zig").reset();
    for ([_][2]?u8{ .{ 0, 0 }, .{ 1, 2 }, .{ null, 3 }, .{ null, null } }) |keys| {
        const sr = try foldedByKeys(keys[0], keys[1]);
        for (sr.pieces[0].graph.edges) |e| for (e.stands_for_edges) |m| try t.expectEqual(keys[m], e.share_key);
        for (sr.crossings, keys) |c, k| try t.expectEqual(k, c.share_key);
    }
}

test "a pre-stitching edge answers as the one edge it stands for, and as none when it stands for several" {
    defer @import("../../kit_test.zig").reset();
    const labels = [_]prim.EndLabels{
        .{ .{ .node = 0, .text = "zero" }, null },
        .{ .{ .node = 0, .text = "m" }, .{ .node = 5, .text = "n" } },
    };
    const real = edge(0, 0, 1);
    var one = real;
    one.to = 9;
    one.stands_for_edges = &.{1};
    var several = one;
    several.stands_for_edges = &.{ 0, 1 };

    try t.expectEqual(.{ @as(?sg.EdgeId, 0), @as(?sg.EdgeId, 1), @as(?sg.EdgeId, null) }, .{ real.answersAs(), one.answersAs(), several.answersAs() });
    try t.expectEqualStrings("m", one.endLabelOf(&labels, 0).?.text);
    try t.expect(one.endLabelsOf(&labels)[1] == null);
    try t.expect(several.endLabelOf(&labels, 0) == null);
}

test "a room denial on one declared edge never reaches a pre-stitching edge that stands for another" {
    defer @import("../../kit_test.zig").reset();
    var g = try kit.graph("flowchart TD\nsubgraph N\nA\nB\nend\nX\nZ\nB --> A\nX --> A\nX --> Z");
    g.edges = try kit.arena().dupe(sg.Edge, g.edges);
    @constCast(g.edges)[1].share_key = null;
    g.sharing_by_place = false;
    g.end_labels = &.{ .{ null, null }, .{ .{ .node = 2, .text = "qqqq" }, .{ .node = 0, .text = "1" } }, .{ null, null } };
    const outer = (try cut(g)).pieces[0].graph;
    const pre = outer.edges[0];
    try t.expectEqualSlices(sg.EdgeId, &.{1}, pre.stands_for_edges);
    try t.expectEqual(@as(sg.EdgeId, 1), pre.id);
    try t.expectEqualStrings("qqqq", pre.endLabelOf(outer.end_labels, pre.from).?.text);
    try t.expect(pre.endLabelOf(outer.end_labels, pre.to) == null);

    var c: census.Census = .{ .graph = outer, .lg = undefined, .geom = &.{}, .plan = undefined, .sub_gaps = &.{}, .supers = &.{}, .departures = &.{}, .room_denied = &.{0}, .flow_down = true, .ngaps = 0 };
    try t.expect(c.endLabelled(pre));
    c.room_denied = &.{1};
    try t.expect(!c.endLabelled(pre));
}

test "a cluster-free part keeps the Graph's node and edge names, in today's order" {
    defer @import("../../kit_test.zig").reset();
    const a = kit.arena();
    const edges = [_]sg.Edge{ edge(0, 0, 3), edge(1, 4, 2), edge(2, 3, 4), edge(3, 2, 1) };
    const g = graphOf(
        &.{ node(0, "T", null), node(1, "D", 8), node(2, "B", 7), node(3, "U", null), node(4, "A", 7) },
        &edges,
        &.{ cluster(7, "S", null, &.{ 4, 2 }, &.{8}), cluster(8, "T2", 7, &.{1}, &.{}) },
    );
    const sr = try room(g, &.{ 0, 1, 1 });

    const outer = sr.pieces[0];
    try t.expectEqualSlices(sg.NodeId, &.{ 0, 3, 5 }, outer.index.names);
    for (outer.graph.nodes, outer.index.names) |n, name| try t.expectEqual(name, n.id);
    try t.expectEqual(.{ 5, 2, 0, 2 }, .{ sr.supers[0].outer_node, outer.graph.edges.len, outer.graph.edges[0].id, outer.graph.edges[1].id });
    try t.expectEqualSlices(sg.EdgeId, &.{2}, outer.graph.edges[1].stands_for_edges);

    const inner = sr.pieces[1];
    try t.expectEqualSlices(sg.NodeId, &.{ 4, 2, 1 }, inner.index.names);
    for (inner.graph.nodes, inner.index.names) |n, name| try t.expectEqual(name, n.id);
    try t.expectEqualSlices(sg.NodeId, &.{1}, inner.graph.clusters[0].members);
    try t.expectEqual(@as(usize, 2), inner.graph.edges.len);
    for (inner.graph.edges, [_]sg.EdgeId{ 1, 3 }) |e, name| {
        try t.expectEqual(.{ name, edges[name].from, edges[name].to }, .{ e.id, e.from, e.to });
    }

    try t.expectEqual(.{ 2, 2 }, .{ sr.crossings[0].id, sr.arrivals[0].edge });
    try t.expectEqual(@as(sg.NodeId, 4), (try sr.childInherited(a, 1)).arrivals[0].to);

    const deeper = try split.split(a, inner.graph, try sr.childInherited(a, 1));
    try t.expectEqualSlices(sg.NodeId, &.{ 4, 2, 5 }, deeper.pieces[0].index.names);
    try t.expectEqualSlices(sg.NodeId, &.{1}, deeper.pieces[1].index.names);
    try t.expectEqual(.{ 3, 4 }, .{ deeper.crossings[0].id, deeper.arrivals[0].to });
}

fn named(id: sg.NodeId, raw: []const u8, in: ?sg.ClusterId, at: u32) sg.Node {
    var n = node(id, raw, in);
    n.named = at;
    return n;
}

fn stamped(source: []const u8) !split.SplitResult {
    return cut(try sg.stampMolecules(kit.arena(), try kit.graph(source)));
}

fn expectMolecules(nodes: []const sg.Node, want: []const struct { []const u8, u32 }) !void {
    try t.expectEqual(want.len, nodes.len);
    for (nodes, want) |n, w| {
        try t.expectEqualStrings(w[0], n.raw_id);
        try t.expectEqual(w[1], n.molecule);
    }
}

test "a pre-cluster is named where the source first names a node its cluster holds, at any depth" {
    defer @import("../../kit_test.zig").reset();
    const nodes = [_]sg.Node{ named(0, "T", null, 3), named(1, "A", 0, 2), named(2, "B", 1, 0), named(3, "U", null, 1) };
    const r = try cut(graphOf(&nodes, &.{}, &.{ cluster(0, "K", null, &.{1}, &.{1}), cluster(1, "L", 0, &.{2}, &.{}) }));
    const outer = r.pieces[0].graph.nodes;
    const want = [_]struct { []const u8, u32 }{ .{ "T", 3 }, .{ "U", 1 }, .{ "K", 0 } };
    try t.expectEqual(want.len, outer.len);
    for (outer, want) |n, w| {
        try t.expectEqualStrings(w[0], n.raw_id);
        try t.expectEqual(w[1], n.named);
    }
    for (r.pieces[1].graph.nodes) |n| try t.expectEqual(nodes[n.id].named, n.named);
}

test "an edge connects its two nodes whatever its kind; an edge from a node to itself connects nothing" {
    defer @import("../../kit_test.zig").reset();
    const r = try stamped("flowchart TD\nA\nB\nC\nD\nE\nF\nB --> A\nC ~~~ D\nE -.- D\nF --> F");
    try expectMolecules(r.pieces[0].graph.nodes, &.{ .{ "A", 0 }, .{ "B", 0 }, .{ "C", 1 }, .{ "D", 1 }, .{ "E", 1 }, .{ "F", 2 } });
}

test "a pre-cluster connects as every node its cluster holds, though those nodes are unrelated inside it" {
    defer @import("../../kit_test.zig").reset();
    const a = kit.arena();
    const r = try stamped("flowchart TD\nZ\nX\nY\nsubgraph K\na\nb\nend\nX --> a\nY --> b");
    try expectMolecules(r.pieces[0].graph.nodes, &.{ .{ "Z", 0 }, .{ "X", 1 }, .{ "Y", 1 }, .{ "K", 1 } });
    const inner = try split.split(a, r.pieces[1].graph, try r.childInherited(a, 1));
    try expectMolecules(inner.pieces[0].graph.nodes, &.{ .{ "a", 0 }, .{ "b", 1 } });
}

test "two members of a cluster fed from one node outside it are one molecule nodes of its part, though no edge of the part joins them" {
    defer @import("../../kit_test.zig").reset();
    const a = kit.arena();
    const r = try stamped("flowchart TD\nP\nsubgraph K\nc\na\nb\nsubgraph L\nd\nend\nend\nP --> a\nP --> b\nP --> d");
    const inner = try split.split(a, r.pieces[1].graph, try r.childInherited(a, 1));
    try t.expectEqual(@as(usize, 0), inner.pieces[0].graph.edges.len);
    try expectMolecules(inner.pieces[0].graph.nodes, &.{ .{ "c", 0 }, .{ "a", 1 }, .{ "b", 1 }, .{ "L", 1 } });
}
