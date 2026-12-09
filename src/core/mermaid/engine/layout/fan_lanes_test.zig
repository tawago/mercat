const std = @import("std");
const kit = @import("../../kit_test.zig");
const lk = @import("kit_test.zig");
const sg = @import("../sem_graph.zig");
const fan = @import("fan.zig");
const fan_lanes = @import("fan_lanes.zig");
const pb = @import("../base/ledger.zig");

const eq = lk.eq;
const expect = lk.expect;
const directed = [2]sg.ArrowEnd{ .none, .filled };
const bare = [2]sg.ArrowEnd{ .none, .none };
const not_selected: pb.MembershipDisposition = .{ .independent = .{ .candidate_bundle = 2, .reason = .not_selected } };
const fan_in3 = Case{ .rows = &.{ &.{ 0, 1, 2 }, &.{3} }, .edges = &.{ .{ 0, 3 }, .{ 1, 3 }, .{ 2, 3 } }, .xs = &.{ 0, 9, 18, 9 } };
const two_by_two = Case{ .rows = &.{ &.{ 0, 1 }, &.{ 2, 3 } }, .edges = &.{ .{ 0, 2 }, .{ 0, 3 }, .{ 1, 2 }, .{ 1, 3 } }, .xs = &.{ 0, 9, 0, 9 } };

const Case = struct {
    rows: []const []const u32,
    edges: []const [2]u32,
    xs: []const i32,
    arrows: [2]sg.ArrowEnd = directed,
    declared: []const [2]u32 = &.{},
    stands_for: ?sg.StandsFor = null,
    bundles: pb.RealizedBundles = .{},
    lanes: bool = true,

    fn with(c: Case, comptime field: []const u8, value: anytype) Case {
        var out = c;
        @field(out, field) = value;
        return out;
    }

    fn fans(c: Case) ![]fan.Fan {
        const a = lk.arena();
        const lg = lk.layered(@intCast(c.xs.len), c.rows, c.edges);
        const edges = try a.alloc(sg.Edge, c.edges.len + c.declared.len);
        for (edges, 0..) |*e, i| {
            const ends = if (i < c.edges.len) c.edges[i] else c.declared[i - c.edges.len];
            e.* = kit.mkEdge(@intCast(i), ends[0], ends[1]);
            e.arrow_from = if (i < c.edges.len) c.arrows[0] else .none;
            e.arrow_to = if (i < c.edges.len) c.arrows[1] else .none;
            if (c.stands_for) |s| e.stands_for = s;
        }
        const graph = kit.mkGraph(.TD, &.{}, edges);
        const geom = try a.alloc(@import("node_geom.zig").NodeGeom, c.xs.len);
        for (geom, c.xs) |*g, x| g.* = .{ .x = x, .y = 0, .w = 3, .h = 1, .layer = 0 };
        const out = try fan.detect(a, graph, lg);
        if (c.lanes) try fan_lanes.assignLanes(a, graph, lg, geom, out, c.bundles);
        return out;
    }

    fn of(c: Case, dir: fan.Direction, pivot: u32) !fan.Fan {
        for (try c.fans()) |f| if (f.direction == dir and f.pivot_idx == pivot) return f;
        unreachable;
    }

    fn split(c: Case) !bool {
        return (try c.of(.out, 0)).lane != (try c.of(.out, 1)).lane;
    }
};

fn distinct(peers: []const fan.FanEdge) bool {
    for (peers, 0..) |p, i| for (peers[0..i]) |q| if (p.lane == q.lane) return false;
    return true;
}

fn shared(peers: []const fan.FanEdge) bool {
    for (peers) |p| if (p.lane != 0) return false;
    return true;
}

test "incomplete overlapping fans get separate lanes" {
    defer @import("../../kit_test.zig").reset();
    const c: Case = .{ .rows = &.{ &.{ 0, 1, 2 }, &.{ 3, 4, 5 } }, .edges = &.{ .{ 0, 3 }, .{ 0, 4 }, .{ 1, 4 }, .{ 2, 4 }, .{ 2, 5 } }, .xs = &.{ 0, 9, 18, 0, 9, 18 } };
    try expect((try c.of(.out, 0)).lane != (try c.of(.out, 2)).lane);
    try eq(0, (try c.of(.in, 4)).lane);
}

test "a clustered undirected fan with no declared leaf pairs unfuses onto separate lanes" {
    defer @import("../../kit_test.zig").reset();
    try expect(distinct((try fan_in3.with("arrows", bare).of(.in, 3)).peers));
    try expect(shared((try fan_in3.with("arrows", bare).with("declared", @as([]const [2]u32, &.{ .{ 0, 1 }, .{ 0, 2 }, .{ 1, 2 } })).of(.in, 3)).peers));
}

test "a clustered fan of directed edges, or of placement proxies for directed crossings, is untouched by the closure licence" {
    defer @import("../../kit_test.zig").reset();
    try expect(shared((try fan_in3.of(.in, 3)).peers));
    try expect(shared((try fan_in3.with("arrows", bare).with("stands_for", @as(?sg.StandsFor, .forward_one_way)).of(.in, 3)).peers));
}

