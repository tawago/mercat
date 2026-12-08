const std = @import("std");
const kit = @import("../../kit_test.zig");
const sg = @import("../sem_graph.zig");
const sketch = @import("../sketch.zig");
const coords = @import("../layout.zig");
const fan_rail = @import("fan_rail.zig");

const testing = std.testing;

fn findById2(nodes: []const sketch.NodePlacement, id: sketch.NodeId) sketch.NodePlacement {
    for (nodes) |n| if (n.id == id) return n;
    @panic("missing node");
}

fn deinitSketch2(s: *sketch.Sketch, allocator: std.mem.Allocator) void {
    _ = s;
    _ = allocator;
}

test "rail taps stay in sync with their target node's post-shift position" {
    const nodes = [_]sg.Node{ kit.mkNode(0, "P"), kit.mkNode(1, "C1"), kit.mkNode(2, "C2") };
    const edges = [_]sg.Edge{
        kit.mkEdge(0, 0, 1),
        kit.mkEdge(1, 0, 2),
        kit.mkEdge(2, 0, 0),
    };
    const g = kit.mkGraph(.TD, &nodes, &edges);

    var s = try coords.layout(kit.arena(), g, .{});
    defer deinitSketch2(&s, kit.arena());

    const p = findById2(s.nodes, 0);
    try testing.expect(p.rect.y > 0);

    try testing.expectEqual(@as(usize, 1), s.rails.len);
    const rail = s.rails[0];
    try testing.expectEqual(@as(usize, 2), rail.taps.len);

    for (rail.taps) |tap| {
        const child = findById2(s.nodes, tap.node);
        const want_x = child.rect.x + @as(i32, @intCast(child.rect.w / 2));
        try testing.expectEqual(want_x, tap.landing.x);
        try testing.expectEqual(child.rect.y, tap.landing.y);
    }
}

test "fan_rail.blocked rejects a built rail whose tap drop touches a foreign node's box" {
    const p = sketch.NodePlacement{ .id = 0, .rect = .{ .x = 20, .y = 0, .w = 10, .h = 3 }, .shape = .rect, .lines = &.{}, .cluster_id = null };
    const q = sketch.NodePlacement{ .id = 1, .rect = .{ .x = 30, .y = 12, .w = 10, .h = 3 }, .shape = .rect, .lines = &.{}, .cluster_id = null };
    const other = sketch.NodePlacement{ .id = 2, .rect = .{ .x = 60, .y = 12, .w = 10, .h = 3 }, .shape = .rect, .lines = &.{}, .cluster_id = null };
    const foreign = sketch.NodePlacement{ .id = 3, .rect = .{ .x = 33, .y = 11, .w = 4, .h = 1 }, .shape = .rect, .lines = &.{}, .cluster_id = null };
    const placements = [_]sketch.NodePlacement{ p, q, other, foreign };

    const e_pq = sg.Edge{ .id = 0, .from = 0, .to = 1, .kind = .solid, .arrow_from = .none, .arrow_to = .filled, .label = null };
    const e_po = sg.Edge{ .id = 1, .from = 0, .to = 2, .kind = .solid, .arrow_from = .none, .arrow_to = .filled, .label = null };

    var peers = [_]fan_rail.Peer{
        fan_rail.nearPeer(e_pq, q, null, .out),
        fan_rail.nearPeer(e_po, other, null, .out),
    };
    const resolved = fan_rail.Resolved{ .pivot = p, .peers = &peers };

    const built = try fan_rail.build(kit.arena(), resolved, 0);

    try testing.expect(fan_rail.blocked(built, p.id, &placements));

    const clean_placements = [_]sketch.NodePlacement{ p, q, other };
    try testing.expect(!fan_rail.blocked(built, p.id, &clean_placements));
}

