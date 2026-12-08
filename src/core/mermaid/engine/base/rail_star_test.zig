const std = @import("std");
const prim = @import("prim");
const rs = @import("rail_star.zig");

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const Member = rs.RailClaimMember;

fn site(node: ?u32, side: rs.Dir4, offset: u32) ?rs.AttachmentSite {
    return if (node) |n| .{ .node = n, .side = side, .offset = offset } else null;
}

fn outMember(edge: u32, pivot: ?u32, leaf: ?u32) Member {
    return .{ .edge = edge, .endpoints = .{ pivot, leaf }, .sites = .{ site(pivot, .south, 2), site(leaf, .north, 1) }, .arrows = .{ .none, .filled }, .kind = .solid, .pivot_end = .source };
}

fn changed(m: Member, comptime field: []const u8, value: anytype) Member {
    var out = m;
    @field(out, field) = value;
    return out;
}

fn withSite(m: Member, end: usize, s: ?rs.AttachmentSite) Member {
    var out = m;
    out.sites[end] = s;
    return out;
}

fn licenceMember(edge: u32, leaf: u32, arrows: [2]rs.ArrowKind, class: prim.StandsFor) Member {
    return .{ .edge = edge, .endpoints = .{ 10, leaf }, .arrows = arrows, .stands_for = class, .kind = .solid, .pivot_end = .source };
}

test "a valid fan derives its pivot and pi, out or in" {
    const out = rs.check(.{ .id = 1, .polarity = .out, .members = &.{ outMember(1, 10, 20), outMember(2, 10, 21), outMember(3, 10, 22) } });
    const in_members = [_]Member{
        .{ .edge = 1, .endpoints = .{ 20, 10 }, .sites = .{ site(20, .south, 1), site(10, .north, 2) }, .arrows = .{ .none, .filled }, .kind = .solid, .pivot_end = .target },
        .{ .edge = 2, .endpoints = .{ 21, 10 }, .sites = .{ site(21, .south, 1), site(10, .north, 2) }, .arrows = .{ .none, .filled }, .kind = .solid, .pivot_end = .target },
    };
    for ([_]rs.CheckResult{ out, rs.check(.{ .id = 1, .polarity = .in, .members = &in_members }) }) |result| {
        try expect(result.isValid());
        try expectEqual(@as(?u32, 10), result.derived_pivot);
        try expectEqual(@as(u32, 10), result.derived_pi.?.node);
    }
}

test "each star-law, decoration, style or record defect invalidates a claim" {
    const a = outMember(1, 10, 20);
    const b = outMember(2, 10, 21);
    const Row = struct { members: []const Member, id: rs.RailClaimId = 1, no_pivot: bool = false, no_pi: bool = false, wrong_end: bool = false };
    const rows = [_]Row{
        .{ .members = &.{ a, outMember(2, 11, 21) } },
        .{ .members = &.{ a, outMember(2, 11, 21), outMember(3, 12, 22) }, .no_pivot = true },
        .{ .members = &.{ outMember(7, 10, 20), outMember(7, 10, 21) } },
        .{ .members = &.{ a, outMember(2, 10, 20) } },
        .{ .members = &.{ outMember(1, 10, 10), outMember(2, 10, 20) } },
        .{ .members = &.{ a, changed(outMember(2, 20, 10), "pivot_end", .target) }, .wrong_end = true },
        .{ .members = &.{ a, changed(b, "pivot_end", .target) }, .wrong_end = true, .no_pivot = true },
        .{ .members = &.{ a, withSite(b, 0, site(10, .south, 3)) }, .no_pi = true },
        .{ .members = &.{ a, withSite(b, 0, null) }, .no_pi = true },
        .{ .members = &.{ a, changed(b, "arrows", .{ .circle, .filled }) } },
        .{ .members = &.{ a, changed(b, "kind", .dotted) } },
        .{ .members = &.{ a, outMember(2, null, 21) } },
        .{ .members = &.{ a, withSite(b, 1, null) } },
        .{ .members = &.{ a, withSite(b, 1, site(99, .north, 1)) } },
        .{ .members = &.{a}, .id = rs.no_rail_claim },
    };
    for (rows) |row| {
        const result = rs.check(.{ .id = row.id, .polarity = .out, .members = row.members });
        try expect(!result.isValid());
        try expectEqual(row.wrong_end, result.star_law.wrong_polarity_end);
        if (row.no_pivot) try expectEqual(@as(?u32, null), result.derived_pivot);
        if (row.no_pi) try expectEqual(@as(?rs.AttachmentSite, null), result.derived_pi);
    }
}

test "the licence holds only for a star whose members all block" {
    const head = licenceMember(1, 20, .{ .none, .filled }, .arrow_free);
    const head2 = licenceMember(2, 21, .{ .none, .filled }, .arrow_free);
    const bare = [2]rs.ArrowKind{ .none, .none };
    const Row = struct { members: []const Member, valid: ?bool, non_blocking: bool };
    const rows = [_]Row{
        .{ .members = &.{ head, head2 }, .valid = true, .non_blocking = false },
        .{ .members = &.{ licenceMember(1, 20, .{ .filled, .filled }, .arrow_free), licenceMember(2, 21, .{ .filled, .filled }, .arrow_free) }, .valid = false, .non_blocking = true },
        .{ .members = &.{ head, licenceMember(2, 21, bare, .arrow_free) }, .valid = false, .non_blocking = true },
        .{ .members = &.{ licenceMember(1, 20, bare, .arrow_free), licenceMember(2, 21, bare, .arrow_free) }, .valid = true, .non_blocking = false },
        .{ .members = &.{ licenceMember(1, 20, .{ .none, .circle }, .arrow_free), licenceMember(2, 21, .{ .none, .circle }, .arrow_free) }, .valid = null, .non_blocking = false },
        .{ .members = &.{ licenceMember(1, 20, .{ .filled, .none }, .arrow_free), head2 }, .valid = null, .non_blocking = false },
        .{ .members = &.{ head, head2, licenceMember(3, 22, bare, .forward_one_way) }, .valid = null, .non_blocking = false },
        .{ .members = &.{ head, head2, licenceMember(3, 22, bare, .backward_one_way) }, .valid = null, .non_blocking = false },
        .{ .members = &.{ head, head2, licenceMember(3, 22, bare, .directed) }, .valid = false, .non_blocking = true },
    };
    for (rows) |row| {
        const result = rs.checkLicence(.{ .id = 1, .polarity = .out, .pivot = 10, .members = row.members });
        try expectEqual(row.non_blocking, result.star_law.non_blocking_member);
        if (row.valid) |valid| try expectEqual(valid, result.isValid());
    }
}