test "a salvaged fan's excluded members never land on the kept rail's lane" {
    defer @import("../../kit_test.zig").reset();
    const bundles: pb.RealizedBundles = .{ .selected_bundles = &.{.{ .id = 0, .candidate_bundle = 0, .members = &.{ 0, 1 } }}, .memberships = &.{
        .{ .edge = 0, .source = null, .target = .{ .selected = 0 } },
        .{ .edge = 1, .source = null, .target = .{ .selected = 0 } },
        .{ .edge = 2, .source = null, .target = .{ .independent = .{ .candidate_bundle = 0, .reason = .not_selected } } },
    } };
    const peers = (try fan_in3.with("bundles", bundles).of(.in, 3)).peers;
    for (peers) |p| try eq(p.edge_id == 2, p.lane != 0);
}

test "a gap whose departures all defer lane-separates the arrival rails that draw its rails" {
    defer @import("../../kit_test.zig").reset();
    var memberships: [5]pb.RealizedEdgeMembership = undefined;
    for (&memberships, 0..) |*m, i| m.* = .{ .edge = @intCast(i), .source = not_selected, .target = .{ .selected = if (i == 0 or i == 2) 0 else 1 } };
    const c: Case = .{ .rows = &.{ &.{ 0, 1, 2 }, &.{ 3, 4 } }, .edges = &.{ .{ 0, 3 }, .{ 0, 4 }, .{ 1, 3 }, .{ 1, 4 }, .{ 2, 4 } }, .xs = &.{ 0, 9, 18, 0, 9 }, .bundles = .{ .selected_bundles = &.{ .{ .id = 0, .candidate_bundle = 0, .members = &.{ 0, 2 } }, .{ .id = 1, .candidate_bundle = 1, .members = &.{ 1, 3, 4 } } }, .memberships = &memberships } };
    try expect((try c.of(.in, 3)).lane != 0 and (try c.of(.in, 3)).lane != (try c.of(.in, 4)).lane);
}

test "two clustered rails implying one declared leaf pair both refuse" {
    defer @import("../../kit_test.zig").reset();
    const both = two_by_two.with("arrows", bare).with("edges", @as([]const [2]u32, &.{ .{ 0, 2 }, .{ 1, 2 }, .{ 0, 3 }, .{ 1, 3 } })).with("declared", @as([]const [2]u32, &.{.{ 0, 1 }}));
    try expect(distinct((try both.of(.in, 2)).peers) and distinct((try both.of(.in, 3)).peers));
    try expect(shared((try both.with("edges", @as([]const [2]u32, &.{ .{ 0, 2 }, .{ 1, 2 } })).of(.in, 2)).peers));
}

test "an arrow-free group whose declared set is complete still separates; a directed one keeps one shared row" {
    defer @import("../../kit_test.zig").reset();
    try expect(try two_by_two.with("arrows", bare).split());
    for (try two_by_two.fans()) |f| try eq(0, f.lane);
}

test "a directed group whose declared set is short of complete still separates" {
    defer @import("../../kit_test.zig").reset();
    const c: Case = .{ .rows = &.{ &.{ 0, 1 }, &.{ 2, 3, 4 } }, .edges = &.{ .{ 0, 2 }, .{ 0, 3 }, .{ 0, 4 }, .{ 1, 2 }, .{ 1, 3 } }, .xs = &.{ 0, 20, 10, 20, 40 }, .bundles = .{ .selected_bundles = &.{ .{ .id = 0, .candidate_bundle = 0, .members = &.{3} }, .{ .id = 1, .candidate_bundle = 1, .members = &.{4} } }, .memberships = &.{
        .{ .edge = 0, .source = not_selected, .target = null },
        .{ .edge = 1, .source = not_selected, .target = null },
        .{ .edge = 2, .source = not_selected, .target = null },
        .{ .edge = 3, .source = not_selected, .target = .{ .selected = 0 } },
        .{ .edge = 4, .source = not_selected, .target = .{ .selected = 1 } },
    } } };
    try expect(try c.split());
}

test "neither a peer on its pivot's own column nor a discharged edge shrinks a group into looking complete" {
    defer @import("../../kit_test.zig").reset();
    for ([_]i32{ 20, 30, 30 }, [_][]const pb.EdgeId{ &.{}, &.{}, &.{4} }) |x, discharged| {
        const c: Case = .{ .rows = &.{ &.{ 0, 2, 1 }, &.{ 3, 4 } }, .edges = &.{ .{ 0, 3 }, .{ 0, 4 }, .{ 1, 3 }, .{ 1, 4 }, .{ 2, 3 } }, .xs = &.{ 0, 40, x, 20, 40 }, .bundles = .{ .discharged = discharged } };
        try expect(try c.split());
    }
}

test "a two-sided group whose heads are direction-invariant still separates; double-headed members lose the star licence outright" {
    defer @import("../../kit_test.zig").reset();
    const wide = two_by_two.with("xs", @as([]const i32, &.{ 0, 20, 10, 30 }));
    for ([_]sg.ArrowEnd{ .circle, .cross }) |head| try expect(try wide.with("arrows", [2]sg.ArrowEnd{ head, head }).split());
    for (try wide.with("arrows", [2]sg.ArrowEnd{ .open, .open }).with("lanes", false).fans()) |f| for (f.peers) |p| try expect(!p.shared);
}
