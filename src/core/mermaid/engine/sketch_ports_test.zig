const std = @import("std");
const kit = @import("../kit_test.zig");
const sketch = @import("sketch.zig");
const sketch_ports = @import("sketch_ports.zig");
const bundle_mod = @import("base/bundle.zig");
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const Point = sketch.Point;
const meet = bundle_mod.bundleMembersAt;

fn p(x: i32, y: i32) Point {
    return .{ .x = x, .y = y };
}

fn paths(first: sketch.EdgeId, polys: []const []const Point) ![]sketch.EdgePath {
    const out = try kit.arena().alloc(sketch.EdgePath, polys.len);
    for (out, polys, first..) |*e, poly, id| e.* = kit.makeEdge(@intCast(id), poly, .{ .sides = .{ .south, .north } });
    return out;
}

fn shares(first: sketch.EdgeId, polys: []const []const Point) ![]const bundle_mod.Bundle {
    return sketch_ports.portShareBundles(kit.arena(), try paths(first, polys));
}

fn expectOneSet(sets: []const bundle_mod.Bundle, want: []const sketch.EdgeId) !void {
    try expectEqual(@as(usize, 1), sets.len);
    try expectEqual(bundle_mod.BundleOrigin.port_share, sets[0].origin);
    try expectEqual(want.len, sets[0].members.len);
    for (want) |w| try expect(std.mem.indexOfScalar(sketch.EdgeId, sets[0].members, w) != null);
}

const fork = [_][]const Point{ &.{ p(5, 3), p(5, 8), p(1, 8) }, &.{ p(5, 3), p(5, 8), p(9, 8) } };
const rail_stem = [_]Point{ p(5, 1), p(5, 5) };

test "a shared port groups its edges, whether they leave it or one arrives" {
    defer @import("../kit_test.zig").reset();
    try expectOneSet(try shares(0, &fork), &.{ 0, 1 });
    try expectOneSet(try shares(3, &.{ &.{ p(0, 9), p(7, 9), p(7, 2) }, &.{ p(7, 2), p(7, 6), p(12, 6) } }), &.{ 3, 4 });
}

test "independent ports, degenerate edges and invisible edges license nothing" {
    defer @import("../kit_test.zig").reset();
    try expectEqual(@as(usize, 0), (try shares(0, &.{ &.{ p(0, 5), p(9, 5) }, &.{ p(4, 0), p(4, 9) } })).len);
    const edges = try paths(0, &.{ &.{p(5, 3)}, &.{ p(5, 3), p(6, 3), p(5, 3) }, &.{ p(5, 3), p(5, 9) }, &.{ p(5, 3), p(5, 9) } });
    edges[3].kind = .invisible;
    try expectEqual(@as(usize, 0), (try sketch_ports.portShareBundles(kit.arena(), edges)).len);
    try expectEqual(@as(usize, 0), (try shares(0, &.{})).len);
}

test "an edge sharing two ports lands in two sets, never one fused set" {
    defer @import("../kit_test.zig").reset();
    const sets = try shares(0, &.{ &.{ p(2, 0), p(2, 4) }, &.{ p(2, 4), p(8, 4) }, &.{ p(8, 4), p(8, 9) } });
    try expectEqual(@as(usize, 2), sets.len);
    try expect(meet(sets, 0, 1, null) and meet(sets, 1, 2, null) and !meet(sets, 0, 2, null));
}

test "appendPortShares keeps existing sets first and replaces a stale port share: final geometry alone defines pair ids and cells" {
    defer @import("../kit_test.zig").reset();
    const stale = [_]bundle_mod.Bundle{
        .{ .origin = .port_share, .members = &.{ 0, 1 }, .cells = &.{p(99, 99)}, .pairwise = &.{.{ .a = 0, .b = 1, .cells = &.{p(99, 99)} }} },
        .{ .origin = .fan_rail, .members = &.{ 7, 8 } },
    };
    const sets = try sketch_ports.appendPortShares(kit.arena(), &stale, try paths(100, &.{ &.{ p(15, 23), p(15, 26), p(11, 26) }, &.{ p(15, 23), p(15, 26), p(19, 26) } }));
    try expectEqual(@as(usize, 2), sets.len);
    try expect(sets[0].origin == .fan_rail and sets[1].origin == .port_share and meet(sets, 7, 8, null));
    try std.testing.expectEqualSlices(sketch.EdgeId, &.{ 100, 101 }, sets[1].members);
    try expect(sets[1].pairwise.?[0].a == 100 and sets[1].pairwise.?[0].b == 101);
    try expect(meet(sets, 100, 101, p(15, 25)) and !meet(sets, 100, 101, p(99, 99)) and !meet(sets, 0, 1, null));
}

