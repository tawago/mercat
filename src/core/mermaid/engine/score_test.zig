const std = @import("std");
const kit = @import("../kit_test.zig");
const sketch = @import("sketch.zig");
const score = @import("score.zig");
const geom = @import("score_geom.zig");
const Score = score.Score;
const eval = score.eval;
const RUNG_SCALE = score.RUNG_SCALE;
const deadSpace = geom.deadSpace;
const edgeStretch = geom.edgeStretch;
const bends = geom.bends;
const countCrossings = geom.countCrossings;
const t = std.testing;

fn testEdge(id: u32, polyline: []const sketch.Point) sketch.EdgePath {
    return kit.makeEdge(id, polyline, .{ .sides = .{ .south, .north } });
}

fn testSketch(w: u32, h: u32, nodes: []const sketch.NodePlacement, edges: []const sketch.EdgePath) sketch.Sketch {
    var s = kit.emptySketch(w, h, .TD);
    s.nodes = nodes;
    s.edges = edges;
    return s;
}

fn box(id: u32, x: i32, w: u32, h: u32) sketch.NodePlacement {
    return kit.mkPlacement(id, .{ .x = x, .y = 0, .w = w, .h = h });
}

test "tier ordering: t0 severity, then omission, then composite, then height, then index" {
    defer @import("../kit_test.zig").reset();
    const base: Score = .{ .t0_fit = 0, .t1_integrity = 0, .t2_legibility = 0, .t3_height = 0, .t4_index = 0, .t12_composite = 0 };
    var mild_clip = base;
    mild_clip.t0_fit = 3;
    var bad_clip = base;
    bad_clip.t0_fit = 100;
    try t.expect(mild_clip.lessThan(bad_clip));
    var fitting_but_ugly = base;
    fitting_but_ugly.t12_composite = 999_999_999;
    try t.expect(fitting_but_ugly.lessThan(mild_clip));
    var omitting = base;
    omitting.t_omit.labels = 1;
    try t.expect(omitting.lessThan(mild_clip));
    try t.expect(fitting_but_ugly.lessThan(omitting));
    var headless = base;
    headless.t_omit.heads = 1;
    try t.expect(fitting_but_ugly.lessThan(headless));
    var both = omitting;
    both.t_omit.heads = 1;
    try t.expect(headless.lessThan(both));
    var worse = base;
    worse.t12_composite = 10;
    worse.t1_integrity = 7;
    try t.expect(base.lessThan(worse));
    var taller = base;
    taller.t3_height = 2;
    try t.expect(base.lessThan(taller));
    var later = base;
    later.t4_index = 3;
    try t.expect(base.lessThan(later));
}

test "natural-preference margin: sliver composite wins do not displace natural" {
    defer @import("../kit_test.zig").reset();
    const natural: Score = .{ .t0_fit = 0, .t1_integrity = 0, .t2_legibility = 16, .t3_height = 13, .t4_index = 0, .t12_composite = 256 };
    var sliver = natural;
    sliver.t4_index = 1;
    sliver.t12_composite = natural.t12_composite - (score.NATURAL_PREFERENCE_MARGIN - 1);
    try t.expect(sliver.lessThan(natural));
    try t.expect(!score.displacesNatural(sliver, natural));
    var big = sliver;
    big.t12_composite = natural.t12_composite - score.NATURAL_PREFERENCE_MARGIN;
    try t.expect(score.displacesNatural(big, natural));
    var overflowing_natural = natural;
    overflowing_natural.t0_fit = 5;
    var fitting = natural;
    fitting.t4_index = 4;
    try t.expect(score.displacesNatural(fitting, overflowing_natural));
}

test "eval: integrity is a large priced cost, not a veto" {
    defer @import("../kit_test.zig").reset();
    const a = kit.arena();
    const dirty = testSketch(25, 5, &.{ box(0, 0, 5, 5), box(1, 20, 5, 5), box(2, 10, 5, 5) }, &.{testEdge(0, &.{ .{ .x = 5, .y = 2 }, .{ .x = 20, .y = 2 } })});
    const s_dirty = try eval(a, dirty, .TD, 0, .{});
    try t.expect(s_dirty.t1_integrity >= 1);
    const s_modest = try eval(a, testSketch(10, 5, &.{box(0, 0, 5, 3)}, &.{}), .TD, 5, .{});
    try t.expectEqual(@as(u32, 0), s_modest.t1_integrity);
    try t.expect(s_modest.lessThan(s_dirty));
    try t.expect(s_dirty.lessThan(try eval(a, testSketch(60, 40, &.{box(0, 0, 5, 3)}, &.{}), .TD, 5, .{})));
}

test "eval: a shipped lateral arm is a fabrication priced into the composite" {
    defer @import("../kit_test.zig").reset();
    const a = kit.arena();
    const sk = testSketch(7, 4, &.{box(0, 0, 5, 3)}, &.{});
    const base = try eval(a, sk, .TD, 0, .{});
    const armed = try eval(a, sk, .TD, 0, .{ .arm_into_head = 1 });
    try t.expect(armed.t12_composite > base.t12_composite);
    try t.expect(base.lessThan(armed));
}

test "eval: rung multiplier is a fitted degradation prior" {
    defer @import("../kit_test.zig").reset();
    const a = kit.arena();
    var s = testSketch(8, 3, &.{box(0, 0, 4, 3)}, &.{});
    s.budget.rung = 4;
    const late = try eval(a, s, .TD, 4, .{});
    s.budget.rung = 0;
    const early = try eval(a, s, .TD, 0, .{});
    try t.expect(early.lessThan(late));
    try t.expect(score.SWITCH_TO_HORIZONTAL_SCALE > score.SWITCH_TO_VERTICAL_SCALE);
    try t.expect(RUNG_SCALE[4] > score.SWITCH_TO_HORIZONTAL_SCALE);
}