test "formal base approach: rail lifts one row when the gap admits it, holds at a gap of 2" {
    const a = kit.arena();

    {
        const pivot = kit.mkPlacement(0, .{ .x = 20, .y = 0, .w = 10, .h = 3 });
        const q = kit.mkPlacement(1, .{ .x = 10, .y = 6, .w = 6, .h = 3 });
        const r = kit.mkPlacement(2, .{ .x = 30, .y = 6, .w = 6, .h = 3 });
        var peers = [_]fan_rail.Peer{
            fan_rail.nearPeer(kit.mkEdge(0, 0, 1), q, null, .out),
            fan_rail.nearPeer(kit.mkEdge(1, 0, 2), r, null, .out),
        };
        const resolved = fan_rail.Resolved{ .pivot = pivot, .direction = .out, .peers = &peers };
        const built = try fan_rail.build(a, resolved, 0);
        try testing.expectEqual(@as(i32, 3), built.rail.crossbar[0].y);
        for (built.taps) |tap| {
            try testing.expect(built.rail.crossbar[0].y <= tap.landing.y - 3);
        }
        try testing.expect(built.rail.crossbar[0].y > pivot.rect.bottom() - 1);
    }

    {
        const pivot = kit.mkPlacement(0, .{ .x = 20, .y = 0, .w = 10, .h = 3 });
        const q = kit.mkPlacement(1, .{ .x = 10, .y = 5, .w = 6, .h = 3 });
        const r = kit.mkPlacement(2, .{ .x = 30, .y = 5, .w = 6, .h = 3 });
        var peers = [_]fan_rail.Peer{
            fan_rail.nearPeer(kit.mkEdge(0, 0, 1), q, null, .out),
            fan_rail.nearPeer(kit.mkEdge(1, 0, 2), r, null, .out),
        };
        const resolved = fan_rail.Resolved{ .pivot = pivot, .direction = .out, .peers = &peers };
        const built = try fan_rail.build(a, resolved, 0);
        try testing.expectEqual(@as(i32, 3), built.rail.crossbar[0].y);
        try testing.expect(built.rail.crossbar[0].y > pivot.rect.bottom() - 1);
    }

    {
        const pivot = kit.mkPlacement(0, .{ .x = 20, .y = 0, .w = 10, .h = 3 });
        const q = kit.mkPlacement(1, .{ .x = 10, .y = 4, .w = 6, .h = 3 });
        const r = kit.mkPlacement(2, .{ .x = 30, .y = 4, .w = 6, .h = 3 });
        var peers = [_]fan_rail.Peer{
            fan_rail.nearPeer(kit.mkEdge(0, 0, 1), q, null, .out),
            fan_rail.nearPeer(kit.mkEdge(1, 0, 2), r, null, .out),
        };
        const resolved = fan_rail.Resolved{ .pivot = pivot, .direction = .out, .peers = &peers };
        const built = try fan_rail.build(a, resolved, 0);
        try testing.expectEqual(@as(i32, 2), built.rail.crossbar[0].y);
    }

    {
        const sink = kit.mkPlacement(0, .{ .x = 20, .y = 10, .w = 10, .h = 3 });
        const s1 = kit.mkPlacement(1, .{ .x = 10, .y = 0, .w = 6, .h = 3 });
        const s2 = kit.mkPlacement(2, .{ .x = 30, .y = 0, .w = 6, .h = 3 });
        var peers = [_]fan_rail.Peer{
            fan_rail.nearPeer(kit.mkEdge(0, 1, 0), s1, null, .out),
            fan_rail.nearPeer(kit.mkEdge(1, 2, 0), s2, null, .out),
        };
        const resolved = fan_rail.Resolved{ .pivot = sink, .direction = .in, .peers = &peers };
        const built = try fan_rail.build(a, resolved, 0);
        try testing.expectEqual(@as(i32, 7), built.rail.crossbar[0].y);
        try testing.expect(built.rail.crossbar[0].y <= sink.rect.y - 3);
        try testing.expect(built.rail.crossbar[0].y < sink.rect.y);
        for (peers) |pr| try testing.expect(built.rail.crossbar[0].y > pr.placement.rect.bottom() - 1);
    }

    {
        const sink = kit.mkPlacement(0, .{ .x = 20, .y = 5, .w = 10, .h = 3 });
        const s1 = kit.mkPlacement(1, .{ .x = 10, .y = 0, .w = 6, .h = 3 });
        const s2 = kit.mkPlacement(2, .{ .x = 30, .y = 0, .w = 6, .h = 3 });
        var peers = [_]fan_rail.Peer{
            fan_rail.nearPeer(kit.mkEdge(0, 1, 0), s1, null, .in),
            fan_rail.nearPeer(kit.mkEdge(1, 2, 0), s2, null, .out),
        };
        const resolved = fan_rail.Resolved{ .pivot = sink, .direction = .in, .peers = &peers };
        const built = try fan_rail.build(a, resolved, 0);
        try testing.expectEqual(@as(i32, 3), built.rail.crossbar[0].y);
        for (peers) |pr| try testing.expect(built.rail.crossbar[0].y > pr.placement.rect.bottom() - 1);
    }
}

