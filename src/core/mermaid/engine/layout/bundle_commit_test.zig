const std = @import("std");
const kit = @import("../../kit_test.zig");
const permits = @import("../ledger/permits.zig");
const bundle_commit = @import("bundle_commit.zig");
const pb = @import("../base/ledger.zig");
const rc = @import("../base/rail_closure.zig");
const sg = @import("../sem_graph.zig");

fn nodeId(graph: anytype, raw: []const u8) u32 {
    for (graph.nodes) |n| if (std.mem.eql(u8, n.raw_id, raw)) return n.id;
    unreachable;
}

fn edgeIdOf(graph: anytype, from: []const u8, to: []const u8) u32 {
    for (graph.edges) |e| if (e.from == nodeId(graph, from) and e.to == nodeId(graph, to)) return e.id;
    unreachable;
}

fn targetOf(bundles: anytype, edge: u32) ?@TypeOf(bundles.memberships[0].target) {
    for (bundles.memberships) |m| if (m.edge == edge) return m.target;
    return null;
}

const Realized = struct { graph: sg.SemGraph, plan: pb.BundlePermits, bundles: pb.RealizedBundles };

fn realized(source: []const u8, reversed_pair: ?[2][]const u8) !Realized {
    const graph = try kit.graph(source);
    const plan = (try permits.build(kit.arena(), graph, .joined)).plan;
    const reversed: []const u32 = if (reversed_pair) |pair| try kit.arena().dupe(u32, &.{edgeIdOf(graph, pair[0], pair[1])}) else &.{};
    return .{ .graph = graph, .plan = plan, .bundles = try bundle_commit.realize(kit.arena(), graph, &plan, reversed, &.{}) };
}

fn counts(source: []const u8) ![3]usize {
    const b = (try realized(source, null)).bundles;
    return .{ b.selected_bundles.len, b.discharged.len, b.fused.len };
}

test "a labeled or decorated declaration cannot back a leaf pair" {
    for ([_][]const u8{ "A -- why --- B", "A --> B", "A -.- B" }, [_]usize{ 1, 0, 0 }) |declared, want| {
        try std.testing.expectEqual(want, (try counts(try std.fmt.allocPrint(kit.arena(), "flowchart TD\n  A --- Z\n  B --- Z\n  {s}\n", .{declared})))[1]);
    }
}

test "a reversed member does not hide a closure refusal behind a null disposition" {
    const r = try realized("flowchart TD\n  A --- Z\n  B --- Z\n  Z --- W\n  W --- Q\n  Q --- Z\n", .{ "Q", "Z" });
    try std.testing.expectEqual(@as(usize, 0), r.bundles.selected_bundles.len);
    for ([_][]const u8{ "A", "B" }) |leaf| try std.testing.expect(targetOf(r.bundles, edgeIdOf(r.graph, leaf, "Z")).?.? == .independent);
}

test "a clique whose pair edges are other rails' members keeps a rail" {
    const bundles = (try realized("flowchart TD\n  Z --- A\n  Z --- B\n  Z --- C\n  A --- B\n  A --- C\n  B --- C\n", null)).bundles;
    try std.testing.expect(bundles.selected_bundles.len > 0);
    for (bundles.discharged, 0..) |co, i| {
        for (bundles.discharged[0..i]) |prev| try std.testing.expect(prev != co);
        for (bundles.selected_bundles) |sj| for (sj.members) |m| try std.testing.expect(m != co);
    }
}

test "a single fan with its own fully declared clique keeps the whole rail" {
    const r = try realized("flowchart TD\n  A --- Z\n  B --- Z\n  C --- Z\n  A --- B\n  A --- C\n  B --- C\n", null);
    try std.testing.expectEqual(@as(usize, 1), r.bundles.selected_bundles.len);
    const rail = r.bundles.selected_bundles[0];
    for (r.plan.groups) |g| if (g.id == rail.candidate_bundle) try std.testing.expectEqual(.{ pb.BundleDirection.in, nodeId(r.graph, "Z") }, .{ g.direction, g.pivot });
    try std.testing.expectEqual(.{ @as(usize, 3), @as(usize, 3) }, .{ rail.members.len, r.bundles.discharged.len });
    for ([_][2][]const u8{ .{ "A", "B" }, .{ "A", "C" }, .{ "B", "C" } }) |pair| try std.testing.expect(rc.contains(r.bundles.discharged, edgeIdOf(r.graph, pair[0], pair[1])));
}

