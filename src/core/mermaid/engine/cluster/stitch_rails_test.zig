const std = @import("std");
const sketch = @import("../sketch.zig");
const rail_star = @import("../base/rail_star.zig");
const split_mod = @import("split.zig");
const stitch_rails = @import("stitch_rails.zig");

const testing = std.testing;

fn member(edge: sketch.EdgeId, from: sketch.NodeId, to: sketch.NodeId, pivot_end: rail_star.Endpoint) rail_star.RailClaimMember {
    return .{
        .edge = edge,
        .endpoints = .{ from, to },
        .sites = .{
            .{ .node = from, .side = .south, .offset = 1 },
            .{ .node = to, .side = .north, .offset = 2 },
        },
        .arrows = .{ .none, .filled },
        .kind = .solid,
        .pivot_end = pivot_end,
    };
}

fn claim(id: rail_star.RailClaimId, polarity: rail_star.RailPolarity, members: []const rail_star.RailClaimMember) rail_star.RailClaim {
    return .{ .id = id, .polarity = polarity, .members = members };
}

fn path(id: sketch.EdgeId, from: sketch.NodeId, to: sketch.NodeId) sketch.EdgePath {
    return .{
        .id = id,
        .from = from,
        .to = to,
        .polyline = &.{},
        .port_from = .{ .node = from, .side = .south, .offset = 1 },
        .port_to = .{ .node = to, .side = .north, .offset = 2 },
        .arrow_from = .none,
        .arrow_to = .filled,
        .label = null,
        .kind = .solid,
    };
}

fn emptySketch() sketch.Sketch {
    return .{
        .bbox = .{ .x = 0, .y = 0, .w = 0, .h = 0 },
        .direction = .TD,
        .nodes = &.{},
        .clusters = &.{},
        .edges = &.{},
        .diagnostics = &.{},
        .budget = .{ .max_width = 80, .rung = 0 },
    };
}

fn emptySplit(supers: []const split_mod.SuperNode) split_mod.SplitResult {
    return .{ .pieces = &.{}, .supers = supers, .crossings = &.{}, .arrivals = &.{}, .departures = &.{} };
}

test "stitch rails: claims keep their names and nodes, in the parts' order" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const first_members = [_]rail_star.RailClaimMember{
        member(20, 10, 14, .source),
        member(21, 10, 12, .source),
    };
    const first_claims = [_]rail_star.RailClaim{claim(1, .out, &first_members)};

    const peer_members = [_]rail_star.RailClaimMember{
        member(44, 35, 30, .target),
        member(45, 38, 30, .target),
    };
    const peer_claims = [_]rail_star.RailClaim{claim(1, .in, &peer_members)};

    const children = [_][]const rail_star.RailClaim{ &first_claims, &peer_claims };
    var outer = emptySketch();
    const outer_members = [_]rail_star.RailClaimMember{
        member(68, 50, 51, .source),
        member(69, 50, 52, .source),
    };
    const outer_claims = [_]rail_star.RailClaim{claim(77, .out, &outer_members)};
    outer.sharing.claims = &outer_claims;

    const got = try stitch_rails.transport(a, emptySplit(&.{}), &children, outer);
    try testing.expectEqual(@as(usize, 2), got.children.len);
    try testing.expectEqual(@as(usize, 1), got.outer.len);
    try testing.expectEqual(@as(rail_star.RailClaimId, 1), got.children[0].id);
    try testing.expectEqual(@as(rail_star.RailClaimId, 2), got.children[1].id);
    try testing.expect(got.children[0].members.ptr != first_members[0..].ptr);

    try testing.expectEqual(@as(sketch.EdgeId, 20), got.children[0].members[0].edge);
    try testing.expectEqual(@as(?sketch.NodeId, 10), rail_star.check(got.children[0]).derived_pivot);
    try testing.expectEqual(@as(?sketch.NodeId, 14), got.children[0].members[0].endpoints[1]);
    try testing.expectEqual(@as(sketch.NodeId, 14), got.children[0].members[0].sites[1].?.node);
    try testing.expectEqual(sketch.Dir4.north, got.children[0].members[0].sites[1].?.side);
    try testing.expectEqual(@as(u32, 2), got.children[0].members[0].sites[1].?.offset);

    try testing.expectEqual(@as(sketch.EdgeId, 44), got.children[1].members[0].edge);
    try testing.expectEqual(@as(?sketch.NodeId, 30), rail_star.check(got.children[1]).derived_pivot);
    try testing.expectEqual(@as(sketch.EdgeId, 68), got.outer[0].members[0].edge);
    try testing.expectEqual(@as(?sketch.NodeId, 50), rail_star.check(got.outer[0]).derived_pivot);
    for (got.children) |t| try testing.expect(rail_star.check(t).isValid());
    try testing.expect(rail_star.check(got.outer[0]).isValid());
}

