const std = @import("std");
const kit = @import("../../kit_test.zig");
const ledger = @import("../base/ledger.zig");
const rail_star = @import("../base/rail_star.zig");
const sg = @import("../sem_graph.zig");
const sketch = @import("../sketch.zig");
const coords = @import("../layout.zig");
const fan = @import("fan.zig");
const provenance = @import("fan_provenance.zig");

const testing = std.testing;

fn styledEdge(id: u32, from: u32, to: u32, kind: sg.EdgeKind, from_arrow: sg.ArrowEnd, to_arrow: sg.ArrowEnd, label: ?[]const u8) sg.Edge {
    return .{ .id = id, .from = from, .to = to, .kind = kind, .arrow_from = from_arrow, .arrow_to = to_arrow, .label = label };
}

fn graph(direction: sg.Direction, nodes: []const sg.Node, edges: []const sg.Edge, clusters: []const sg.Cluster) sg.SemGraph {
    return .{ .direction = direction, .nodes = nodes, .edges = edges, .clusters = clusters, .classes = &.{}, .arena = null };
}

fn expectAllValid(claims: []const rail_star.RailClaim) !void {
    for (claims) |claim| try testing.expect(rail_star.check(claim).isValid());
}

fn hasMember(claim: rail_star.RailClaim, id: ledger.EdgeId) bool {
    for (claim.members) |member| if (member.edge == id) return true;
    return false;
}

test "fan provenance: realized fan-in Rail claims the pivot; feasible labeled fan-in shares and claims too" {
    defer @import("../../kit_test.zig").reset();
    const nodes = [_]sg.Node{ kit.mkNodeIn(0, "A", null), kit.mkNodeIn(1, "B", null), kit.mkNodeIn(2, "T", null) };
    const edges = [_]sg.Edge{ kit.mkEdge(20, 0, 2), kit.mkEdge(21, 1, 2) };
    const groups = [_]ledger.CandidateBundle{.{ .id = 0, .direction = .in, .pivot = 2, .members = &.{ 20, 21 } }};
    const memberships = [_]ledger.BundleMembership{
        .{ .edge = 20, .source_group = null, .target_group = 0 },
        .{ .edge = 21, .source_group = null, .target_group = 0 },
    };
    const permits: ledger.BundlePermits = .{ .policy = .joined, .groups = &groups, .memberships = &memberships };

    const rail = try coords.layout(kit.arena(), graph(.TD, &nodes, &edges, &.{}), .{ .bundle_permits = &permits });
    try testing.expectEqual(@as(usize, 1), rail.rails.len);
    try testing.expectEqual(sketch.EdgeRole.fan_in_dropper, rail.rails[0].role);
    try testing.expectEqual(@as(usize, 1), rail.sharing.claims.len);
    try testing.expectEqual(rail_star.RailPolarity.in, rail.sharing.claims[0].polarity);
    try testing.expectEqual(@as(?ledger.NodeId, 2), rail_star.check(rail.sharing.claims[0]).derived_pivot);
    try expectAllValid(rail.sharing.claims);

    const clustered_nodes = [_]sg.Node{ kit.mkNodeIn(0, "A", null), kit.mkNodeIn(1, "B", null), kit.mkNodeIn(2, "T", 7) };
    const clustered_edges = [_]sg.Edge{
        styledEdge(20, 0, 2, .solid, .none, .filled, "left"),
        styledEdge(21, 1, 2, .solid, .none, .filled, "right"),
    };
    const clusters = [_]sg.Cluster{.{ .id = 7, .raw_id = "G", .label = "G", .parent = null, .members = &.{2}, .sub_clusters = &.{} }};
    const peer = try coords.layout(kit.arena(), graph(.TD, &clustered_nodes, &clustered_edges, &clusters), .{});
    try testing.expectEqual(@as(usize, 0), peer.rails.len);
    try testing.expectEqual(@as(usize, 2), peer.edges.len);
    try testing.expectEqual(@as(usize, 1), peer.sharing.claims.len);
    try testing.expectEqual(rail_star.RailPolarity.in, peer.sharing.claims[0].polarity);
    try expectAllValid(peer.sharing.claims);
}