test "two rails asserting one declared pair both refuse; one rail's pair survives when no second rail asserts it; a salvaged rail is refused with it" {
    const both = try realized("flowchart TD\n  A --- Z\n  B --- Z\n  A --- W\n  B --- W\n  A --- B\n", null);
    try std.testing.expectEqual(.{ @as(usize, 0), @as(usize, 0) }, .{ both.bundles.selected_bundles.len, both.bundles.discharged.len });
    for ([_][2][]const u8{ .{ "A", "Z" }, .{ "B", "Z" }, .{ "A", "W" }, .{ "B", "W" } }) |pair| try std.testing.expect(targetOf(both.bundles, edgeIdOf(both.graph, pair[0], pair[1])).?.? == .independent);
    const one = try realized("flowchart TD\n  A --- Z\n  B --- Z\n  A --- W\n  A --- B\n", null);
    try std.testing.expectEqual(.{ @as(usize, 1), @as(usize, 1), edgeIdOf(one.graph, "A", "B") }, .{ one.bundles.selected_bundles.len, one.bundles.discharged.len, one.bundles.discharged[0] });
    try std.testing.expectEqual([3]usize{ 0, 0, 0 }, try counts("flowchart TD\n  A --- Z\n  B --- Z\n  C --- Z\n  A --- W\n  B --- W\n  A --- B\n"));
}

test "a complete bipartite of selected arrivals licenses one fused union; an incomplete one fuses only its complete part" {
    const full = "flowchart TD\n  S1 --> M1\n  S1 --> M2\n  S1 --> M3\n  S2 --> M1\n  S2 --> M2\n  S2 --> M3\n  S3 --> M1\n  S3 --> M2\n";
    const complete = (try realized(full ++ "  S3 --> M3\n", null)).bundles;
    try std.testing.expectEqual(.{ @as(usize, 3), @as(usize, 1), @as(usize, 9) }, .{ complete.selected_bundles.len, complete.fused.len, complete.fused[0].len });
    const short = try realized(full, null);
    try std.testing.expect(short.bundles.selected_bundles.len >= 2);
    try std.testing.expectEqual(.{ @as(usize, 1), @as(usize, 6) }, .{ short.bundles.fused.len, short.bundles.fused[0].len });
    for (short.bundles.fused[0]) |id| try std.testing.expect(short.graph.edgeById(id).?.to != nodeId(short.graph, "M3"));
}

test "a head at the source end or mixed stroke kinds never bundle a fused union" {
    const sources = [_][]const u8{
        "flowchart TD\n  A --> C\n  B --> C\n  A <-- D\n  B <-- D\n",
        "flowchart TD\n  A --> C\n  B --> C\n  A -.-> D\n  B -.-> D\n",
    };
    for (sources) |source| {
        const a = kit.arena();
        const graph = try kit.graph(source);
        const plan = (try permits.build(a, graph, .joined)).plan;
        const bundles = try bundle_commit.realize(a, graph, &plan, &.{}, &.{});
        try std.testing.expectEqual(@as(usize, 0), bundles.fused.len);
    }
}

test "two disjoint complete unions chained by a shared source each fuse alone" {
    const a = kit.arena();
    const graph = try kit.graph("flowchart TD\n  A --> C\n  A --> D\n  B --> C\n  B --> D\n" ++
        "  B --> F\n  B --> G\n  E --> F\n  E --> G\n");
    const plan = (try permits.build(a, graph, .joined)).plan;
    const bundles = try bundle_commit.realize(a, graph, &plan, &.{}, &.{});
    try std.testing.expectEqual(@as(usize, 2), bundles.fused.len);
    try std.testing.expectEqual(@as(usize, 4), bundles.fused[0].len);
    try std.testing.expectEqual(@as(usize, 4), bundles.fused[1].len);
}

test "a near member selected at both ends keeps its arrival rail, a long member keeps both" {
    const a = kit.arena();
    const graph = try kit.graph("flowchart TD\n  A --> B\n  A --> C\n  B --> C\n");
    const plan = (try permits.build(a, graph, .joined)).plan;
    const near = try bundle_commit.realize(a, graph, &plan, &.{}, &.{});
    try std.testing.expectEqual(@as(usize, 1), near.selected_bundles.len);
    const ac = edgeIdOf(graph, "A", "C");
    try std.testing.expect(targetOf(near, ac).?.? == .selected);
    for (near.memberships) |rm| if (rm.edge == ac) try std.testing.expect(rm.source.? == .independent);

    const long = [_]u32{ac};
    const both = try bundle_commit.realize(a, graph, &plan, &.{}, &long);
    try std.testing.expectEqual(@as(usize, 2), both.selected_bundles.len);
    for (both.memberships) |rm| if (rm.edge == ac) {
        try std.testing.expect(rm.source.? == .selected);
        try std.testing.expect(rm.target.? == .selected);
    };
}

fn sourceOf(bundles: anytype, edge: u32) ?@TypeOf(bundles.memberships[0].source) {
    for (bundles.memberships) |m| if (m.edge == edge) return m.source;
    return null;
}

test "an out-rail forms without its reversed members" {
    const a = kit.arena();
    const graph = try kit.graph("flowchart TD\n  Z --> A\n  Z --> B\n  Z --> C\n");
    const plan = (try permits.build(a, graph, .joined)).plan;
    const reversed = [_]u32{edgeIdOf(graph, "Z", "C")};
    const bundles = try bundle_commit.realize(a, graph, &plan, &reversed, &.{});
    try std.testing.expectEqual(@as(usize, 1), bundles.selected_bundles.len);
    try std.testing.expectEqualSlices(u32, &.{ edgeIdOf(graph, "Z", "A"), edgeIdOf(graph, "Z", "B") }, bundles.selected_bundles[0].members);
    try std.testing.expect(sourceOf(bundles, edgeIdOf(graph, "Z", "C")).?.? == .independent);
}

