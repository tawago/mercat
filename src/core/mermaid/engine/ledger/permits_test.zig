const std = @import("std");
const kit = @import("../../kit_test.zig");
const sg = @import("../sem_graph.zig");
const pb = @import("../base/ledger.zig");
const planner = @import("permits.zig");
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const mkEdge = kit.mkEdge;
const nodes = [_]sg.Node{ kit.mkNode(0, "A"), kit.mkNode(1, "B"), kit.mkNode(2, "C"), kit.mkNode(3, "D"), kit.mkNode(4, "X") };
const fan_nodes = [_]sg.Node{ kit.mkNode(0, "P"), kit.mkNode(1, "A"), kit.mkNode(2, "B"), kit.mkNode(3, "C"), kit.mkNode(4, "D") };

fn graph(edges: []const sg.Edge) sg.SemGraph {
    return kit.mkGraph(.TD, &nodes, edges);
}

fn expectPrepared(want: []const pb.EdgeId, g: sg.SemGraph, source: []const pb.EdgeId) !void {
    try std.testing.expectEqualSlices(pb.EdgeId, want, try planner.prepareRailMembers(kit.arena(), g, .out, 0, source));
}

fn membershipOf(plan: pb.BundlePermits, id: pb.EdgeId) pb.BundleMembership {
    for (plan.memberships) |membership| if (membership.edge == id) return membership;
    unreachable;
}

fn canonicalBytes(g: sg.SemGraph) ![]const u8 {
    const plan = (try planner.build(kit.arena(), g, .joined)).plan;
    var bytes: std.Io.Writer.Allocating = .init(kit.arena());
    for (plan.groups) |group| try bytes.writer.print("g:{d}:{s}:{d}:{any}\n", .{ group.id, @tagName(group.direction), group.pivot, group.members });
    for (plan.memberships) |m| try bytes.writer.print("m:{d}:{any}:{any}\n", .{ m.edge, m.source_group, m.target_group });
    return bytes.written();
}

test "discovery groups fans by shared end, keeps parallel pairs, and leaves chains and self-loops independent" {
    defer @import("../../kit_test.zig").reset();
    const G = struct { dir: pb.BundleDirection, pivot: sg.NodeId, members: []const pb.EdgeId };
    const Row = struct { edges: []const sg.Edge, groups: ?[]const G = &.{}, memberships: ?usize = null, independent: []const pb.EdgeId = &.{}, dual: ?pb.EdgeId = null };
    const rows = [_]Row{
        .{ .edges = &.{}, .memberships = 0 },
        .{ .edges = &.{mkEdge(7, 0, 1)}, .memberships = 1, .independent = &.{7} },
        .{ .edges = &.{ mkEdge(8, 0, 2), mkEdge(4, 0, 1) }, .groups = &.{.{ .dir = .out, .pivot = 0, .members = &.{ 4, 8 } }} },
        .{ .edges = &.{ mkEdge(9, 2, 4), mkEdge(3, 1, 4) }, .groups = &.{.{ .dir = .in, .pivot = 4, .members = &.{ 3, 9 } }} },
        .{ .edges = &.{ mkEdge(11, 0, 4), mkEdge(12, 0, 1), mkEdge(13, 2, 4) }, .groups = null, .dual = 11 },
        .{ .edges = &.{ mkEdge(0, 0, 1), mkEdge(1, 1, 2), mkEdge(2, 2, 3) }, .memberships = 3 },
        .{ .edges = &.{ mkEdge(2, 0, 1), mkEdge(7, 0, 1) }, .groups = &.{ .{ .dir = .out, .pivot = 0, .members = &.{ 2, 7 } }, .{ .dir = .in, .pivot = 1, .members = &.{ 2, 7 } } } },
        .{ .edges = &.{ mkEdge(0, 0, 4), mkEdge(1, 4, 4) }, .memberships = 2, .independent = &.{ 0, 1 } },
        .{ .edges = &.{ mkEdge(0, 0, 4), mkEdge(1, 1, 4), mkEdge(2, 4, 4) }, .groups = &.{.{ .dir = .in, .pivot = 4, .members = &.{ 0, 1 } }}, .independent = &.{2} },
    };
    for (rows) |row| {
        const plan = (try planner.build(kit.arena(), graph(row.edges), .joined)).plan;
        if (row.groups) |want| {
            try expectEqual(want.len, plan.groups.len);
            for (want, plan.groups) |w, got| {
                try expect(w.dir == got.direction and w.pivot == got.pivot);
                try std.testing.expectEqualSlices(pb.EdgeId, w.members, got.members);
            }
        }
        if (row.memberships) |n| try expectEqual(n, plan.memberships.len);
        for (row.independent) |id| try expect(membershipOf(plan, id).source_group == null and membershipOf(plan, id).target_group == null);
        if (row.dual) |id| try expect(membershipOf(plan, id).source_group != null and membershipOf(plan, id).target_group != null);
    }
}

test "V-D-EDGE-ID-05: edge-array permutation preserves canonical plan bytes" {
    defer @import("../../kit_test.zig").reset();
    const ordered = [_]sg.Edge{ mkEdge(30, 0, 4), mkEdge(10, 0, 1), mkEdge(20, 2, 4), mkEdge(40, 0, 3) };
    const shuffled = [_]sg.Edge{ ordered[2], ordered[0], ordered[3], ordered[1] };
    try std.testing.expectEqualStrings(try canonicalBytes(graph(&ordered)), try canonicalBytes(graph(&shuffled)));
}