test "fan provenance: forced peer drawing, wrapping, and arrow-style partition" {
    defer @import("../../kit_test.zig").reset();
    const forced_nodes = [_]sg.Node{ kit.mkNodeIn(0, "P", null), kit.mkNodeIn(1, "A", null), kit.mkNodeIn(2, "B", null) };
    const forced_edges = [_]sg.Edge{
        styledEdge(0, 0, 1, .solid, .filled, .none, null),
        styledEdge(1, 0, 2, .solid, .filled, .none, null),
    };
    const forced = try coords.layout(kit.arena(), graph(.TD, &forced_nodes, &forced_edges, &.{}), .{});
    try testing.expectEqual(@as(usize, 0), forced.rails.len);
    try testing.expectEqual(@as(usize, 1), forced.sharing.claims.len);
    try testing.expectEqual(sketch.ArrowKind.filled, forced.sharing.claims[0].members[0].arrows[0]);
    try expectAllValid(forced.sharing.claims);

    const wide_nodes = [_]sg.Node{
        kit.mkNodeIn(0, "Pivot", null),  kit.mkNodeIn(1, "Peer-A", null), kit.mkNodeIn(2, "Peer-B", null), kit.mkNodeIn(3, "Peer-C", null),
        kit.mkNodeIn(4, "Peer-D", null), kit.mkNodeIn(5, "Peer-E", null), kit.mkNodeIn(6, "Peer-F", null),
    };
    const wide_edges = [_]sg.Edge{ kit.mkEdge(30, 0, 1), kit.mkEdge(31, 0, 2), kit.mkEdge(32, 0, 3), kit.mkEdge(33, 0, 4), kit.mkEdge(34, 0, 5), kit.mkEdge(35, 0, 6) };
    const wide = try coords.layout(kit.arena(), graph(.TD, &wide_nodes, &wide_edges, &.{}), .{ .max_width = 18 });
    try testing.expectEqual(@as(usize, 0), wide.rails.len);
    try testing.expectEqual(@as(usize, 6), wide.edges.len);
    try testing.expectEqual(@as(usize, 1), wide.sharing.claims.len);
    try testing.expectEqual(@as(usize, 6), wide.sharing.claims[0].members.len);
    try expectAllValid(wide.sharing.claims);

    const mixed_nodes = [_]sg.Node{
        kit.mkNodeIn(0, "P", null), kit.mkNodeIn(1, "A", null), kit.mkNodeIn(2, "B", null),
        kit.mkNodeIn(3, "C", null), kit.mkNodeIn(4, "D", null), kit.mkNodeIn(5, "E", null),
    };
    const mixed_edges = [_]sg.Edge{
        kit.mkEdge(40, 0, 1),
        kit.mkEdge(41, 0, 2),
        styledEdge(42, 0, 3, .solid, .filled, .filled, null),
        styledEdge(43, 0, 4, .solid, .filled, .filled, null),
        styledEdge(44, 0, 5, .dotted, .none, .filled, null),
    };
    const mixed = try coords.layout(kit.arena(), graph(.TD, &mixed_nodes, &mixed_edges, &.{}), .{});
    try testing.expectEqual(@as(usize, 0), mixed.rails.len);
    try testing.expectEqual(@as(usize, 1), mixed.sharing.claims.len);
    try testing.expectEqual(@as(usize, 2), mixed.sharing.claims[0].members.len);
    try testing.expect(hasMember(mixed.sharing.claims[0], 40));
    try testing.expect(hasMember(mixed.sharing.claims[0], 41));
    for (mixed.sharing.claims) |claim| {
        try testing.expect(!hasMember(claim, 42));
        try testing.expect(!hasMember(claim, 43));
        try testing.expect(!hasMember(claim, 44));
    }
    for ([3]ledger.EdgeId{ 42, 43, 44 }) |id| {
        var private = false;
        for (mixed.edges) |path| {
            if (path.id == id) private = true;
        }
        try testing.expect(private);
    }
    try expectAllValid(mixed.sharing.claims);
}