test "stitch rails: surviving outer claim stays valid and a dropped placement member stays unresolved" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const supers = [_]split_mod.SuperNode{.{ .outer_node = 2, .cluster_id = 100, .child_piece = 1 }};
    const edges = [_]sketch.EdgePath{
        path(0, 0, 1),
        path(1, 0, 3),
        path(2, 0, 2),
    };
    const live_members = [_]rail_star.RailClaimMember{
        member(0, 0, 1, .source),
        member(1, 0, 3, .source),
    };
    const pending_members = [_]rail_star.RailClaimMember{
        member(0, 0, 1, .source),
        member(2, 0, 2, .source),
    };
    const claims = [_]rail_star.RailClaim{
        claim(5, .out, &live_members),
        claim(6, .out, &pending_members),
    };
    var outer = emptySketch();
    outer.edges = &edges;
    outer.sharing.claims = &claims;

    const got = (try stitch_rails.transport(a, emptySplit(&supers), &.{}, outer)).outer;
    try testing.expectEqual(@as(usize, 2), got.len);
    const first = rail_star.check(got[0]);
    try testing.expect(first.isValid());
    try testing.expectEqual(@as(?sketch.NodeId, 0), first.derived_pivot);
    try testing.expectEqual(@as(sketch.NodeId, 0), first.derived_pi.?.node);

    const pending = got[1];
    try testing.expectEqual(@as(sketch.EdgeId, 2), pending.members[1].edge);
    try testing.expectEqual(@as(?sketch.NodeId, null), pending.members[1].endpoints[1]);
    try testing.expectEqual(@as(?rail_star.AttachmentSite, null), pending.members[1].sites[1]);
    const checked = rail_star.check(pending);
    try testing.expectEqual(@as(?sketch.NodeId, 0), checked.derived_pivot);
    try testing.expectEqual(@as(sketch.NodeId, 0), checked.derived_pi.?.node);
    try testing.expect(!checked.isValid());
    try testing.expect(checked.record.unresolved);
    try testing.expectEqual(@as(u32, 1), checked.derived_unresolved_members);
}

test "stitch rails: a dropped super-node pivot derives to null after transport" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const supers = [_]split_mod.SuperNode{.{ .outer_node = 2, .cluster_id = 100, .child_piece = 1 }};
    const edges = [_]sketch.EdgePath{ path(0, 0, 2), path(1, 1, 2) };
    const members = [_]rail_star.RailClaimMember{
        member(0, 0, 2, .target),
        member(1, 1, 2, .target),
    };
    const claims = [_]rail_star.RailClaim{claim(1, .in, &members)};
    var outer = emptySketch();
    outer.edges = &edges;
    outer.sharing.claims = &claims;

    const got = (try stitch_rails.transport(a, emptySplit(&supers), &.{}, outer)).outer;
    try testing.expectEqual(@as(usize, 1), got.len);
    const checked = rail_star.check(got[0]);
    try testing.expectEqual(@as(?sketch.NodeId, null), checked.derived_pivot);
    try testing.expectEqual(@as(?rail_star.AttachmentSite, null), checked.derived_pi);
    try testing.expectEqual(@as(u32, 2), checked.derived_unresolved_members);
    try testing.expect(checked.record.unresolved);
}
