const std = @import("std");
const kit = @import("../../kit_test.zig");
const lk = @import("kit_test.zig");
const pb = @import("../base/ledger.zig");
const sg = @import("../sem_graph.zig");
const coords = @import("../layout.zig");
const permits = @import("../ledger/permits.zig");
const ports = @import("ports.zig");
const port_plan = @import("port_plan.zig");
const validate = @import("validate.zig");

const eq = lk.eq;
const expect = lk.expect;

fn unselected(group: u32) pb.MembershipDisposition {
    return .{ .independent = .{ .candidate_bundle = group, .reason = .not_selected } };
}

test "an unrealized mixed-kind 1x3 fan gets three pitch-2 ports; a lone edge keeps the face midpoints" {
    defer @import("../../kit_test.zig").reset();
    const a = lk.arena();
    const graph = try kit.graph("graph TD\nS-->A\nS-.->B\nS==>C");
    const bundles: pb.RealizedBundles = .{ .memberships = &.{ .{ .edge = 0, .source = unselected(0), .target = null }, .{ .edge = 1, .source = unselected(0), .target = null }, .{ .edge = 2, .source = unselected(0), .target = null } } };
    const permit: pb.BundlePermits = .{ .policy = .joined, .groups = &.{.{ .id = 0, .direction = .out, .pivot = 0, .members = &.{ 0, 1, 2 } }}, .memberships = &.{ .{ .edge = 0, .source_group = 0, .target_group = null }, .{ .edge = 1, .source_group = 0, .target_group = null }, .{ .edge = 2, .source_group = 0, .target_group = null } } };
    const plan = try port_plan.allocate(a, graph, lk.boxes(&.{ .{ 10, 0, 7, 3 }, .{ 0, 7, 5, 3 }, .{ 10, 7, 5, 3 }, .{ 20, 7, 5, 3 } }), try ports.derive(a, graph, permit, bundles, .TD, &.{}, &.{}), bundles);
    try eq(.{ 1, 3, 5 }, .{ plan.forEdge(0).?.source.offset, plan.forEdge(1).?.source.offset, plan.forEdge(2).?.source.offset });
    const lone = (try port_plan.midpoint(a, try kit.graph("graph TD\nS-->T"), lk.boxes(&.{ .{ 0, 0, 7, 3 }, .{ 0, 7, 5, 3 } }))).forEdge(0).?;
    try eq(.{ 3, 2 }, .{ lone.source.offset, lone.target.offset });
}

test "a discharged edge claims no attachment" {
    defer @import("../../kit_test.zig").reset();
    const a = lk.arena();
    const graph = try kit.graph("graph TD\nS-->A\nS-->B\nA---B");
    const permit: pb.BundlePermits = .{ .policy = .joined, .groups = &.{ .{ .id = 0, .direction = .out, .pivot = 0, .members = &.{ 0, 1 } }, .{ .id = 1, .direction = .in, .pivot = 2, .members = &.{ 1, 2 } } }, .memberships = &.{ .{ .edge = 0, .source_group = 0, .target_group = null }, .{ .edge = 1, .source_group = 0, .target_group = 1 }, .{ .edge = 2, .source_group = null, .target_group = 1 } } };
    const memberships = [_]pb.RealizedEdgeMembership{ .{ .edge = 0, .source = unselected(0), .target = null }, .{ .edge = 1, .source = unselected(0), .target = unselected(1) }, .{ .edge = 2, .source = null, .target = unselected(1) } };
    const all = try ports.derive(a, graph, permit, .{ .memberships = &memberships }, .TD, &.{}, &.{});
    const kept = try ports.withoutDischarged(a, all, .{ .memberships = &memberships, .discharged = &.{2} });
    try expect(kept.len < all.len);
    for (kept) |item| try expect(item.attachment.edge.? != 2);
}

test "duplicate private claims receive stable distinct source and target slots" {
    defer @import("../../kit_test.zig").reset();
    const a = lk.arena();
    var offsets: [2][4]u32 = undefined;
    for ([2][2]u32{ .{ 9, 4 }, .{ 4, 9 } }, &offsets) |order, *got| {
        const g = kit.mkGraph(.TD, &.{ kit.mkNode(0, "S"), kit.mkNode(1, "A") }, &.{ kit.mkEdge(order[0], 0, 1), kit.mkEdge(order[1], 0, 1) });
        const bundles: pb.RealizedBundles = .{ .memberships = &.{ .{ .edge = 4, .source = unselected(0), .target = unselected(1) }, .{ .edge = 9, .source = unselected(0), .target = unselected(1) } } };
        const permit: pb.BundlePermits = .{ .policy = .joined, .groups = &.{ .{ .id = 0, .direction = .out, .pivot = 0, .members = &.{ 4, 9 } }, .{ .id = 1, .direction = .in, .pivot = 1, .members = &.{ 4, 9 } } }, .memberships = &.{ .{ .edge = 4, .source_group = 0, .target_group = 1 }, .{ .edge = 9, .source_group = 0, .target_group = 1 } } };
        const plan = try port_plan.allocate(a, g, lk.boxes(&.{ .{ 0, 0, 5, 3 }, .{ 0, 7, 5, 3 } }), try ports.derive(a, g, permit, bundles, .TD, &.{}, &.{}), bundles);
        got.* = .{ plan.forEdge(4).?.source.offset, plan.forEdge(9).?.source.offset, plan.forEdge(4).?.target.offset, plan.forEdge(9).?.target.offset };
        try expect(got[0] != got[1] and got[2] != got[3]);
    }
    try eq(offsets[0], offsets[1]);
}

test "two and three identical arrows get private ports and face growth; a ruled box keeps every port off its rule rows" {
    defer @import("../../kit_test.zig").reset();
    const a = lk.arena();
    for ([_][]const u8{ "graph TD\nS-->A\nS-->A", "graph TD\nS-->A\nS-->A\nS-->A" }, [_]u32{ 2, 3 }) |source, n| {
        const g = try kit.graph(source);
        const built = try permits.build(a, g, .joined);
        const s = try coords.layout(a, g, .{ .bundle_permits = &built.plan });
        try eq(n, s.edges.len);
        for (s.edges, 0..) |e, i| for (s.edges[0..i]) |prior| try expect(!e.port_from.eql(prior.port_from) and !e.port_to.eql(prior.port_to));
        for (s.nodes) |placed| try expect(placed.rect.w >= 2 * n + 1);
    }
    for ([_][]const u8{ "LR", "TB", "BT" }) |dir| {
        const g = try kit.classGraph(try std.fmt.allocPrint(a, "classDiagram\ndirection {s}\nclass A {{\n+x\n+y()\n}}\nA --> B\nA --> C\nA --> D\nD --> A\nA --> A", .{dir}));
        try eq(0, validate.portsOnRules(try coords.layout(a, g, .{})));
    }
}
