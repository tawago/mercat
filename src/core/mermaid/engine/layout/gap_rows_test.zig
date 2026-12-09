const std = @import("std");
const lk = @import("kit_test.zig");
const pack_mod = @import("gap_rows_pack.zig");

const Claim = pack_mod.Claim;
const eq = lk.eq;

fn pack(raw: []const Claim, posts: []const pack_mod.Post, base: u32) !pack_mod.Ledger {
    return pack_mod.pack(lk.arena(), raw, posts, &.{base}, &.{});
}

fn rowOf(ledger: pack_mod.Ledger, lo: i32) i32 {
    for (ledger.claims) |c| if (c.lo == lo) return c.row;
    unreachable;
}

test "spans separated by one blank cell share a row; abutting spans do not" {
    defer @import("kit_test.zig").reset();
    const apart = try pack(&.{ .{ .gap = 0, .lo = 7, .hi = 13, .kind = .fan_in }, .{ .gap = 0, .lo = 15, .hi = 36, .kind = .fan_in } }, &.{}, 2);
    try eq(.{ 1, rowOf(apart, 7) }, .{ apart.gaps[0].rows_used, rowOf(apart, 15) });
    const abutting = try pack(&.{ .{ .gap = 0, .lo = 7, .hi = 14, .kind = .fan_in }, .{ .gap = 0, .lo = 15, .hi = 36, .kind = .fan_in } }, &.{}, 2);
    try eq(.{ 2, true }, .{ abutting.gaps[0].rows_used, rowOf(abutting, 7) != rowOf(abutting, 15) });
}

test "pack row precedence: arrivals sit nearer the target, stems wait for foreign taps, cycles fall back to left-endpoint order" {
    defer @import("kit_test.zig").reset();
    const At = struct { lo: i32, row: i32 };
    const Row = struct { claims: []const Claim, rows: []const At = &.{}, rows_used: ?u32 = null, extra: ?u32 = null };
    for ([_]Row{
        .{ .claims = &.{ .{ .gap = 0, .lo = 0, .hi = 20, .kind = .fan_out }, .{ .gap = 0, .lo = 5, .hi = 25, .kind = .fan_in } }, .rows = &.{ .{ .lo = 5, .row = 0 }, .{ .lo = 0, .row = 1 } }, .extra = 2 },
        .{ .claims = &.{ .{ .gap = 0, .lo = 0, .hi = 10, .kind = .fan_in, .stems = &.{10}, .taps = &.{ 0, 10 } }, .{ .gap = 0, .lo = 10, .hi = 30, .kind = .fan_in, .stems = &.{30}, .taps = &.{ 10, 30 } } }, .rows = &.{ .{ .lo = 0, .row = 0 }, .{ .lo = 10, .row = 1 } } },
        .{ .claims = &.{ .{ .gap = 0, .lo = 0, .hi = 10, .kind = .fan_out, .stems = &.{10}, .taps = &.{ 0, 10 } }, .{ .gap = 0, .lo = 10, .hi = 30, .kind = .fan_out, .stems = &.{30}, .taps = &.{ 10, 30 } } }, .rows = &.{ .{ .lo = 0, .row = 1 }, .{ .lo = 10, .row = 0 } } },
        .{ .claims = &.{ .{ .gap = 0, .lo = 0, .hi = 20, .kind = .fan_in, .stems = &.{0}, .taps = &.{ 0, 20 } }, .{ .gap = 0, .lo = 0, .hi = 20, .kind = .fan_in, .stems = &.{20}, .taps = &.{ 0, 20 } } }, .rows_used = 2 },
        .{ .claims = &.{ .{ .gap = 0, .lo = 30, .hi = 59, .kind = .corridor_entry, .end = .entry, .stems = &.{51}, .taps = &.{59} }, .{ .gap = 0, .lo = 51, .hi = 71, .kind = .fan_out, .stems = &.{71}, .taps = &.{51} } }, .rows = &.{ .{ .lo = 51, .row = 0 }, .{ .lo = 30, .row = 1 } } },
        .{ .claims = &.{ .{ .gap = 0, .lo = 8, .hi = 46, .kind = .fan_out, .stems = &.{46}, .taps = &.{8} }, .{ .gap = 0, .lo = 28, .hi = 70, .kind = .fan_out, .stems = &.{ 50, 50 }, .taps = &.{ 28, 70 } }, .{ .gap = 0, .lo = 52, .hi = 92, .kind = .fan_out, .stems = &.{52}, .taps = &.{92} } }, .rows = &.{ .{ .lo = 28, .row = 0 }, .{ .lo = 8, .row = 1 }, .{ .lo = 52, .row = 1 } }, .extra = 2 },
        .{ .claims = &.{ .{ .gap = 0, .lo = 8, .hi = 92, .kind = .fan_in, .stems = &.{50}, .taps = &.{ 8, 92 } }, .{ .gap = 0, .lo = 28, .hi = 70, .kind = .fan_in, .stems = &.{40}, .taps = &.{ 28, 70 } } }, .rows = &.{ .{ .lo = 8, .row = 0 }, .{ .lo = 28, .row = 1 } } },
    }) |row| {
        const ledger = try pack(row.claims, &.{}, 2);
        for (row.rows) |at| try eq(at.row, rowOf(ledger, at.lo));
        if (row.rows_used) |n| try eq(n, ledger.gaps[0].rows_used);
        if (row.extra) |n| try eq(n, ledger.extraRows(0));
    }
}

test "a run with no decorated end keeps the base row only when no claim or post shares a column with it" {
    defer @import("kit_test.zig").reset();
    const run: Claim = .{ .gap = 0, .lo = 0, .hi = 10, .kind = .run, .base_ok = true };
    const alone = try pack(&.{run}, &.{}, 2);
    try eq(.{ -1, 0 }, .{ rowOf(alone, 0), alone.extraRows(0) });
    const posted = try pack(&.{run}, &.{.{ .gap = 0, .x = 5 }}, 2);
    try eq(.{ 0, 1 }, .{ rowOf(posted, 0), posted.extraRows(0) });
    try lk.expect(rowOf(try pack(&.{ run, .{ .gap = 0, .lo = 8, .hi = 30, .kind = .fan_in } }, &.{}, 2), 0) >= 0);
}

test "rows the base spacing already holds cost nothing; fans of one class sharing a column fuse into one claim, other classes stay apart" {
    defer @import("kit_test.zig").reset();
    const held = try pack(&.{ .{ .gap = 0, .lo = 0, .hi = 10, .kind = .run }, .{ .gap = 0, .lo = 5, .hi = 15, .kind = .run }, .{ .gap = 0, .lo = 8, .hi = 20, .kind = .run } }, &.{}, 4);
    try eq(.{ 3, 1 }, .{ held.gaps[0].rows_used, held.extraRows(0) });
    for ([_]u32{ 0, 1 }) |other| {
        const l = try pack(&.{ .{ .gap = 0, .lo = 0, .hi = 20, .kind = .fan_in, .fuse = 0 }, .{ .gap = 0, .lo = 0, .hi = 20, .kind = .fan_in, .fuse = other } }, &.{}, 2);
        try eq(.{ 1 + other, 1 + other }, .{ l.claims.len, l.gaps[0].rows_used });
    }
}