test "fan provenance: stable sequential local ids and BT mirrored sites" {
    defer @import("../../kit_test.zig").reset();
    const nodes = [_]sg.Node{
        kit.mkNodeIn(0, "P", null), kit.mkNodeIn(1, "A", null), kit.mkNodeIn(2, "B", null), kit.mkNodeIn(3, "C", null), kit.mkNodeIn(4, "T", null),
    };
    const edges = [_]sg.Edge{
        kit.mkEdge(0, 0, 1), kit.mkEdge(1, 0, 2), kit.mkEdge(2, 0, 3),
        kit.mkEdge(3, 1, 4), kit.mkEdge(4, 2, 4), kit.mkEdge(5, 3, 4),
    };
    const s = try coords.layout(kit.arena(), graph(.TD, &nodes, &edges, &.{}), .{});
    try testing.expectEqual(@as(usize, 2), s.sharing.claims.len);
    try testing.expectEqual(@as(rail_star.RailClaimId, 1), s.sharing.claims[0].id);
    try testing.expectEqual(@as(rail_star.RailClaimId, 2), s.sharing.claims[1].id);
    try expectAllValid(s.sharing.claims);
    const out_claim = s.sharing.claims[0];
    try testing.expectEqual(rail_star.RailPolarity.out, out_claim.polarity);
    try testing.expectEqual(@as(?ledger.NodeId, 0), rail_star.check(out_claim).derived_pivot);
    try testing.expectEqual(@as(usize, 3), out_claim.members.len);

    const bt_nodes = [_]sg.Node{ kit.mkNodeIn(0, "P", null), kit.mkNodeIn(1, "A", null), kit.mkNodeIn(2, "B", null) };
    const bt_edges = [_]sg.Edge{ kit.mkEdge(10, 0, 1), kit.mkEdge(11, 0, 2) };
    const bt = try coords.layout(kit.arena(), graph(.BT, &bt_nodes, &bt_edges, &.{}), .{});
    try testing.expectEqual(@as(usize, 1), bt.sharing.claims.len);
    try testing.expectEqual(rail_star.RailPolarity.out, bt.sharing.claims[0].polarity);
    try testing.expectEqual(sketch.Dir4.north, rail_star.check(bt.sharing.claims[0]).derived_pi.?.side);
    for (bt.sharing.claims[0].members) |member| try testing.expectEqual(sketch.Dir4.south, member.sites[1].?.side);
    try expectAllValid(bt.sharing.claims);
}

