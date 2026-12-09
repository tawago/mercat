const std = @import("std");
const kit = @import("../../kit_test.zig");
const permits = @import("../ledger/permits.zig");
const bundle_commit = @import("bundle_commit.zig");
const pb = @import("../base/ledger.zig");
const rc = @import("../base/rail_closure.zig");
const sg = @import("../sem_graph.zig");
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const Pair = [2][]const u8;

const Real = struct {
    graph: sg.SemGraph,
    plan: pb.BundlePermits,
    b: pb.RealizedBundles,

    fn node(r: Real, raw: []const u8) u32 {
        for (r.graph.nodes) |n| if (std.mem.eql(u8, n.raw_id, raw)) return n.id;
        unreachable;
    }

    fn edge(r: Real, pair: Pair) u32 {
        for (r.graph.edges) |e| if (e.from == r.node(pair[0]) and e.to == r.node(pair[1])) return e.id;
        unreachable;
    }

    fn of(r: Real, pair: Pair) pb.RealizedEdgeMembership {
        for (r.b.memberships) |m| if (m.edge == r.edge(pair)) return m;
        unreachable;
    }

    fn again(r: Real, reversed: []const Pair, long: []const Pair) !Real {
        var out = r;
        const ids = try kit.arena().alloc(u32, reversed.len + long.len);
        for (ids[0..reversed.len], reversed) |*id, pair| id.* = r.edge(pair);
        for (ids[reversed.len..], long) |*id, pair| id.* = r.edge(pair);
        out.b = try bundle_commit.realize(kit.arena(), r.graph, &r.plan, ids[0..reversed.len], ids[reversed.len..]);
        return out;
    }
};

fn realize(source: []const u8, reversed: []const Pair) !Real {
    const graph = try kit.graph(source);
    const r: Real = .{ .graph = graph, .plan = (try permits.build(kit.arena(), graph, .joined)).plan, .b = .{} };
    return r.again(reversed, &.{});
}

fn expectCounts(source: []const u8, selected: usize, discharged: usize) !Real {
    const r = try realize(source, &.{});
    try expectEqual(selected, r.b.selected_bundles.len);
    try expectEqual(discharged, r.b.discharged.len);
    return r;
}

fn standIn(graph: sg.SemGraph, pair: u32) !sg.SemGraph {
    const edges = try kit.arena().dupe(sg.Edge, graph.edges);
    for (edges) |*e| {
        e.origin = e.id;
        if (e.id == pair) e.stands_for_edges = &.{9};
    }
    var piece = graph;
    piece.edges = edges;
    return piece;
}

test "a labeled or decorated declaration cannot back a leaf pair" {
    defer @import("../../kit_test.zig").reset();
    for ([_][]const u8{ "A -- why --- B", "A --> B", "A -.- B" }, [_]usize{ 1, 0, 0 }) |pair, want| {
        const r = try realize(try std.fmt.allocPrint(kit.arena(), "flowchart TD\n  A --- Z\n  B --- Z\n  {s}\n", .{pair}), &.{});
        try expectEqual(want, r.b.discharged.len);
    }
}

test "a reversed member does not hide a closure refusal behind a null disposition" {
    defer @import("../../kit_test.zig").reset();
    const r = try realize("flowchart TD\n  A --- Z\n  B --- Z\n  Z --- W\n  W --- Q\n  Q --- Z\n", &.{.{ "Q", "Z" }});
    try expectEqual(@as(usize, 0), r.b.selected_bundles.len);
    for ([_]Pair{ .{ "A", "Z" }, .{ "B", "Z" } }) |pair| try expect(r.of(pair).target.? == .independent);
}

test "a clique whose pair edges are other rails' members keeps a rail" {
    defer @import("../../kit_test.zig").reset();
    const r = try realize("flowchart TD\n  Z --- A\n  Z --- B\n  Z --- C\n  A --- B\n  A --- C\n  B --- C\n", &.{});
    try expect(r.b.selected_bundles.len > 0);
    for (r.b.discharged, 0..) |co, i| {
        try expect(!pb.containsEdge(r.b.discharged[0..i], co));
        for (r.b.selected_bundles) |sj| try expect(!pb.containsEdge(sj.members, co));
    }
}