test "a port share licenses only its shared approach" {
    defer @import("../kit_test.zig").reset();
    const sets = try shares(9, &.{ &.{ p(33, 22), p(21, 22), p(21, 14), p(30, 14), p(30, 12) }, &.{ p(30, 12), p(30, 15), p(9, 15) } });
    try expectEqual(@as(usize, 1), sets.len);
    for ([_]?Point{ p(30, 12), p(30, 13), p(30, 14), null }) |cell| try expect(meet(sets, 9, 10, cell));
    try expect(!meet(sets, 9, 10, p(21, 15)));
}

test "three members at one port group into one set, but a third member's approach licenses nothing between the other two" {
    defer @import("../kit_test.zig").reset();
    const sets = try shares(0, &(fork ++ [_][]const Point{&.{ p(5, 3), p(9, 3), p(9, 7), p(2, 7) }}));
    try expectOneSet(sets, &.{ 0, 1, 2 });
    for ([_][2]sketch.EdgeId{ .{ 0, 1 }, .{ 0, 2 }, .{ 1, 2 } }) |pair| {
        try expect(meet(sets, pair[0], pair[1], null));
        try expectEqual(pair[1] == 1, meet(sets, pair[0], pair[1], p(5, 7)));
    }
    try expect(meet(sets, 0, 2, p(5, 3)) and meet(sets, 1, 2, p(5, 3)));
}

test "a first-class rail member and path share only their exact final approach" {
    defer @import("../kit_test.zig").reset();
    const a = kit.arena();
    const taps = [_]sketch.Tap{ .{ .edge = 20, .node = 1, .at = p(2, 5), .landing = p(2, 9) }, .{ .edge = 21, .node = 2, .at = p(8, 5), .landing = p(8, 9) } };
    const rails = [_]sketch.Rail{.{ .pivot = 0, .stem = &rail_stem, .crossbar = .{ p(2, 5), p(8, 5) }, .taps = &taps, .kind = .solid }};
    const bridge = [_][]const Point{&.{ p(5, 1), p(5, 4), p(11, 4) }};
    const sets = try sketch_ports.rebuildFinalPortShares(a, &.{}, try paths(30, &bridge), &rails);
    try expectEqual(@as(usize, 1), sets.len);
    try std.testing.expectEqualSlices(sketch.EdgeId, &.{ 30, 20, 21 }, sets[0].members);
    try expect(meet(sets, 20, 30, p(5, 3)) and !meet(sets, 20, 30, p(5, 5)) and meet(sets, 21, 30, p(5, 3)) and !meet(sets, 20, 21, p(2, 5)));
    const traces = try sketch_ports.finalCarrierTraces(a, try paths(20, &bridge), &rails);
    var edge_twenty: usize = 0;
    for (traces) |trace| edge_twenty += @intFromBool(trace.id == 20);
    try expectEqual(@as(usize, 1), edge_twenty);
    try expect(!traces[0].rail);
}

test "a rail member and path at one port with no common run license no merge" {
    defer @import("../kit_test.zig").reset();
    const a = kit.arena();
    const taps = [_]sketch.Tap{.{ .edge = 20, .node = 1, .at = p(2, 5), .landing = p(2, 9) }};
    const rails = [_]sketch.Rail{.{ .pivot = 0, .stem = &rail_stem, .crossbar = .{ p(2, 5), p(5, 5) }, .taps = &taps, .kind = .solid }};
    const edges = try paths(30, &.{&.{ p(5, 1), p(6, 1), p(11, 4) }});
    try expectEqual(@as(usize, 0), (try sketch_ports.rebuildFinalPortShares(a, &.{}, edges, &rails)).len);
    const structural = [_]bundle_mod.Bundle{.{ .origin = .fan_rail, .members = &.{20} }};
    try expect(!meet(try sketch_ports.rebuildFinalPortShares(a, &structural, edges, &rails), 20, 30, p(5, 1)));
}