test "fan provenance: missing artifact stays unresolved and a private singleton is omitted" {
    defer @import("../../kit_test.zig").reset();
    const nodes = [_]sg.Node{ kit.mkNodeIn(0, "P", null), kit.mkNodeIn(1, "A", null), kit.mkNodeIn(2, "B", null), kit.mkNodeIn(3, "C", null) };
    const edges = [_]sg.Edge{ kit.mkEdge(0, 0, 1), kit.mkEdge(1, 0, 2), kit.mkEdge(2, 0, 3) };
    const placements = [_]sketch.NodePlacement{
        .{ .id = 0, .rect = .{ .x = 4, .y = 0, .w = 5, .h = 3 }, .shape = .rect, .lines = &.{}, .cluster_id = null },
        .{ .id = 1, .rect = .{ .x = 0, .y = 6, .w = 5, .h = 3 }, .shape = .rect, .lines = &.{}, .cluster_id = null },
        .{ .id = 2, .rect = .{ .x = 8, .y = 6, .w = 5, .h = 3 }, .shape = .rect, .lines = &.{}, .cluster_id = null },
        .{ .id = 3, .rect = .{ .x = 16, .y = 6, .w = 5, .h = 3 }, .shape = .rect, .lines = &.{}, .cluster_id = null },
    };
    const line = [_]sketch.Point{ .{ .x = 6, .y = 2 }, .{ .x = 2, .y = 6 } };
    const paths = [_]sketch.EdgePath{.{ .id = 0, .from = 0, .to = 1, .polyline = &line, .port_from = .{ .node = 0, .side = .south, .offset = 2 }, .port_to = .{ .node = 1, .side = .north, .offset = 2 }, .arrow_from = .none, .arrow_to = .filled, .label = null, .kind = .solid }};
    var peers = [_]fan.FanEdge{
        .{ .edge_id = 0, .peer_idx = 1, .role = .leftmost },
        .{ .edge_id = 1, .peer_idx = 2, .role = .rightmost },
        .{ .edge_id = 2, .peer_idx = 3, .role = .rightmost, .lane = 1 },
    };
    const fans = [_]fan.Fan{.{ .direction = .out, .pivot = 0, .pivot_idx = 0, .source_layer = 0, .peers = &peers }};
    const claims = try provenance.build(kit.arena(), graph(.TD, &nodes, &edges, &.{}), &placements, &fans, .{}, &paths, &.{});
    try testing.expectEqual(@as(usize, 1), claims.len);
    try testing.expectEqual(@as(usize, 2), claims[0].members.len);
    try testing.expect(!hasMember(claims[0], 2));
    const checked = rail_star.check(claims[0]);
    try testing.expectEqual(@as(u32, 1), checked.derived_unresolved_members);
    try testing.expect(checked.record.unresolved);
}

test "fan provenance: duplicate leaf is private on flat and clustered peer paths" {
    defer @import("../../kit_test.zig").reset();
    const plain_nodes = [_]sg.Node{ kit.mkNodeIn(0, "P", null), kit.mkNodeIn(1, "A", null), kit.mkNodeIn(2, "B", null) };
    const edges = [_]sg.Edge{
        styledEdge(10, 0, 1, .solid, .none, .filled, null),
        styledEdge(11, 0, 1, .solid, .none, .circle, "private"),
        styledEdge(12, 0, 2, .solid, .none, .filled, null),
    };
    const cluster = [_]sg.Cluster{.{ .id = 7, .raw_id = "G", .label = "G", .parent = null, .members = &.{2}, .sub_clusters = &.{} }};
    const clustered_nodes = [_]sg.Node{ kit.mkNodeIn(0, "P", null), kit.mkNodeIn(1, "A", null), kit.mkNodeIn(2, "B", 7) };
    inline for (.{ graph(.TD, &plain_nodes, &edges, &.{}), graph(.TD, &clustered_nodes, &edges, &cluster) }) |g| {
        const s = try coords.layout(kit.arena(), g, .{});
        try testing.expectEqual(@as(usize, 0), s.rails.len);
        try testing.expectEqual(@as(usize, 3), s.edges.len);
        try testing.expectEqual(@as(usize, 1), s.sharing.claims.len);
        try testing.expectEqual(@as(usize, 2), s.sharing.claims[0].members.len);
        try testing.expect(hasMember(s.sharing.claims[0], 10));
        try testing.expect(hasMember(s.sharing.claims[0], 12));
        try testing.expect(!hasMember(s.sharing.claims[0], 11));
        try testing.expect(rail_star.check(s.sharing.claims[0]).isValid());
        var private: ?sketch.EdgePath = null;
        for (s.edges) |path| if (path.id == 11) {
            private = path;
        };
        try testing.expectEqualStrings("private", private.?.label.?);
        try testing.expectEqual(sketch.ArrowKind.circle, private.?.arrow_to);
        var retained: ?sketch.EdgePath = null;
        for (s.edges) |path| if (path.id == 10) {
            retained = path;
        };
        try testing.expect(private.?.port_from.offset != retained.?.port_from.offset);
        try testing.expect(private.?.port_to.offset != retained.?.port_to.offset);
        try testing.expectEqual(sketch.EdgeRole.fan_out_dropper, private.?.role);
    }
}

