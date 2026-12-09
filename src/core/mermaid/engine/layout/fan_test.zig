const std = @import("std");
const kit = @import("../../kit_test.zig");
const lk = @import("kit_test.zig");
const fan = @import("fan.zig");
const sg = @import("../sem_graph.zig");
const sugiyama = @import("sugiyama.zig");

const eq = lk.eq;
const expect = lk.expect;

fn peersOf(n: u32) []fan.FanEdge {
    const out = lk.arena().alloc(fan.FanEdge, n) catch unreachable;
    for (out, 1..) |*p, i| p.* = .{ .edge_id = @intCast(i), .peer_idx = @intCast(i) };
    return out;
}

const Wrapped = struct { rows: u32, g: []@import("node_geom.zig").NodeGeom };

fn wrapped(direction: fan.Direction, boxes: []const [4]i32, budget: u32, h: u32, v: u32, leaves: u32) Wrapped {
    var fans = [_]fan.Fan{.{ .direction = direction, .pivot_idx = 0, .peers = peersOf(leaves) }};
    const g = lk.geoms(boxes, &.{});
    fan.wrapWide(direction, &fans, g, budget, h, v);
    return .{ .rows = fans[0].rows, .g = g };
}

test "wrapWideFanIn wrap decision uses the minimal 1-cell fit gap, not h_spacing, and floors the placement gap at 3" {
    defer @import("../../kit_test.zig").reset();
    try eq(1, wrapped(.in, &.{ .{ 20, 10, 10, 3 }, .{ 0, 0, 10, 3 }, .{ 14, 0, 10, 3 }, .{ 28, 0, 10, 3 } }, 35, 4, 2, 3).rows);
    const w = wrapped(.in, &.{ .{ 20, 10, 10, 3 }, .{ 0, 0, 10, 3 }, .{ 12, 0, 10, 3 }, .{ 24, 0, 10, 3 }, .{ 36, 0, 10, 3 } }, 30, 2, 2, 4);
    try eq(.{ 2, 3 }, .{ w.rows, w.g[2].x - w.g[1].right() });
}

test "wrapWideFanOut uniform grid centres each row independently under the pivot; a fitting fan stays one row" {
    defer @import("../../kit_test.zig").reset();
    const w = wrapped(.out, &.{ .{ 60, 0, 20, 3 }, .{ 0, 6, 10, 3 }, .{ 14, 6, 10, 3 }, .{ 28, 6, 6, 3 }, .{ 38, 6, 6, 3 } }, 30, 4, 2, 4);
    try eq(.{ 2, 58, 72, 62, 72 }, .{ w.rows, w.g[1].x, w.g[2].x, w.g[3].x, w.g[4].x });
    const fits = wrapped(.out, &.{ .{ 20, 0, 10, 3 }, .{ 0, 6, 10, 3 }, .{ 14, 6, 10, 3 }, .{ 28, 6, 10, 3 } }, 80, 4, 2, 3);
    try eq(.{ 1, 6, 6 }, .{ fits.rows, fits.g[1].y, fits.g[3].y });
}

test "wrapWideFanOut packs columns of their own widths: 29/25/25 at budget 58, two narrow columns, and one column per box when nothing pairs" {
    defer @import("../../kit_test.zig").reset();
    const pack = wrapped(.out, &.{ .{ 100, 0, 20, 3 }, .{ 0, 6, 29, 3 }, .{ 33, 6, 25, 3 }, .{ 62, 6, 25, 3 } }, 58, 4, 2, 3);
    try eq(.{ 2, pack.g[1].centerX(), 4 }, .{ pack.rows, pack.g[3].centerX(), pack.g[2].x - pack.g[1].right() });
    const narrow = wrapped(.out, &.{ .{ 100, 0, 20, 3 }, .{ 0, 6, 5, 3 }, .{ 9, 6, 25, 3 }, .{ 38, 6, 5, 3 }, .{ 47, 6, 25, 3 } }, 40, 4, 2, 4);
    try eq(.{ 2, 34 }, .{ narrow.rows, narrow.g[2].right() - narrow.g[1].x });
    const column = wrapped(.out, &.{ .{ 100, 0, 20, 3 }, .{ 0, 6, 40, 3 }, .{ 44, 6, 35, 3 }, .{ 83, 6, 30, 3 } }, 50, 4, 2, 3);
    try eq(3, column.rows);
    for (column.g[1..]) |g| try eq(column.g[0].centerX(), g.x + @divTrunc(@as(i32, @intCast(g.w)), 2));
    const in = wrapped(.in, &.{ .{ 100, 10, 20, 3 }, .{ 0, 0, 20, 3 }, .{ 24, 0, 25, 3 }, .{ 53, 0, 20, 3 }, .{ 77, 0, 15, 3 } }, 50, 4, 2, 4);
    try eq(.{ 2, 5 }, .{ in.rows, in.g[4].x - in.g[2].x });
}

