const std = @import("std");
const kit = @import("../../kit_test.zig");
const sketch = @import("../sketch.zig");
const ledger = @import("../base/ledger.zig");
const bundle_mod = @import("../base/bundle.zig");
const stitch = @import("stitch.zig");

const t = std.testing;

test "superSize wraps the child bbox in frame padding, shrinks x inset under pressure, and adds none for a synthetic cluster" {
    defer @import("../../kit_test.zig").reset();
    const rows = [_]struct { scale: u32, synthetic: bool, w: u32, h: u32 }{
        .{ .scale = 0, .synthetic = false, .w = 28, .h = 12 },
        .{ .scale = 1, .synthetic = false, .w = 24, .h = 12 },
        .{ .scale = 0, .synthetic = true, .w = 20, .h = 8 },
    };
    for (rows) |row| {
        const sz = stitch.superSize(.{ .x = 0, .y = 0, .w = 20, .h = 8 }, row.scale, row.synthetic);
        try t.expectEqual(.{ row.w, row.h }, .{ sz.w, sz.h });
    }
}

test "a moved Sketch moves a port-share set's cells and keeps every member's name" {
    defer @import("../../kit_test.zig").reset();
    const stem = [_]bundle_mod.BundleCell{ .{ .x = 5, .y = 3 }, .{ .x = 5, .y = 8 } };
    var s = kit.emptySketch(9, 9, .TD);
    s.sharing.bundles = &.{
        .{ .origin = .port_share, .members = &.{ 0, 1, 2 }, .cells = &stem, .pairwise = &.{ .{ .a = 0, .b = 1, .cells = &stem }, .{ .a = 0, .b = 2, .cells = stem[0..1] } } },
        .{ .origin = .fan_rail, .members = &.{ 5, 6 } },
    };
    const sets = (try s.moved(kit.arena(), .{ .dx = 10, .dy = 20 })).sharing.bundles;
    const moved = sets[0];
    const at: bundle_mod.BundleCell = .{ .x = 15, .y = 23 };
    try t.expectEqualSlices(sketch.EdgeId, &.{ 0, 1, 2 }, moved.members);
    try t.expectEqual(.{ at, @as(sketch.EdgeId, 0), @as(sketch.EdgeId, 1), @as(i32, 15) }, .{ moved.cells.?[0], moved.pairwise.?[0].a, moved.pairwise.?[0].b, moved.pairwise.?[0].cells[0].x });
    try t.expectEqual(@as(sketch.EdgeId, 2), moved.pairwise.?[1].b);
    try t.expectEqualSlices(bundle_mod.BundleCell, &.{at}, moved.pairwise.?[1].cells);
    try t.expect(sets[1].cells == null);
    try t.expect(sets[1].pairwise == null);
}

test "merge renumbers bundles per piece and keeps every edge's name" {
    defer @import("../../kit_test.zig").reset();
    const piece_a: ledger.RealizedBundles = .{
        .selected_bundles = &.{.{ .id = 0, .candidate_bundle = 0, .members = &.{ 0, 1 } }},
        .memberships = &.{ .{ .edge = 0, .source = .{ .selected = 0 }, .target = null }, .{ .edge = 1, .source = .{ .selected = 0 }, .target = null } },
        .discharged = &.{1},
    };
    const piece_b: ledger.RealizedBundles = .{
        .selected_bundles = &.{.{ .id = 0, .candidate_bundle = 2, .members = &.{ 12, 13 } }},
        .memberships = &.{.{ .edge = 12, .source = null, .target = .{ .selected = 0 } }},
    };
    const merged = try stitch.merge(kit.arena(), &.{ .{ .bundles = piece_a }, .{ .bundles = piece_b } });
    try t.expectEqual(.{ 2, 0, 1 }, .{ merged.selected_bundles.len, merged.selected_bundles[0].id, merged.selected_bundles[1].id });
    try t.expectEqualSlices(ledger.EdgeId, &.{ 0, 1 }, merged.selected_bundles[0].members);
    try t.expectEqualSlices(ledger.EdgeId, &.{ 12, 13 }, merged.selected_bundles[1].members);
    try t.expectEqual(.{ @as(ledger.EdgeId, 12), ledger.MembershipDisposition{ .selected = 1 } }, .{ merged.memberships[2].edge, merged.memberships[2].target.? });
    try t.expectEqualSlices(ledger.EdgeId, &.{1}, merged.discharged);
}

test "the outer part's joins about a pre-stitching edge do not reach the line that bears its name" {
    defer @import("../../kit_test.zig").reset();
    const outer: ledger.RealizedBundles = .{
        .selected_bundles = &.{.{ .id = 0, .candidate_bundle = 0, .members = &.{ 4, 7 } }},
        .memberships = &.{ .{ .edge = 4, .source = .{ .selected = 0 }, .target = null }, .{ .edge = 7, .source = .{ .selected = 0 }, .target = null } },
        .discharged = &.{7},
    };
    const bridge: ledger.RealizedBundles = .{
        .selected_bundles = &.{.{ .id = 0, .candidate_bundle = 0, .members = &.{ 7, 8 } }},
        .memberships = &.{.{ .edge = 7, .source = null, .target = .{ .selected = 0 } }},
    };
    const merged = try stitch.merge(kit.arena(), &.{ .{ .bundles = outer, .stand_ins = &.{7} }, .{ .bundles = bridge } });
    try t.expectEqualSlices(ledger.EdgeId, &.{4}, merged.selected_bundles[0].members);
    try t.expectEqualSlices(ledger.EdgeId, &.{ 7, 8 }, merged.selected_bundles[1].members);
    try t.expectEqual(.{ @as(usize, 2), @as(ledger.EdgeId, 4), ledger.MembershipDisposition{ .selected = 1 }, @as(usize, 0) }, .{ merged.memberships.len, merged.memberships[0].edge, merged.memberships[1].target.?, merged.discharged.len });
}

test "claims travel with their parts, renumbered in the parts' order, children before the part around" {
    defer @import("../../kit_test.zig").reset();
    const a = kit.arena();
    var g = try kit.graph("flowchart TD\nsubgraph S\nA --> B\nA --> C\nend\nsubgraph R\nD --> F\nE --> F\nend\nT --> U\nT --> V");
    g = try @import("../sem_graph.zig").stampMolecules(a, g);
    const s = try @import("../recurse.zig").layoutPieces(a, g, .{ .max_width = 120 });
    try t.expect(s.sharing.claims.len >= 2);
    for (s.sharing.claims, 1..) |claim, id| try t.expectEqual(@as(u32, @intCast(id)), claim.id);
}
