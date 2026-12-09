const std = @import("std");
const testing = std.testing;
const kit = @import("../../kit_test.zig");
const rc = @import("rail_closure.zig");

fn member(edge: u32, leaf: u32) rc.Member {
    return .{ .edge = edge, .leaf = leaf, .kind = 0, .arrow_free = true, .undecorated = true };
}

fn directedMember(edge: u32, leaf: u32) rc.Member {
    return .{ .edge = edge, .leaf = leaf, .kind = 0, .arrow_free = false, .undecorated = false };
}

fn decoratedMember(edge: u32, leaf: u32) rc.Member {
    return .{ .edge = edge, .leaf = leaf, .kind = 0, .arrow_free = true, .undecorated = false };
}

fn backer(edge: u32, a: u32, b: u32) rc.Backer {
    return .{ .edge = edge, .a = a, .b = b, .kind = 0, .undecorated = true, .unlabeled = true };
}

fn expectVerdict(members: []const rc.Member, backers: []const rc.Backer, outcome: rc.Outcome, kept: ?[]const u32, discharges: ?usize) !rc.Verdict {
    const v = try rc.decide(kit.arena(), members, backers);
    try testing.expectEqual(outcome, v.outcome);
    if (kept) |k| try testing.expectEqualSlices(u32, k, v.members);
    if (discharges) |n| try testing.expectEqual(n, v.discharges.len);
    return v;
}

const three = [_]rc.Member{ member(0, 1), member(1, 2), member(2, 3) };
const clique = [_]rc.Backer{ backer(10, 1, 2), backer(11, 1, 3), backer(12, 2, 3) };

test "an undeclared leaf pair refuses the rail" {
    defer @import("../../kit_test.zig").reset();
    _ = try expectVerdict(&three, &.{}, .refuse, &.{}, null);
}

test "a fully declared clique keeps the rail and discharges every pair edge" {
    defer @import("../../kit_test.zig").reset();
    const v = try expectVerdict(&three, &clique, .keep, &.{ 0, 1, 2 }, 3);
    for (clique) |b| try testing.expect(rc.backs(v.discharges, b.edge));
}

test "a backing edge is matched on unordered endpoints" {
    defer @import("../../kit_test.zig").reset();
    const v = try expectVerdict(three[0..2], &.{backer(10, 2, 1)}, .keep, null, 1);
    try testing.expectEqual(@as(u32, 10), v.discharges[0].backer);
    try testing.expectEqualSlices(u32, &.{ 1, 2 }, &v.discharges[0].pair);
}

test "a decorated, labeled or wrong-stroke declaration backs nothing" {
    defer @import("../../kit_test.zig").reset();
    var bad: [3]rc.Backer = @splat(backer(10, 1, 2));
    bad[0].undecorated = false;
    bad[1].unlabeled = false;
    bad[2].kind = 1;
    for (bad) |b| _ = try expectVerdict(three[0..2], &.{b}, .refuse, null, null);
}

test "one declaration cannot back two pairs of the same rail" {
    defer @import("../../kit_test.zig").reset();
    _ = try expectVerdict(&three, clique[0..1], .salvage, &.{ 0, 1 }, 1);
}

test "a wide rail with nothing declared refuses without searching every subset" {
    defer @import("../../kit_test.zig").reset();
    var members: [rc.max_salvage_members]rc.Member = undefined;
    for (&members, 0..) |*m, i| m.* = member(@intCast(i), @intCast(i + 1));
    _ = try expectVerdict(&members, &.{}, .refuse, null, null);
}

test "a run whose welded pairs are undeclared is not closed" {
    defer @import("../../kit_test.zig").reset();
    const nodes = [_]u32{ 1, 2, 3, 4 };
    const members = [_]rc.Backer{ backer(10, 1, 3), backer(11, 1, 4), backer(12, 2, 3), backer(13, 2, 4) };
    try testing.expectEqual(@as(?[]const rc.Discharge, null), try rc.nodesClosed(kit.arena(), &nodes, 0, &members));
    const declared = members ++ [_]rc.Backer{ backer(20, 1, 2), backer(21, 3, 4) };
    try testing.expectEqual(@as(usize, 6), (try rc.nodesClosed(kit.arena(), &nodes, 0, &declared)).?.len);
}

test "salvage keeps the largest fully declared subset, earliest members first" {
    defer @import("../../kit_test.zig").reset();
    _ = try expectVerdict(&(three ++ [_]rc.Member{member(3, 4)}), &clique, .salvage, &.{ 0, 1, 2 }, 3);
}

test "a directed or mixed rail is untouched by this licence" {
    defer @import("../../kit_test.zig").reset();
    _ = try expectVerdict(&.{ directedMember(0, 1), directedMember(1, 2) }, &.{}, .untouched, &.{ 0, 1 }, null);
    _ = try expectVerdict(&.{ member(0, 1), directedMember(1, 2) }, &.{}, .untouched, null, null);
}

test "a rail with fewer than two members has no pairs to declare" {
    defer @import("../../kit_test.zig").reset();
    _ = try expectVerdict(three[0..1], &.{}, .untouched, null, null);
}

test "two members landing on one leaf state no leaf-to-leaf pair" {
    defer @import("../../kit_test.zig").reset();
    _ = try expectVerdict(&.{ member(0, 1), member(1, 1) }, &.{}, .keep, null, 0);
}

test "the verdict does not depend on the order declarations were listed" {
    defer @import("../../kit_test.zig").reset();
    _ = try expectVerdict(&three, &.{ clique[2], clique[1], clique[0] }, .keep, &.{ 0, 1, 2 }, 3);
}

test "a decorated star refuses, with or without every pair declared" {
    defer @import("../../kit_test.zig").reset();
    const star = [_]rc.Member{ decoratedMember(0, 1), decoratedMember(1, 2), decoratedMember(2, 3) };
    _ = try expectVerdict(&star, &.{}, .refuse, &.{}, null);
    _ = try expectVerdict(star[0..2], clique[0..1], .refuse, null, 0);
}

test "a mixed decorated and bare star salvages only the bare declared subset" {
    defer @import("../../kit_test.zig").reset();
    _ = try expectVerdict(&.{ decoratedMember(0, 1), member(1, 2), member(2, 3) }, &.{backer(10, 2, 3)}, .salvage, &.{ 1, 2 }, 1);
}