test "fan provenance: several clustered private members receive unique ports" {
    defer @import("../../kit_test.zig").reset();
    const nodes = [_]sg.Node{ kit.mkNodeIn(0, "P", null), kit.mkNodeIn(1, "A", null), kit.mkNodeIn(2, "B", 7) };
    const edges = [_]sg.Edge{
        styledEdge(10, 0, 1, .solid, .none, .filled, null),
        styledEdge(11, 0, 1, .solid, .none, .filled, "x"),
        styledEdge(12, 0, 1, .solid, .none, .filled, "y"),
        styledEdge(13, 0, 2, .solid, .none, .filled, null),
    };
    const clusters = [_]sg.Cluster{.{ .id = 7, .raw_id = "G", .label = "G", .parent = null, .members = &.{2}, .sub_clusters = &.{} }};
    const a = kit.arena();
    const s = try coords.layout(a, graph(.TD, &nodes, &edges, &clusters), .{});
    var source_offsets: [4]u32 = undefined;
    var target_offsets: [3]u32 = undefined;
    for (s.edges) |path| {
        source_offsets[path.id - 10] = path.port_from.offset;
        if (path.id <= 12) target_offsets[path.id - 10] = path.port_to.offset;
    }
    try testing.expectEqual(source_offsets[0], source_offsets[3]);
    try testing.expect(source_offsets[1] != source_offsets[0]);
    try testing.expect(source_offsets[2] != source_offsets[0]);
    try testing.expect(source_offsets[1] != source_offsets[2]);
    for (target_offsets, 0..) |offset, i| for (target_offsets[0..i]) |prior| try testing.expect(offset != prior);
}

test "labeled fan-in with feasible on-run bands realizes ONE rail: every tap on one crossbar row, each tap carrying its label" {
    defer @import("../../kit_test.zig").reset();
    const nodes = [_]sg.Node{
        kit.mkNodeIn(0, "Web Tier", null),
        kit.mkNodeIn(1, "API Tier", null),
        kit.mkNodeIn(2, "Worker Pool", null),
        kit.mkNodeIn(3, "Collector", null),
    };
    const edges = [_]sg.Edge{
        styledEdge(20, 0, 3, .solid, .none, .filled, "http"),
        styledEdge(21, 1, 3, .solid, .none, .filled, "grpc"),
        styledEdge(22, 2, 3, .solid, .none, .filled, "batch"),
    };
    const groups = [_]ledger.CandidateBundle{.{ .id = 0, .direction = .in, .pivot = 3, .members = &.{ 20, 21, 22 } }};
    const memberships = [_]ledger.BundleMembership{
        .{ .edge = 20, .source_group = null, .target_group = 0 },
        .{ .edge = 21, .source_group = null, .target_group = 0 },
        .{ .edge = 22, .source_group = null, .target_group = 0 },
    };
    const permits: ledger.BundlePermits = .{ .policy = .joined, .groups = &groups, .memberships = &memberships };
    const a = kit.arena();
    const s = try coords.layout(a, graph(.TD, &nodes, &edges, &.{}), .{ .bundle_permits = &permits });
    try testing.expectEqual(@as(usize, 1), s.rails.len);
    const rail = s.rails[0];
    try testing.expectEqual(sketch.EdgeRole.fan_in_dropper, rail.role);
    try testing.expectEqual(@as(usize, 3), rail.taps.len);
    for (rail.taps) |tap| {
        try testing.expectEqual(rail.crossbar[0].y, tap.at.y);
        try testing.expect(tap.label != null);
    }
    try testing.expectEqual(@as(usize, 0), s.edges.len);
}
