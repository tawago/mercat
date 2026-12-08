const std = @import("std");
const sketch = @import("../sketch.zig");
const ledger = @import("../base/ledger.zig");
const bundle_mod = @import("../base/bundle.zig");
const stitch = @import("stitch.zig");
const stitch_sharing = @import("stitch_sharing.zig");

test "superSize wraps the child bbox in frame padding, shrinks x inset under pressure, and adds none for a synthetic cluster" {
    const rows = [_]struct { scale: u32, synthetic: bool, w: u32, h: u32 }{
        .{ .scale = 0, .synthetic = false, .w = 28, .h = 12 },
        .{ .scale = 1, .synthetic = false, .w = 24, .h = 12 },
        .{ .scale = 0, .synthetic = true, .w = 20, .h = 8 },
    };
    for (rows) |row| {
        const sz = stitch.superSize(.{ .x = 0, .y = 0, .w = 20, .h = 8 }, row.scale, row.synthetic);
        try std.testing.expectEqual(row.w, sz.w);
        try std.testing.expectEqual(row.h, sz.h);
    }
}

test "a moved Sketch moves a port-share set's cells and keeps every member's name" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const stem = [_]bundle_mod.BundleCell{ .{ .x = 5, .y = 3 }, .{ .x = 5, .y = 8 } };
    const port_only = [_]bundle_mod.BundleCell{.{ .x = 5, .y = 3 }};
    const pairwise = [_]bundle_mod.PairCells{
        .{ .a = 0, .b = 1, .cells = &stem },
        .{ .a = 0, .b = 2, .cells = &port_only },
    };
    const cs: bundle_mod.Bundle = .{
        .origin = .port_share,
        .members = &.{ 0, 1, 2 },
        .cells = &stem,
        .pairwise = &pairwise,
    };

    const wide: bundle_mod.Bundle = .{ .origin = .fan_rail, .members = &.{ 5, 6 } };
    const s: sketch.Sketch = .{
        .bbox = .{ .x = 0, .y = 0, .w = 9, .h = 9 },
        .direction = .TD,
        .nodes = &.{},
        .clusters = &.{},
        .edges = &.{},
        .sharing = .{ .bundles = &.{ cs, wide } },
        .diagnostics = &.{},
        .budget = .{ .max_width = 80, .rung = 0 },
    };
    const sets = (try s.moved(a, .{ .dx = 10, .dy = 20 })).sharing.bundles;
    const moved = sets[0];
    try std.testing.expectEqualSlices(sketch.EdgeId, &.{ 0, 1, 2 }, moved.members);
    try std.testing.expect(moved.cells != null);
    try std.testing.expectEqual(@as(i32, 15), moved.cells.?[0].x);
    try std.testing.expectEqual(@as(i32, 23), moved.cells.?[0].y);
    try std.testing.expect(moved.pairwise != null);
    try std.testing.expectEqual(@as(sketch.EdgeId, 0), moved.pairwise.?[0].a);
    try std.testing.expectEqual(@as(sketch.EdgeId, 1), moved.pairwise.?[0].b);
    try std.testing.expectEqual(@as(i32, 15), moved.pairwise.?[0].cells[0].x);
    try std.testing.expectEqual(@as(sketch.EdgeId, 2), moved.pairwise.?[1].b);
    try std.testing.expectEqual(@as(usize, 1), moved.pairwise.?[1].cells.len);
    try std.testing.expectEqual(@as(i32, 15), moved.pairwise.?[1].cells[0].x);
    try std.testing.expectEqual(@as(i32, 23), moved.pairwise.?[1].cells[0].y);

    try std.testing.expect(sets[1].cells == null);
    try std.testing.expect(sets[1].pairwise == null);
}

test "merge renumbers bundles per piece and keeps every edge's name" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const m0 = [_]ledger.EdgeId{ 0, 1 };
    const m1 = [_]ledger.EdgeId{ 12, 13 };
    const piece_a: ledger.RealizedBundles = .{
        .selected_bundles = &.{.{ .id = 0, .candidate_bundle = 0, .members = &m0 }},
        .memberships = &.{
            .{ .edge = 0, .source = .{ .selected = 0 }, .target = null },
            .{ .edge = 1, .source = .{ .selected = 0 }, .target = null },
        },
        .discharged = &.{1},
    };
    const piece_b: ledger.RealizedBundles = .{
        .selected_bundles = &.{.{ .id = 0, .candidate_bundle = 2, .members = &m1 }},
        .memberships = &.{
            .{ .edge = 12, .source = null, .target = .{ .selected = 0 } },
        },
    };
    const merged = try stitch_sharing.merge(a, &.{ .{ .bundles = piece_a }, .{ .bundles = piece_b } });

    try std.testing.expectEqual(@as(usize, 2), merged.selected_bundles.len);
    try std.testing.expectEqual(@as(ledger.SelectedBundleId, 0), merged.selected_bundles[0].id);
    try std.testing.expectEqual(@as(ledger.SelectedBundleId, 1), merged.selected_bundles[1].id);
    try std.testing.expectEqualSlices(ledger.EdgeId, &.{ 0, 1 }, merged.selected_bundles[0].members);
    try std.testing.expectEqualSlices(ledger.EdgeId, &.{ 12, 13 }, merged.selected_bundles[1].members);
    try std.testing.expectEqual(@as(ledger.EdgeId, 12), merged.memberships[2].edge);
    try std.testing.expectEqual(ledger.MembershipDisposition{ .selected = 1 }, merged.memberships[2].target.?);
    try std.testing.expectEqualSlices(ledger.EdgeId, &.{1}, merged.discharged);
}

test "the outer part's joins about a pre-stitching edge do not reach the line that bears its name" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const outer_members = [_]ledger.EdgeId{ 4, 7 };
    const outer: ledger.RealizedBundles = .{
        .selected_bundles = &.{.{ .id = 0, .candidate_bundle = 0, .members = &outer_members }},
        .memberships = &.{
            .{ .edge = 4, .source = .{ .selected = 0 }, .target = null },
            .{ .edge = 7, .source = .{ .selected = 0 }, .target = null },
        },
        .discharged = &.{7},
    };
    const bridge_members = [_]ledger.EdgeId{ 7, 8 };
    const bridge: ledger.RealizedBundles = .{
        .selected_bundles = &.{.{ .id = 0, .candidate_bundle = 0, .members = &bridge_members }},
        .memberships = &.{.{ .edge = 7, .source = null, .target = .{ .selected = 0 } }},
    };
    const merged = try stitch_sharing.merge(a, &.{ .{ .bundles = outer, .stand_ins = &.{7} }, .{ .bundles = bridge } });

    try std.testing.expectEqualSlices(ledger.EdgeId, &.{4}, merged.selected_bundles[0].members);
    try std.testing.expectEqualSlices(ledger.EdgeId, &.{ 7, 8 }, merged.selected_bundles[1].members);
    try std.testing.expectEqual(@as(usize, 2), merged.memberships.len);
    try std.testing.expectEqual(@as(ledger.EdgeId, 4), merged.memberships[0].edge);
    try std.testing.expectEqual(ledger.MembershipDisposition{ .selected = 1 }, merged.memberships[1].target.?);
    try std.testing.expectEqual(@as(usize, 0), merged.discharged.len);
}