test "V-D-EDGE-ID-02: clustered graph returns empty plan and the skip marker" {
    defer @import("../../kit_test.zig").reset();
    for ([_]struct { members: []const sg.NodeId, edges: []const sg.Edge }{ .{ .members = &.{}, .edges = &.{} }, .{ .members = &.{ 1, 2 }, .edges = &.{ mkEdge(0, 0, 1), mkEdge(1, 0, 2) } } }) |case| {
        var clustered = graph(case.edges);
        clustered.clusters = &.{.{ .id = 0, .raw_id = "S", .label = "S", .parent = null, .members = case.members, .sub_clusters = &.{} }};
        const plan = (try planner.build(kit.arena(), clustered, .joined)).plan;
        try expectEqual(pb.BundlePermits.Scope.skipped_clustered, plan.scope);
        try expectEqual(@as(usize, 0), plan.groups.len + plan.memberships.len);
    }
}

test "rail preparation salvages distinct leaves and rejects antiparallel or self-loop members" {
    defer @import("../../kit_test.zig").reset();
    const g = graph(&.{ mkEdge(10, 0, 1), mkEdge(11, 0, 1), mkEdge(12, 0, 2), mkEdge(13, 1, 0), mkEdge(14, 0, 0) });
    try expectPrepared(&.{ 10, 12 }, g, &.{ 10, 11, 12, 13, 14 });
    try expectPrepared(&.{}, g, &.{ 10, 13 });
    try expectPrepared(&.{}, g, &.{ 10, 14 });
    try expectPrepared(&.{ 10, 12 }, g, &.{ 10, 10, 12 });
    try expectPrepared(&.{}, graph(&.{ mkEdge(20, 0, 1), mkEdge(21, 2, 3) }), &.{ 20, 21 });
}

test "rail preparation takes the pivot decoration with the most leaves, then the kind" {
    defer @import("../../kit_test.zig").reset();
    var edges = [_]sg.Edge{ mkEdge(10, 0, 1), mkEdge(11, 0, 2), mkEdge(12, 0, 3), mkEdge(13, 0, 4), mkEdge(14, 0, 1) };
    const g = kit.mkGraph(.TD, &fan_nodes, &edges);
    try expectPrepared(&.{ 10, 11, 12, 13 }, g, &.{ 10, 11, 12, 13 });
    edges[2].kind = .dotted;
    edges[3].kind = .dotted;
    try expectPrepared(&.{ 10, 11 }, g, &.{ 10, 11, 12, 13 });
    try expectPrepared(&.{ 10, 11 }, g, &.{ 13, 11, 12, 10 });
    edges[2].kind = .solid;
    edges[3].kind = .solid;
    edges[2].arrow_from = .circle;
    edges[3].arrow_from = .circle;
    try expectPrepared(&.{ 10, 11 }, g, &.{ 10, 11, 12, 13 });
    edges[3].kind = .dotted;
    try expectPrepared(&.{ 10, 11 }, g, &.{ 10, 11, 12, 13 });
    try expectPrepared(&.{ 10, 11 }, g, &.{ 13, 11, 12, 10 });
    edges[3].kind = .solid;
    edges[4].arrow_from = .circle;
    edges[4].kind = .dotted;
    try expectPrepared(&.{ 12, 13 }, g, &.{ 10, 11, 12, 13, 14 });
}

test "rail preparation ignores an invisible plurality" {
    defer @import("../../kit_test.zig").reset();
    var edges = [_]sg.Edge{ mkEdge(10, 0, 1), mkEdge(11, 0, 2), mkEdge(12, 0, 3), mkEdge(13, 0, 4), mkEdge(14, 0, 1) };
    for (edges[2..], [_]sg.ArrowEnd{ .circle, .cross, .open }) |*e, end| {
        e.kind = .invisible;
        e.arrow_from = end;
    }
    try expectPrepared(&.{ 10, 11 }, graph(&edges), &.{ 14, 13, 12, 11, 10 });
}

test "piece plan licenses a fan in piece-local ids; pre-stitching edges take no part" {
    defer @import("../../kit_test.zig").reset();
    var edges = [_]sg.Edge{ mkEdge(0, 0, 1), mkEdge(1, 0, 2), mkEdge(2, 0, 3), mkEdge(3, 4, 0) };
    for (edges[0..3], [_]sg.EdgeId{ 9, 5, 7 }) |*e, origin| e.origin = origin;
    edges[3].stands_for_edges = &.{8};
    const plan = (try planner.buildPiece(kit.arena(), graph(&edges))).plan;
    try expect(plan.scope == .piece and !plan.isFlat());
    try expectEqual(@as(usize, 1), plan.groups.len);
    try expect(plan.groups[0].direction == .out and plan.groups[0].pivot == 0);
    try std.testing.expectEqualSlices(pb.EdgeId, &.{ 0, 1, 2 }, plan.groups[0].members);
    try expectEqual(@as(usize, 3), plan.memberships.len);
    for (plan.memberships) |m| try expect(m.edge <= 2);
}

test "rail preparation keeps one share key, and an edge without one never joins" {
    defer @import("../../kit_test.zig").reset();
    var edges = [_]sg.Edge{ mkEdge(10, 0, 1), mkEdge(11, 0, 2), mkEdge(12, 0, 3), mkEdge(13, 0, 4) };
    for (&edges, [_]?u8{ 1, 2, 2, null }) |*e, k| e.share_key = k;
    var g = kit.mkGraph(.TD, &fan_nodes, &edges);
    g.related_divergent_apart = true;
    try expectPrepared(&.{ 11, 12 }, g, &.{ 10, 11, 12, 13 });
    for ((try planner.build(kit.arena(), g, .joined)).plan.groups) |group| try expect(!pb.containsEdge(group.members, 13));
    edges[2].share_key = null;
    try expectPrepared(&.{}, g, &.{ 10, 11, 12, 13 });
}