test "a single fan with its own fully declared clique keeps the whole rail" {
    defer @import("../../kit_test.zig").reset();
    const r = try expectCounts("flowchart TD\n  A --- Z\n  B --- Z\n  C --- Z\n  A --- B\n  A --- C\n  B --- C\n", 1, 3);
    const rail = r.b.selected_bundles[0];
    for (r.plan.groups) |g| if (g.id == rail.candidate_bundle) try expect(g.direction == .in and g.pivot == r.node("Z"));
    try expectEqual(@as(usize, 3), rail.members.len);
    for ([_]Pair{ .{ "A", "B" }, .{ "A", "C" }, .{ "B", "C" } }) |pair| try expect(pb.containsEdge(r.b.discharged, r.edge(pair)));
}

test "two rails asserting one declared pair both refuse" {
    defer @import("../../kit_test.zig").reset();
    const r = try expectCounts("flowchart TD\n  A --- Z\n  B --- Z\n  A --- W\n  B --- W\n  A --- B\n", 0, 0);
    for ([_]Pair{ .{ "A", "Z" }, .{ "B", "Z" }, .{ "A", "W" }, .{ "B", "W" } }) |pair| try expect(r.of(pair).target.? == .independent);
}

test "one rail's pair survives when no second rail asserts it" {
    defer @import("../../kit_test.zig").reset();
    const r = try expectCounts("flowchart TD\n  A --- Z\n  B --- Z\n  A --- W\n  A --- B\n", 1, 1);
    try expectEqual(r.edge(.{ "A", "B" }), r.b.discharged[0]);
}

test "a salvaged rail whose pair another rail also asserts is refused with it" {
    defer @import("../../kit_test.zig").reset();
    _ = try expectCounts("flowchart TD\n  A --- Z\n  B --- Z\n  C --- Z\n  A --- W\n  B --- W\n  A --- B\n", 0, 0);
}

test "a complete bipartite of selected arrivals licenses one fused union" {
    defer @import("../../kit_test.zig").reset();
    const r = try expectCounts("flowchart TD\n  S1 --> M1\n  S1 --> M2\n  S1 --> M3\n  S2 --> M1\n  S2 --> M2\n  S2 --> M3\n  S3 --> M1\n  S3 --> M2\n  S3 --> M3\n", 3, 0);
    try expectEqual(@as(usize, 1), r.b.fused.len);
    try expectEqual(@as(usize, 9), r.b.fused[0].len);
}

test "an incomplete bipartite of selected arrivals licenses no fused union" {
    defer @import("../../kit_test.zig").reset();
    const r = try realize("flowchart TD\n  S1 --> M1\n  S1 --> M2\n  S1 --> M3\n  S2 --> M1\n  S2 --> M2\n  S2 --> M3\n  S3 --> M1\n  S3 --> M2\n", &.{});
    try expect(r.b.selected_bundles.len >= 2);
    try expectEqual(@as(usize, 1), r.b.fused.len);
    try expectEqual(@as(usize, 6), r.b.fused[0].len);
    for (r.b.fused[0]) |id| try expect(r.graph.edgeById(id).?.to != r.node("M3"));
}

test "a head at the source end or mixed stroke kinds never bundle a fused union" {
    defer @import("../../kit_test.zig").reset();
    for ([_][]const u8{ "flowchart TD\n  A --> C\n  B --> C\n  A <-- D\n  B <-- D\n", "flowchart TD\n  A --> C\n  B --> C\n  A -.-> D\n  B -.-> D\n" }) |source| {
        try expectEqual(@as(usize, 0), (try realize(source, &.{})).b.fused.len);
    }
}

test "two disjoint complete unions chained by a shared source each fuse alone" {
    defer @import("../../kit_test.zig").reset();
    const fused = (try realize("flowchart TD\n  A --> C\n  A --> D\n  B --> C\n  B --> D\n  B --> F\n  B --> G\n  E --> F\n  E --> G\n", &.{})).b.fused;
    try expectEqual(@as(usize, 2), fused.len);
    try expect(fused[0].len == 4 and fused[1].len == 4);
}

test "a near member selected at both ends keeps its arrival rail, a long member keeps both" {
    defer @import("../../kit_test.zig").reset();
    const ac: Pair = .{ "A", "C" };
    const near = try expectCounts("flowchart TD\n  A --> B\n  A --> C\n  B --> C\n", 1, 0);
    try expect(near.of(ac).target.? == .selected and near.of(ac).source.? == .independent);
    const both = try near.again(&.{}, &.{ac});
    try expectEqual(@as(usize, 2), both.b.selected_bundles.len);
    try expect(both.of(ac).source.? == .selected and both.of(ac).target.? == .selected);
}