test "labeled fan-OUT rail lifts the crossbar for a 4-cell dropper when the gap admits it" {
    const a = kit.arena();

    var lbl_edge_a = kit.mkEdge(0, 0, 1);
    lbl_edge_a.label = "yes";
    var lbl_edge_b = kit.mkEdge(1, 0, 2);
    lbl_edge_b.label = "no";

    {
        const pivot = kit.mkPlacement(0, .{ .x = 20, .y = 0, .w = 10, .h = 3 });
        const q = kit.mkPlacement(1, .{ .x = 10, .y = 8, .w = 6, .h = 3 });
        const r = kit.mkPlacement(2, .{ .x = 30, .y = 8, .w = 6, .h = 3 });
        var peers = [_]fan_rail.Peer{
            fan_rail.nearPeer(lbl_edge_a, q, null, .out),
            fan_rail.nearPeer(lbl_edge_b, r, null, .out),
        };
        const resolved = fan_rail.Resolved{ .pivot = pivot, .direction = .out, .peers = &peers };
        const built = try fan_rail.build(a, resolved, 0);
        try testing.expectEqual(@as(i32, 3), built.rail.crossbar[0].y);
        for (built.taps) |tap| {
            try testing.expectEqual(@as(i32, 4), tap.landing.y - tap.at.y - 1);
        }
    }

    {
        const pivot = kit.mkPlacement(0, .{ .x = 20, .y = 0, .w = 10, .h = 3 });
        const q = kit.mkPlacement(1, .{ .x = 10, .y = 6, .w = 6, .h = 3 });
        const r = kit.mkPlacement(2, .{ .x = 30, .y = 6, .w = 6, .h = 3 });
        var peers = [_]fan_rail.Peer{
            fan_rail.nearPeer(lbl_edge_a, q, null, .out),
            fan_rail.nearPeer(lbl_edge_b, r, null, .out),
        };
        const resolved = fan_rail.Resolved{ .pivot = pivot, .direction = .out, .peers = &peers };
        const built = try fan_rail.build(a, resolved, 0);
        try testing.expectEqual(@as(i32, 3), built.rail.crossbar[0].y);
    }
}

test "a fan whose peers were lifted onto separate lanes builds no rail" {
    const a = kit.arena();

    const nodes = [_]sg.Node{ kit.mkNode(0, "Z"), kit.mkNode(1, "A"), kit.mkNode(2, "B") };
    var edges = [_]sg.Edge{ kit.mkEdge(10, 0, 1), kit.mkEdge(11, 0, 2) };
    for (&edges) |*e| e.arrow_to = .none;
    const graph= kit.mkGraph(.TD, &nodes, &edges);
    const placements = [_]sketch.NodePlacement{
        .{ .id = 0, .rect = .{ .x = 6, .y = 0, .w = 5, .h = 3 }, .shape = .rect, .lines = &.{}, .cluster_id = null },
        .{ .id = 1, .rect = .{ .x = 0, .y = 8, .w = 5, .h = 3 }, .shape = .rect, .lines = &.{}, .cluster_id = null },
        .{ .id = 2, .rect = .{ .x = 12, .y = 8, .w = 5, .h = 3 }, .shape = .rect, .lines = &.{}, .cluster_id = null },
    };
    const allocated = try @import("port_plan.zig").midpoint(a, graph, &placements);

    var peers = [_]@import("fan.zig").FanEdge{
        .{ .edge_id = 10, .peer_idx = 1, .role = .leftmost },
        .{ .edge_id = 11, .peer_idx = 2, .role = .rightmost },
    };
    const shared: @import("fan.zig").Fan = .{ .direction = .out, .pivot_idx = 0, .source_layer = 0, .peers = &peers };
    const geom = [_]@import("routing.zig").NodeGeom{
        .{ .x = 6, .y = 0, .w = 5, .h = 3, .layer = 0 },
        .{ .x = 0, .y = 8, .w = 5, .h = 3, .layer = 1 },
        .{ .x = 12, .y = 8, .w = 5, .h = 3, .layer = 1 },
    };
    try testing.expect((try fan_rail.resolve(a, .TD, shared, graph, &placements, &geom, .{}, allocated)) != null);

    peers[1].lane = 1;
    try testing.expectEqual(@as(?fan_rail.Resolved, null), try fan_rail.resolve(a, .TD, shared, graph, &placements, &geom, .{}, allocated));
}

test "a long member gets a one-cell drop whose tap continues" {
    const a = kit.arena();
    const pivot = kit.mkPlacement(0, .{ .x = 20, .y = 0, .w = 10, .h = 3 });
    const near = kit.mkPlacement(1, .{ .x = 10, .y = 6, .w = 6, .h = 3 });
    const far = kit.mkPlacement(2, .{ .x = 30, .y = 14, .w = 6, .h = 3 });
    var peers = [_]fan_rail.Peer{
        fan_rail.nearPeer(kit.mkEdge(0, 0, 1), near, null, .out),
        fan_rail.nearPeer(kit.mkEdge(1, 0, 2), far, null, .out),
    };
    peers[1].long = true;
    peers[1].column = 33;
    peers[1].line = 6;
    const resolved = fan_rail.Resolved{ .pivot = pivot, .direction = .out, .peers = &peers };
    const built = try fan_rail.build(a, resolved, 0);
    try testing.expectEqual(@as(i32, 3), built.rail.crossbar[0].y);
    try testing.expect(!built.taps[0].continues);
    try testing.expectEqual(@as(i32, 6), built.taps[0].landing.y);
    try testing.expect(built.taps[1].continues);
    try testing.expectEqual(@as(i32, 33), built.taps[1].at.x);
    try testing.expectEqual(@as(i32, 4), built.taps[1].landing.y);
    try testing.expectEqual(@as(sketch.NodeId, 2), built.taps[1].node);
    try testing.expectEqual(@as(i32, 33), built.rail.crossbar[1].x);
}