test "eval: direction infidelity pays the direction-matched switch scale" {
    defer @import("../kit_test.zig").reset();
    const a = kit.arena();
    var s = testSketch(8, 3, &.{box(0, 0, 4, 3)}, &.{});
    const faithful = try eval(a, s, .TD, 0, .{});
    s.direction = .LR;
    const to_horiz = try eval(a, s, .TD, 0, .{});
    try t.expect(faithful.lessThan(to_horiz));
    s.direction = .TD;
    const to_vert = try eval(a, s, .LR, 0, .{});
    try t.expect(to_vert.t12_composite < to_horiz.t12_composite);
}

test "fit severity is overflow magnitude, not presence" {
    defer @import("../kit_test.zig").reset();
    const a = kit.arena();
    var mild = testSketch(8, 3, &.{box(0, 0, 4, 3)}, &.{});
    mild.budget.max_width = 6;
    var bad = mild;
    bad.bbox.w = 60;
    const s_mild = try eval(a, mild, .TD, 0, .{});
    const s_bad = try eval(a, bad, .TD, 0, .{});
    try t.expectEqual(@as(u32, 2), s_mild.t0_fit);
    try t.expectEqual(@as(u32, 54), s_bad.t0_fit);
    try t.expect(s_mild.lessThan(s_bad));
}

test "crossings counter on a known crossing pair" {
    defer @import("../kit_test.zig").reset();
    const cross_h = testEdge(0, &.{ .{ .x = 0, .y = 5 }, .{ .x = 10, .y = 5 } });
    try t.expectEqual(@as(u64, 1), countCrossings(testSketch(11, 11, &.{}, &.{ cross_h, testEdge(1, &.{ .{ .x = 5, .y = 0 }, .{ .x = 5, .y = 10 } }) })));
    try t.expectEqual(@as(u64, 0), countCrossings(testSketch(11, 11, &.{}, &.{ cross_h, testEdge(1, &.{ .{ .x = 5, .y = 5 }, .{ .x = 5, .y = 10 } }) })));
    try t.expectEqual(@as(u64, 0), countCrossings(testSketch(11, 11, &.{}, &.{cross_h})));
}

test "dead_space does not double-count cluster frames vs member nodes" {
    defer @import("../kit_test.zig").reset();
    const a = kit.arena();
    const bare = testSketch(10, 5, &.{kit.mkPlacementIn(0, .{ .x = 2, .y = 1, .w = 4, .h = 3 }, 0)}, &.{});
    var covered = bare;
    covered.clusters = &.{.{ .id = 0, .rect = .{ .x = 0, .y = 0, .w = 10, .h = 5 }, .parent_id = null, .label = "c", .depth = 0 }};
    try t.expectEqual(@as(u64, 0), try deadSpace(a, covered, &.{}));
    try t.expectEqual(@as(u64, 50 - 12), try deadSpace(a, bare, &.{}));
    try t.expectEqual(@as(u64, 50 - 12 - 2), try deadSpace(a, bare, &.{ .{ .x = 0, .y = 0 }, .{ .x = 1, .y = 0 }, .{ .x = 2, .y = 1 } }));
}

test "a shared rail: its junction bends once per off-column tap, and it registers one crossing but never crosses itself" {
    defer @import("../kit_test.zig").reset();
    const stem = [_]sketch.Point{ .{ .x = 0, .y = 0 }, .{ .x = 0, .y = 5 } };
    const taps = [_]sketch.Tap{
        .{ .edge = 0, .node = 10, .at = .{ .x = 0, .y = 5 }, .landing = .{ .x = 0, .y = 8 } },
        .{ .edge = 1, .node = 11, .at = .{ .x = 5, .y = 5 }, .landing = .{ .x = 5, .y = 8 } },
        .{ .edge = 2, .node = 12, .at = .{ .x = 10, .y = 5 }, .landing = .{ .x = 10, .y = 8 } },
    };
    const rails = [_]sketch.Rail{.{ .pivot = 0, .stem = &stem, .crossbar = .{ .{ .x = 0, .y = 5 }, .{ .x = 10, .y = 5 } }, .taps = &taps, .kind = .solid }};
    var solo = testSketch(11, 10, &.{}, &.{});
    solo.rails = &rails;
    try t.expectEqual(@as(u64, 3), bends(solo));
    try t.expectEqual(@as(u64, 0), countCrossings(solo));
    solo.edges = &.{testEdge(0, &.{ .{ .x = 3, .y = 0 }, .{ .x = 3, .y = 10 } })};
    try t.expectEqual(@as(u64, 1), countCrossings(solo));
}

test "edge stretch and bends" {
    defer @import("../kit_test.zig").reset();
    const straight = testSketch(1, 6, &.{}, &.{testEdge(0, &.{ .{ .x = 0, .y = 0 }, .{ .x = 0, .y = 5 } })});
    try t.expectEqual(@as(u64, 0), edgeStretch(straight) + bends(straight));
    const detour = testSketch(5, 8, &.{}, &.{testEdge(0, &.{ .{ .x = 0, .y = 0 }, .{ .x = 0, .y = 2 }, .{ .x = 4, .y = 2 }, .{ .x = 4, .y = 5 }, .{ .x = 0, .y = 5 }, .{ .x = 0, .y = 7 } })});
    try t.expectEqual(@as(u64, 8), edgeStretch(detour));
    try t.expectEqual(@as(u64, 4), bends(detour));
}