test "a gridded fan keeps three gap rows between its rows at halved spacing" {
    defer @import("../../kit_test.zig").reset();
    try eq(8, fan.rowStep(3, 4));
    const w = wrapped(.out, &.{ .{ 60, 0, 20, 3 }, .{ 0, 6, 20, 3 }, .{ 24, 6, 20, 3 }, .{ 48, 6, 20, 3 }, .{ 72, 6, 20, 3 }, .{ 96, 6, 20, 3 }, .{ 120, 6, 20, 3 }, .{ 60, 200, 20, 3 } }, 60, 4, 1, 6);
    try expect(w.rows >= 2 and w.g[7].y > 200);
    var next_y: i32 = std.math.maxInt(i32);
    for (w.g[1..7]) |g| if (g.y > 6) {
        next_y = @min(next_y, g.y);
    };
    try eq(12, next_y);
}

fn detected(source: []const u8, lg: sugiyama.LayeredGraph) ![]fan.Fan {
    return fan.detect(lk.arena(), try kit.graph(source), lg);
}

test "detect distinguishes fan-OUT and fan-IN in the same graph, and marks a fan labeled iff a member edge carries a label" {
    defer @import("../../kit_test.zig").reset();
    const lg = lk.layered(5, &.{ &.{0}, &.{ 1, 2, 3 }, &.{4} }, &.{ .{ 0, 1 }, .{ 0, 2 }, .{ 0, 3 }, .{ 1, 4 }, .{ 2, 4 }, .{ 3, 4 } });
    const fans = try detected("graph TD\nA-->B\nA-->C\nA-->D\nB-->E\nC-->E\nD-->E", lg);
    try eq(2, fans.len);
    try eq(.{ fan.Direction.out, 0, 0, 3, false }, .{ fans[0].direction, fans[0].pivot_idx, fans[0].pivot, fans[0].peers.len, fans[0].labeled });
    try eq(.{ fan.Direction.in, 4, 4, 3 }, .{ fans[1].direction, fans[1].pivot_idx, fans[1].pivot, fans[1].peers.len });
    const labeled = try detected("graph TD\nA-->B\nA-->|yes|C\nA-->D\nB-->E\nC-->E\nD-->E", lg);
    try eq(.{ true, false }, .{ labeled[0].labeled, labeled[1].labeled });
}

test "detect keeps a long member as a fan-out peer, labeled or not" {
    defer @import("../../kit_test.zig").reset();
    var lg = lk.layered(5, &.{ &.{0}, &.{ 1, 2, 3 }, &.{4} }, &.{ .{ 0, 1 }, .{ 0, 2 }, .{ 0, 3 }, .{ 3, 4 } });
    lg.nodes[3] = .{ .virtual = .{ .edge = 2, .index = 0 } };
    lg.nodes[4] = .{ .real = 3 };
    lg.edges[3].edge = 2;
    for ([_][]const u8{ "graph TD\nP-->A\nP-->B\nP-->D", "graph TD\nP-->A\nP-->B\nP-->|far|D" }) |source| {
        const fans = try detected(source, lg);
        try eq(.{ fan.Direction.out, 3 }, .{ fans[0].direction, fans[0].peers.len });
        fan.refreshLabelWidths(try kit.graph(source), fans);
        for (fans[0].peers) |p| try eq(p.peer_idx == 3 and p.edge_id == 2, p.long);
        for (fans[0].peers) |p| if (p.long) try eq(0, p.label_width);
    }
}

test "assignRoles handles even-count fan with no center (fan-OUT)" {
    defer @import("../../kit_test.zig").reset();
    var fans = [_]fan.Fan{.{ .direction = .out, .pivot_idx = 0, .peers = peersOf(4) }};
    fan.assignRoles(&fans, &.{ 10, 0, 5, 15, 20 });
    for (fans[0].peers, [_]fan.ChildRole{ .leftmost, .middle, .middle, .rightmost }) |p, want| try eq(want, p.role);
}