test "a long member's tap column slides off an intermediate box" {
    const pivot = kit.mkPlacement(0, .{ .x = 15, .y = 20, .w = 20, .h = 3 });
    const between = kit.mkPlacement(1, .{ .x = 20, .y = 10, .w = 10, .h = 3 });
    const leaf = kit.mkPlacement(2, .{ .x = 22, .y = 0, .w = 6, .h = 3 });
    const placements = [_]sketch.NodePlacement{ pivot, between, leaf };
    const slid = fan_rail.longColumn(25, .in, pivot, leaf, &placements);
    try testing.expect(slid == 19 or slid == 30);
    try testing.expectEqual(@as(i32, 32), fan_rail.longColumn(32, .in, pivot, leaf, &placements));
    const pivot_top = kit.mkPlacement(0, .{ .x = 15, .y = 0, .w = 20, .h = 3 });
    const leaf_bottom = kit.mkPlacement(2, .{ .x = 22, .y = 20, .w = 6, .h = 3 });
    const out_placements = [_]sketch.NodePlacement{ pivot_top, between, leaf_bottom };
    const slid_out = fan_rail.longColumn(25, .out, pivot_top, leaf_bottom, &out_placements);
    try testing.expect(slid_out == 19 or slid_out == 30);
}

test "a fan rail keeps plain cells at its decorations only where the Graph states the plain-base rule and the plain member base" {
    const a = kit.arena();

    const nodes = [_]sg.Node{ kit.mkNode(0, "Z"), kit.mkNode(1, "A"), kit.mkNode(2, "B") };
    var edges = [_]sg.Edge{ kit.mkEdge(10, 0, 1), kit.mkEdge(11, 0, 2) };
    for (&edges) |*e| e.arrow_from = .filled;
    var graph: sg.SemGraph = .{ .direction = .TD, .nodes = &nodes, .edges = &edges, .clusters = &.{}, .classes = &.{}, .arena = null };
    const placements = [_]sketch.NodePlacement{
        .{ .id = 0, .rect = .{ .x = 6, .y = 0, .w = 5, .h = 3 }, .shape = .rect, .lines = &.{}, .cluster_id = null },
        .{ .id = 1, .rect = .{ .x = 0, .y = 8, .w = 5, .h = 3 }, .shape = .rect, .lines = &.{}, .cluster_id = null },
        .{ .id = 2, .rect = .{ .x = 12, .y = 8, .w = 5, .h = 3 }, .shape = .rect, .lines = &.{}, .cluster_id = null },
    };
    const allocated = try @import("port_plan.zig").midpoint(a, graph, &placements);
    var peers = [_]@import("fan.zig").FanEdge{
        .{ .edge_id = 10, .peer_idx = 1, .role = .leftmost },
        .{ .edge_id = 11, .peer_idx = 2, .role = .rightmost },
    };
    const fan: @import("fan.zig").Fan = .{ .direction = .out, .pivot_idx = 0, .source_layer = 0, .peers = &peers };
    const geom = [_]@import("routing.zig").NodeGeom{
        .{ .x = 6, .y = 0, .w = 5, .h = 3, .layer = 0 },
        .{ .x = 0, .y = 8, .w = 5, .h = 3, .layer = 1 },
        .{ .x = 12, .y = 8, .w = 5, .h = 3, .layer = 1 },
    };
    const bundles: @import("../base/ledger.zig").RealizedBundles = .{
        .selected_bundles = &.{.{ .id = 0, .candidate_bundle = 0, .members = &.{ 10, 11 } }},
        .memberships = &.{
            .{ .edge = 10, .source = .{ .selected = 0 }, .target = null },
            .{ .edge = 11, .source = .{ .selected = 0 }, .target = null },
        },
    };
    const flow = (try fan_rail.resolve(a, .TD, fan, graph, &placements, &geom, bundles, allocated)).?;
    try testing.expect(!flow.plain_base);
    try testing.expect(!flow.plain_leaves);

    graph.plain_base = true;
    graph.plain_member_base = true;
    const ruled = (try fan_rail.resolve(a, .TD, fan, graph, &placements, &geom, bundles, allocated)).?;
    try testing.expect(ruled.plain_base);
    try testing.expect(ruled.plain_leaves);
}