test "a rail forms without its reversed members, out or in" {
    defer @import("../../kit_test.zig").reset();
    const out = try realize("flowchart TD\n  Z --> A\n  Z --> B\n  Z --> C\n", &.{.{ "Z", "C" }});
    try expectEqual(@as(usize, 1), out.b.selected_bundles.len);
    try std.testing.expectEqualSlices(u32, &.{ out.edge(.{ "Z", "A" }), out.edge(.{ "Z", "B" }) }, out.b.selected_bundles[0].members);
    try expect(out.of(.{ "Z", "C" }).source.? == .independent);
    const in = try realize("flowchart TD\n  A --> Z\n  B --> Z\n  C --> Z\n", &.{.{ "C", "Z" }});
    try expectEqual(@as(usize, 1), in.b.selected_bundles.len);
    try std.testing.expectEqualSlices(u32, &.{ in.edge(.{ "A", "Z" }), in.edge(.{ "B", "Z" }) }, in.b.selected_bundles[0].members);
    try expect(in.of(.{ "C", "Z" }).target.? == .independent);
}

test "a stand-in edge backs no pair of a piece's rail" {
    defer @import("../../kit_test.zig").reset();
    const a = kit.arena();
    const flat = try realize("flowchart TD\n  A --- Z\n  B --- Z\n  A --- B\n", &.{});
    const pair = flat.edge(.{ "A", "B" });
    try std.testing.expectEqualSlices(u32, &.{pair}, flat.b.discharged);
    const piece = try standIn(flat.graph, pair);
    const own = (try permits.buildPiece(a, piece)).plan;
    const refused = try bundle_commit.realize(a, piece, &own, &.{}, &.{});
    try expectEqual(@as(usize, 0), refused.selected_bundles.len + refused.discharged.len);
}

test "the backers of a piece are its declared edges; a flat graph's are all its edges" {
    defer @import("../../kit_test.zig").reset();
    const a = kit.arena();
    const r = try realize("flowchart TD\n  A --- Z\n  B --- Z\n  A --- B\n  B --- A\n  C --> C\n", &.{});
    const members = [_]rc.Member{
        .{ .edge = r.edge(.{ "A", "Z" }), .leaf = r.node("A"), .kind = 0, .arrow_free = true, .undecorated = true },
        .{ .edge = r.edge(.{ "B", "Z" }), .leaf = r.node("B"), .kind = 0, .arrow_free = true, .undecorated = true },
    };
    const flat = try bundle_commit.backersOf(a, r.graph, &members);
    try expectEqual(@as(usize, 2), flat.len);
    try expect(flat[0].edge == r.edge(.{ "A", "B" }) and flat[1].edge == r.edge(.{ "B", "A" }));
    const declared = try bundle_commit.backersOf(a, try standIn(r.graph, r.edge(.{ "A", "B" })), &members);
    try expectEqual(@as(usize, 1), declared.len);
    try expectEqual(r.edge(.{ "B", "A" }), declared[0].edge);
}

test "a part cut from a graph whose plan is flat reads that plan by place, not by name" {
    defer @import("../../kit_test.zig").reset();
    const a = kit.arena();
    const r = try realize("flowchart TD\n  E --- B\n  C --> A\n  E <--> B\n", &.{});
    try expect(r.plan.isFlat() and r.plan.groups.len != 0);
    try std.testing.expectEqualDeep(r.plan.groups, (try bundle_commit.effectivePlan(a, r.graph, &r.plan, false)).?.groups);
    const ca = r.edge(.{ "C", "A" });
    var part = r.graph;
    part.nodes = &.{ r.graph.nodes[r.node("C")], r.graph.nodes[r.node("A")] };
    part.edges = &.{r.graph.edges[ca]};
    const read = (try bundle_commit.effectivePlan(a, part, &r.plan, true)).?;
    for (r.plan.groups, read.groups) |want, got| for (want.members, got.members) |m, got_m| if (m == 0) try expectEqual(ca, got_m) else try expect(part.edgeById(got_m) == null);
    for (r.plan.memberships, read.memberships) |want, got| if (want.edge == 0) try expectEqual(ca, got.edge) else try expect(part.edgeById(got.edge) == null);
}