test "an in-rail forms without its reversed members" {
    const a = kit.arena();
    const graph = try kit.graph("flowchart TD\n  A --> Z\n  B --> Z\n  C --> Z\n");
    const plan = (try permits.build(a, graph, .joined)).plan;
    const reversed = [_]u32{edgeIdOf(graph, "C", "Z")};
    const bundles = try bundle_commit.realize(a, graph, &plan, &reversed, &.{});
    try std.testing.expectEqual(@as(usize, 1), bundles.selected_bundles.len);
    try std.testing.expectEqualSlices(u32, &.{ edgeIdOf(graph, "A", "Z"), edgeIdOf(graph, "B", "Z") }, bundles.selected_bundles[0].members);
    try std.testing.expect(targetOf(bundles, edgeIdOf(graph, "C", "Z")).?.? == .independent);
}

test "a stand-in edge backs no pair of a piece's rail" {
    const a = kit.arena();
    const graph = try kit.graph("flowchart TD\n  A --- Z\n  B --- Z\n  A --- B\n");
    const pair = edgeIdOf(graph, "A", "B");
    const edges = try a.dupe(@TypeOf(graph.edges[0]), graph.edges);
    for (edges) |*e| {
        e.origin = e.id;
        if (e.id == pair) e.stands_for_edges = &.{9};
    }
    var piece = graph;
    piece.edges = edges;

    const flat = (try permits.build(a, graph, .joined)).plan;
    const backed = try bundle_commit.realize(a, graph, &flat, &.{}, &.{});
    try std.testing.expectEqualSlices(u32, &.{pair}, backed.discharged);

    const own = (try permits.buildPiece(a, piece)).plan;
    const refused = try bundle_commit.realize(a, piece, &own, &.{}, &.{});
    try std.testing.expectEqual(@as(usize, 0), refused.selected_bundles.len);
    try std.testing.expectEqual(@as(usize, 0), refused.discharged.len);
}

test "the backers of a piece are its declared edges; a flat graph's are all its edges" {
    const a = kit.arena();
    const graph = try kit.graph("flowchart TD\n  A --- Z\n  B --- Z\n  A --- B\n  B --- A\n  C --> C\n");
    const za = edgeIdOf(graph, "A", "Z");
    const pair = edgeIdOf(graph, "A", "B");
    const back = edgeIdOf(graph, "B", "A");
    const members = [_]rc.Member{
        .{ .edge = za, .leaf = nodeId(graph, "A"), .kind = 0, .arrow_free = true, .undecorated = true },
        .{ .edge = edgeIdOf(graph, "B", "Z"), .leaf = nodeId(graph, "B"), .kind = 0, .arrow_free = true, .undecorated = true },
    };

    const flat = try bundle_commit.backersOf(a, graph, &members);
    try std.testing.expectEqual(@as(usize, 2), flat.len);
    try std.testing.expectEqual(pair, flat[0].edge);
    try std.testing.expectEqual(back, flat[1].edge);

    const edges = try a.dupe(@TypeOf(graph.edges[0]), graph.edges);
    for (edges) |*e| {
        e.origin = e.id;
        if (e.id == pair) e.stands_for_edges = &.{9};
    }
    var piece = graph;
    piece.edges = edges;
    const declared = try bundle_commit.backersOf(a, piece, &members);
    try std.testing.expectEqual(@as(usize, 1), declared.len);
    try std.testing.expectEqual(back, declared[0].edge);
}

test "a part cut from a graph whose plan is flat reads that plan by place, not by name" {
    const a = kit.arena();
    const graph = try kit.graph("flowchart TD\n  E --- B\n  C --> A\n  E <--> B\n");
    const plan = (try permits.build(a, graph, .joined)).plan;
    try std.testing.expect(plan.isFlat());
    try std.testing.expect(plan.groups.len != 0);

    const whole = (try bundle_commit.effectivePlan(a, graph, &plan, false)).?;
    try std.testing.expectEqualDeep(plan.groups, whole.groups);

    const ca = edgeIdOf(graph, "C", "A");
    var part = graph;
    const nodes = [_]@TypeOf(graph.nodes[0]){ graph.nodes[nodeId(graph, "C")], graph.nodes[nodeId(graph, "A")] };
    const edges = [_]@TypeOf(graph.edges[0]){graph.edges[ca]};
    part.nodes = &nodes;
    part.edges = &edges;
    const read = (try bundle_commit.effectivePlan(a, part, &plan, true)).?;
    for (plan.groups, read.groups) |want, got| for (want.members, got.members) |m, r| {
        if (m == 0) try std.testing.expectEqual(ca, r) else try std.testing.expect(part.edgeById(r) == null);
    };
    for (plan.memberships, read.memberships) |want, got| {
        if (want.edge == 0) try std.testing.expectEqual(ca, got.edge) else try std.testing.expect(part.edgeById(got.edge) == null);
    }
}