test "5-source fan-IN sink recenters onto the exact mean of its sources" {
    defer @import("../../kit_test.zig").reset();
    const g = try kit.graph("graph TD\nS0-->F\nS1-->F\nS2-->F\nS3-->F\nS4-->F");
    const s = try @import("../layout.zig").layout(lk.arena(), g, .{});
    var sum: i64 = 0;
    for ([_][]const u8{ "S0", "S1", "S2", "S3", "S4" }) |raw| sum += lk.placed(s, g, raw).rect.center().x;
    try eq(@as(i32, @intCast(@divTrunc(sum, 5))), lk.placed(s, g, "F").rect.center().x);
}

test "bundles partition by the effective lane the ink occupies, not peer.lane alone" {
    defer @import("../../kit_test.zig").reset();
    var peers_a = [_]fan.FanEdge{ .{ .edge_id = 50, .peer_idx = 1, .lane = 0 }, .{ .edge_id = 51, .peer_idx = 2, .lane = 1 }, .{ .edge_id = 52, .peer_idx = 3, .lane = 3 } };
    var peers_b = [_]fan.FanEdge{ .{ .edge_id = 20, .peer_idx = 6 }, .{ .edge_id = 21, .peer_idx = 7 } };
    const sets = try fan.coSets(lk.arena(), &.{ .{ .direction = .out, .pivot_idx = 0, .lane = 2, .peers = &peers_a }, .{ .direction = .in, .pivot_idx = 5, .source_layer = 1, .peers = &peers_b } });
    try eq(2, sets.len);
    try std.testing.expectEqualSlices(u32, &.{ 50, 51 }, sets[0].members);
    try std.testing.expectEqualSlices(u32, &.{ 20, 21 }, sets[1].members);
    try eq(.fan_rail, sets[0].origin);
    try eq(0, (try fan.coSets(lk.arena(), &.{})).len);
}

test "refreshLabelWidths reads each member's label width and flags the fan labeled, or clears the flag" {
    defer @import("../../kit_test.zig").reset();
    var fans = [_]fan.Fan{.{ .direction = .out, .pivot_idx = 0, .peers = peersOf(2), .labeled = true }};
    fans[0].peers[0].edge_id = 0;
    fan.refreshLabelWidths(try kit.graph("graph TD\nA-->|yes|B\nA-->C"), &fans);
    try eq(.{ true, 3 }, .{ fans[0].labeled, fans[0].peers[0].label_width });
    fan.refreshLabelWidths(try kit.graph("graph TD\nA-->B\nA-->C"), &fans);
    try eq(.{ false, 0 }, .{ fans[0].labeled, fans[0].peers[0].label_width });
}

test "a fan-in tap label crowded by a neighbouring fan's drop unshares; two labels keep two blank cells between them, a bare stroke one" {
    defer @import("../../kit_test.zig").reset();
    var peers_p = [_]fan.FanEdge{ .{ .edge_id = 0, .peer_idx = 0, .label_width = 7 }, .{ .edge_id = 1, .peer_idx = 1 } };
    var peers_q = [_]fan.FanEdge{ .{ .edge_id = 2, .peer_idx = 2 }, .{ .edge_id = 3, .peer_idx = 3 } };
    var fans = [_]fan.Fan{ .{ .direction = .in, .pivot = 10, .pivot_idx = 4, .peers = &peers_p }, .{ .direction = .in, .pivot = 11, .pivot_idx = 5, .peers = &peers_q } };
    fan.gateFanInSharedLabels(&fans, lk.geoms(&.{ .{ 20, 0, 1, 1 }, .{ 4, 0, 1, 1 }, .{ 22, 0, 1, 1 }, .{ 40, 0, 1, 1 }, .{ 12, 0, 1, 1 }, .{ 31, 0, 1, 1 } }, &.{}));
    try eq(.{ false, true, true }, .{ peers_p[0].shared, peers_p[1].shared, peers_q[0].shared });
    try eq(.{ true, false, true, false }, .{ fan.labelsOverlap(0, 5, 6, 5), fan.labelsOverlap(0, 5, 7, 5), fan.labelsOverlap(0, 5, 3, 0), fan.labelsOverlap(0, 5, 4, 0) });
}
