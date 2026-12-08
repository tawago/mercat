const std = @import("std");
const sketch = @import("../sketch.zig");
const sg = @import("../sem_graph.zig");
const bundle_mod = @import("../base/bundle.zig");
const rail_star = @import("../base/rail_star.zig");
const bridge_bundle_sets = @import("bridge_bundle_sets.zig");
const bridge_claims = @import("bridge_claims.zig");
const split_mod = @import("split.zig");
const stitch_rails = @import("stitch_rails.zig");
const Final = @import("final_scene.zig").Final;

const testing = std.testing;

fn scene(
    sr: split_mod.SplitResult,
    outer: sketch.Sketch,
    paths: []const sketch.EdgePath,
    bridges: []const sketch.EdgePath,
    rails: []const sketch.Rail,
    placements: []const sketch.NodePlacement,
) Final {
    return .{ .sr = sr, .outer = outer, .paths = paths, .bridges = bridges, .rails = rails, .placements = placements };
}

fn graphOf(edges: []const sg.Edge) sg.SemGraph {
    return .{
        .direction = .TD,
        .nodes = &.{},
        .edges = edges,
        .clusters = &.{},
        .classes = &.{},
        .arena = null,
    };
}

/// The outer part's pre-stitching edge named `id`, standing for `members`.
fn standIn(id: sg.EdgeId, from: sg.NodeId, to: sg.NodeId, members: []const sg.EdgeId) sg.Edge {
    return .{ .id = id, .from = from, .to = to, .kind = .solid, .arrow_from = .none, .arrow_to = .none, .label = null, .stands_for_edges = members };
}

fn outerOnly(claims: []const rail_star.RailClaim) stitch_rails.Transported {
    return .{ .children = &.{}, .outer = claims };
}

fn placed(a: std.mem.Allocator, ids: []const sketch.NodeId) error{OutOfMemory}![]const sketch.NodePlacement {
    const out = try a.alloc(sketch.NodePlacement, ids.len);
    for (ids, out, 0..) |id, *p, i| p.* = .{ .id = id, .rect = .{ .x = @intCast(i * 10), .y = 0, .w = 4, .h = 3 }, .shape = .rect, .lines = &.{}, .cluster_id = null };
    return out;
}

fn twoTargetSplit(a: std.mem.Allocator, crossings: []const split_mod.Crossing, outer_edges: []const sg.Edge) error{OutOfMemory}!split_mod.SplitResult {
    const S = struct {
        const outer_ids = [_]sg.NodeId{ 0, 3, 4 };
        const left_ids = [_]sg.NodeId{1};
        const right_ids = [_]sg.NodeId{2};
        const supers = [_]split_mod.SuperNode{
            .{ .outer_node = 3, .cluster_id = 10, .child_piece = 1 },
            .{ .outer_node = 4, .cluster_id = 20, .child_piece = 2 },
        };
    };
    const pieces = try a.dupe(split_mod.Piece, &.{
        .{ .graph = graphOf(outer_edges), .cluster_id = null, .index = .{ .names = &S.outer_ids } },
        .{ .graph = graphOf(&.{}), .cluster_id = 10, .index = .{ .names = &S.left_ids } },
        .{ .graph = graphOf(&.{}), .cluster_id = 20, .index = .{ .names = &S.right_ids } },
    });
    return .{ .pieces = pieces, .supers = &S.supers, .crossings = crossings, .arrivals = &.{}, .departures = &.{} };
}

fn oneClusterSplit(a: std.mem.Allocator, outer_ids: []const sg.NodeId, super: sg.NodeId, child_ids: []const sg.NodeId, crossings: []const split_mod.Crossing, outer_edges: []const sg.Edge) error{OutOfMemory}!split_mod.SplitResult {
    const pieces = try a.dupe(split_mod.Piece, &.{
        .{ .graph = graphOf(outer_edges), .cluster_id = null, .index = .{ .names = outer_ids } },
        .{ .graph = graphOf(&.{}), .cluster_id = 10, .index = .{ .names = child_ids } },
    });
    const supers = try a.dupe(split_mod.SuperNode, &.{.{ .outer_node = super, .cluster_id = 10, .child_piece = 1 }});
    return .{ .pieces = pieces, .supers = supers, .crossings = crossings, .arrivals = &.{}, .departures = &.{} };
}

fn crossing(id: sketch.EdgeId, from: sg.NodeId, to: sg.NodeId) split_mod.Crossing {
    return .{ .id = id, .from = from, .to = to, .kind = .solid, .arrow_from = .none, .arrow_to = .filled, .label = null };
}

fn outerPath(id: sketch.EdgeId, from: sketch.NodeId, to: sketch.NodeId) sketch.EdgePath {
    return path(id, from, to, .{ .x = 0, .y = 0 }, .{ .x = 0, .y = 2 });
}

fn path(id: sketch.EdgeId, from: sketch.NodeId, to: sketch.NodeId, first: sketch.Point, last: sketch.Point) sketch.EdgePath {
    return .{
        .id = id,
        .from = from,
        .to = to,
        .polyline = &.{},
        .port_from = .{ .node = from, .side = .south, .offset = @intCast(first.x) },
        .port_to = .{ .node = to, .side = .north, .offset = @intCast(last.x) },
        .arrow_from = .none,
        .arrow_to = .filled,
        .label = null,
        .kind = .solid,
    };
}

fn routedPath(id: sketch.EdgeId, from: sketch.NodeId, to: sketch.NodeId, points: []const sketch.Point) sketch.EdgePath {
    var out = path(id, from, to, points[0], points[points.len - 1]);
    out.polyline = points;
    return out;
}

fn outerSketch(edges: []const sketch.EdgePath, sets: []const bundle_mod.Bundle) sketch.Sketch {
    return .{
        .bbox = .{ .x = 0, .y = 0, .w = 20, .h = 20 },
        .direction = .TD,
        .nodes = &.{},
        .clusters = &.{},
        .edges = edges,
        .sharing = .{ .bundles = sets },
        .diagnostics = &.{},
        .budget = .{ .max_width = 80, .rung = 0 },
    };
}

fn pending(edge: sketch.EdgeId, from: ?sketch.NodeId, to: ?sketch.NodeId) rail_star.RailClaimMember {
    return .{
        .edge = edge,
        .endpoints = .{ from, to },
        .sites = .{
            if (from) |node| .{ .node = node, .side = .south, .offset = 1 } else null,
            if (to) |node| .{ .node = node, .side = .north, .offset = 1 } else null,
        },
        .arrows = .{ .none, .filled },
        .kind = .solid,
        .pivot_end = .source,
    };
}

test "many routed crossings behind one placement do not make a structural fan" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const crossings = [_]split_mod.Crossing{ crossing(0, 0, 1), crossing(1, 0, 1) };
    const sr = try twoTargetSplit(a, &crossings, &.{standIn(0, 0, 3, &.{ 0, 1 })});
    const outer_edges = [_]sketch.EdgePath{outerPath(0, 0, 3)};
    const sets = [_]bundle_mod.Bundle{.{ .origin = .fan_rail, .members = &.{0} }};
    const outer = outerSketch(&outer_edges, &sets);
    const bridges = [_]sketch.EdgePath{
        path(0, 10, 20, .{ .x = 1, .y = 1 }, .{ .x = 1, .y = 8 }),
        path(1, 10, 21, .{ .x = 1, .y = 1 }, .{ .x = 2, .y = 8 }),
    };

    const images = try bridge_bundle_sets.finalImages(a, scene(sr, outer, &bridges, &bridges, &.{}, &.{}), 0);
    try testing.expectEqualSlices(sketch.EdgeId, &.{ 0, 1 }, &.{ images[0].edge, images[1].edge });
    try testing.expectEqual(@as(usize, 0), (try bridge_bundle_sets.rebuildOuterSets(a, scene(sr, outer, &bridges, &bridges, &.{}, &.{}))).len);
}

test "a pre-stitching edge's ink is the lines of the edges it stands for, not of every crossing on its pair" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const crossings = [_]split_mod.Crossing{ crossing(0, 0, 1), crossing(1, 0, 1) };
    const sr = try twoTargetSplit(a, &crossings, &.{ standIn(0, 0, 3, &.{0}), standIn(1, 0, 3, &.{1}) });
    const outer_edges = [_]sketch.EdgePath{ outerPath(0, 0, 3), outerPath(1, 0, 3) };
    const outer = outerSketch(&outer_edges, &.{});
    const bridges = [_]sketch.EdgePath{
        path(0, 10, 20, .{ .x = 1, .y = 1 }, .{ .x = 1, .y = 8 }),
        path(1, 10, 21, .{ .x = 1, .y = 1 }, .{ .x = 2, .y = 8 }),
    };

    const first = try bridge_bundle_sets.finalImages(a, scene(sr, outer, &bridges, &bridges, &.{}, &.{}), 0);
    try testing.expectEqual(@as(usize, 1), first.len);
    try testing.expectEqual(@as(sketch.EdgeId, 0), first[0].edge);
    const second = try bridge_bundle_sets.finalImages(a, scene(sr, outer, &bridges, &bridges, &.{}, &.{}), 1);
    try testing.expectEqual(@as(usize, 1), second.len);
    try testing.expectEqual(@as(sketch.EdgeId, 1), second[0].edge);
}

test "bridge members contribute no structural authority; the licence tier owns their fusion verdict" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const crossings = [_]split_mod.Crossing{ crossing(0, 0, 1), crossing(1, 0, 2) };
    const sr = try twoTargetSplit(a, &crossings, &.{ standIn(0, 0, 3, &.{0}), standIn(1, 0, 4, &.{1}) });
    const outer_edges = [_]sketch.EdgePath{ outerPath(0, 0, 3), outerPath(1, 0, 4) };
    const sets = [_]bundle_mod.Bundle{.{ .origin = .fan_rail, .members = &.{ 0, 1 } }};
    const outer = outerSketch(&outer_edges, &sets);
    const bridges = [_]sketch.EdgePath{
        path(0, 10, 20, .{ .x = 1, .y = 1 }, .{ .x = 1, .y = 8 }),
        path(1, 10, 21, .{ .x = 1, .y = 1 }, .{ .x = 2, .y = 8 }),
    };

    const got = try bridge_bundle_sets.rebuildOuterSets(a, scene(sr, outer, &bridges, &bridges, &.{}, &.{}));
    try testing.expectEqual(@as(usize, 0), got.len);

    const members = [_]rail_star.RailClaimMember{ pending(0, 10, null), pending(1, 10, null) };
    const claims = [_]rail_star.RailClaim{.{ .id = 8, .polarity = .out, .members = &members }};
    const rebuilt_claims = try bridge_claims.rebuild(a, scene(sr, outer, &bridges, &bridges, &.{}, &.{}), outerOnly(&claims));
    try testing.expectEqual(@as(usize, 1), rebuilt_claims.len);
    try testing.expectEqualSlices(sketch.EdgeId, &.{ 0, 1 }, &.{ rebuilt_claims[0].members[0].edge, rebuilt_claims[0].members[1].edge });
    try testing.expect(rail_star.check(rebuilt_claims[0]).isValid());
}

test "super-splitting contributors rebuild no sets; per-pivot claims still expand" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const crossings = [_]split_mod.Crossing{ crossing(0, 0, 4), crossing(1, 1, 4), crossing(2, 0, 5), crossing(3, 1, 5) };
    const sr = try oneClusterSplit(a, &.{ 6, 4, 5 }, 6, &.{ 0, 1 }, &crossings, &.{ standIn(0, 6, 4, &.{ 0, 1 }), standIn(2, 6, 5, &.{ 2, 3 }) });
    const outer_edges = [_]sketch.EdgePath{ outerPath(0, 6, 4), outerPath(2, 6, 5) };
    const sets = [_]bundle_mod.Bundle{.{ .origin = .fan_rail, .members = &.{ 0, 2 } }};
    const outer = outerSketch(&outer_edges, &sets);
    const routed = [_]sketch.EdgePath{
        path(0, 10, 20, .{ .x = 3, .y = 1 }, .{ .x = 1, .y = 8 }),
        path(1, 11, 20, .{ .x = 4, .y = 1 }, .{ .x = 1, .y = 8 }),
        path(2, 10, 21, .{ .x = 3, .y = 1 }, .{ .x = 2, .y = 8 }),
        path(3, 11, 21, .{ .x = 4, .y = 1 }, .{ .x = 2, .y = 8 }),
    };
    const placements = try placed(a, &.{ 10, 11, 20, 21 });

    const rebuilt_sets = try bridge_bundle_sets.rebuildOuterSets(a, scene(sr, outer, &routed, &routed, &.{}, placements));
    try testing.expectEqual(@as(usize, 0), rebuilt_sets.len);

    const members = [_]rail_star.RailClaimMember{ pending(0, null, 20), pending(2, null, 21) };
    const claims = [_]rail_star.RailClaim{.{ .id = 7, .polarity = .out, .members = &members }};
    const rebuilt_claims = try bridge_claims.rebuild(a, scene(sr, outer, &routed, &routed, &.{}, placements), outerOnly(&claims));
    var out_claims: usize = 0;
    for (rebuilt_claims) |claim| {
        try testing.expect(rail_star.check(claim).isValid());
        if (claim.polarity != .out) continue;
        try testing.expectEqual(@as(?sketch.NodeId, @intCast(10 + out_claims)), rail_star.check(claim).derived_pivot);
        out_claims += 1;
    }
    try testing.expectEqual(@as(usize, 2), out_claims);
}

test "claims about several pivots come out in the order the pivots are placed, not by name" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const crossings = [_]split_mod.Crossing{ crossing(0, 0, 4), crossing(1, 1, 4), crossing(2, 0, 5), crossing(3, 1, 5) };
    const sr = try oneClusterSplit(a, &.{ 6, 4, 5 }, 6, &.{ 0, 1 }, &crossings, &.{ standIn(0, 6, 4, &.{ 0, 1 }), standIn(2, 6, 5, &.{ 2, 3 }) });
    const outer_edges = [_]sketch.EdgePath{ outerPath(0, 6, 4), outerPath(2, 6, 5) };
    const outer = outerSketch(&outer_edges, &.{});
    const routed = [_]sketch.EdgePath{
        path(0, 10, 20, .{ .x = 3, .y = 1 }, .{ .x = 1, .y = 8 }),
        path(1, 11, 20, .{ .x = 4, .y = 1 }, .{ .x = 1, .y = 8 }),
        path(2, 10, 21, .{ .x = 3, .y = 1 }, .{ .x = 2, .y = 8 }),
        path(3, 11, 21, .{ .x = 4, .y = 1 }, .{ .x = 2, .y = 8 }),
    };
    const members = [_]rail_star.RailClaimMember{ pending(0, null, 20), pending(2, null, 21) };
    const claims = [_]rail_star.RailClaim{.{ .id = 7, .polarity = .out, .members = &members }};

    const got = try bridge_claims.rebuild(a, scene(sr, outer, &routed, &routed, &.{}, try placed(a, &.{ 11, 10, 20, 21 })), outerOnly(&claims));
    var pivots: [2]?sketch.NodeId = .{ null, null };
    var n: usize = 0;
    for (got) |claim| if (claim.polarity == .out) {
        pivots[n] = rail_star.check(claim).derived_pivot;
        n += 1;
    };
    try testing.expectEqual(@as(usize, 2), n);
    try testing.expectEqual(@as(?sketch.NodeId, 11), pivots[0]);
    try testing.expectEqual(@as(?sketch.NodeId, 10), pivots[1]);
}

test "a mixed survivor-and-bridge set rebuilds nothing once the bridge member is licence-tier" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const crossings = [_]split_mod.Crossing{crossing(0, 0, 1)};
    const sr = try oneClusterSplit(a, &.{ 0, 2, 3 }, 3, &.{1}, &crossings, &.{standIn(0, 0, 3, &.{0})});
    const outer_edges = [_]sketch.EdgePath{ outerPath(5, 0, 2), outerPath(0, 0, 3) };
    const sets = [_]bundle_mod.Bundle{.{ .origin = .fan_rail, .members = &.{ 5, 0 } }};
    const outer = outerSketch(&outer_edges, &sets);
    const final = [_]sketch.EdgePath{
        path(5, 10, 11, .{ .x = 3, .y = 1 }, .{ .x = 1, .y = 8 }),
        path(0, 10, 20, .{ .x = 3, .y = 1 }, .{ .x = 2, .y = 8 }),
    };

    const got = try bridge_bundle_sets.rebuildOuterSets(a, scene(sr, outer, &final, final[1..], &.{}, &.{}));
    try testing.expectEqual(@as(usize, 0), got.len);
}

test "missing routed bridge leaves the proven claim member unresolved" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const crossings = [_]split_mod.Crossing{ crossing(0, 0, 1), crossing(1, 0, 2) };
    const sr = try twoTargetSplit(a, &crossings, &.{ standIn(0, 0, 3, &.{0}), standIn(1, 0, 4, &.{1}) });
    const outer_edges = [_]sketch.EdgePath{ outerPath(0, 0, 3), outerPath(1, 0, 4) };
    const outer = outerSketch(&outer_edges, &.{});
    const routed = [_]sketch.EdgePath{path(0, 10, 20, .{ .x = 1, .y = 1 }, .{ .x = 1, .y = 8 })};
    const members = [_]rail_star.RailClaimMember{ pending(0, 10, null), pending(1, 10, null) };
    const claims = [_]rail_star.RailClaim{.{ .id = 9, .polarity = .out, .members = &members }};

    const got = try bridge_claims.rebuild(a, scene(sr, outer, &routed, &routed, &.{}, &.{}), outerOnly(&claims));
    try testing.expectEqual(@as(usize, 1), got.len);
    try testing.expectEqual(@as(rail_star.RailClaimId, 1), got[0].id);
    try testing.expectEqual(@as(usize, 2), got[0].members.len);
    const checked = rail_star.check(got[0]);
    try testing.expectEqual(@as(u32, 1), checked.derived_unresolved_members);
    try testing.expectEqual(@as(?sketch.NodeId, 10), checked.derived_pivot);
    try testing.expectEqual(@as(?rail_star.AttachmentSite, null), checked.derived_pi);
    try testing.expect(!checked.isValid());

    const sets = [_]bundle_mod.Bundle{.{ .origin = .fan_rail, .members = &.{ 0, 1 } }};
    var structural_outer = outer;
    structural_outer.sharing.bundles = &sets;
    try testing.expectEqual(
        @as(usize, 0),
        (try bridge_bundle_sets.rebuildOuterSets(a, scene(sr, structural_outer, &routed, &routed, &.{}, &.{}))).len,
    );
}

test "bridge-native claim uses exact final endpoint and site" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const crossings = [_]split_mod.Crossing{ crossing(0, 0, 1), crossing(1, 0, 1) };
    const sr = try twoTargetSplit(a, &crossings, &.{standIn(0, 0, 3, &.{ 0, 1 })});
    const outer_edges = [_]sketch.EdgePath{outerPath(0, 0, 3)};
    const outer = outerSketch(&outer_edges, &.{});
    const first = [_]sketch.Point{ .{ .x = 3, .y = 1 }, .{ .x = 3, .y = 5 }, .{ .x = 1, .y = 8 } };
    const second = [_]sketch.Point{ .{ .x = 3, .y = 1 }, .{ .x = 3, .y = 5 }, .{ .x = 2, .y = 8 } };
    const routed = [_]sketch.EdgePath{ routedPath(0, 10, 20, &first), routedPath(1, 10, 21, &second) };

    const got = try bridge_claims.rebuild(a, scene(sr, outer, &routed, &routed, &.{}, &.{}), outerOnly(&.{}));
    try testing.expectEqual(@as(usize, 1), got.len);
    try testing.expectEqual(@as(rail_star.RailClaimId, 1), got[0].id);
    try testing.expectEqualSlices(sketch.EdgeId, &.{ 0, 1 }, &.{ got[0].members[0].edge, got[0].members[1].edge });
    const native = rail_star.check(got[0]);
    try testing.expectEqual(@as(?sketch.NodeId, 10), native.derived_pivot);
    try testing.expectEqual(@as(sketch.NodeId, 10), native.derived_pi.?.node);
    try testing.expectEqual(sketch.Dir4.south, native.derived_pi.?.side);
    try testing.expectEqual(@as(u32, 3), native.derived_pi.?.offset);
    try testing.expect(native.isValid());
}

test "bridge-native claims reject empty paths and immediate divergence" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const crossings = [_]split_mod.Crossing{ crossing(0, 0, 1), crossing(1, 0, 1) };
    const sr = try twoTargetSplit(a, &crossings, &.{standIn(0, 0, 3, &.{ 0, 1 })});
    const outer_edges = [_]sketch.EdgePath{outerPath(0, 0, 3)};
    const outer = outerSketch(&outer_edges, &.{});
    const empty = [_]sketch.EdgePath{
        path(0, 10, 20, .{ .x = 3, .y = 1 }, .{ .x = 1, .y = 8 }),
        path(1, 10, 21, .{ .x = 3, .y = 1 }, .{ .x = 2, .y = 8 }),
    };
    try testing.expectEqual(@as(usize, 0), (try bridge_claims.rebuild(a, scene(sr, outer, &empty, &empty, &.{}, &.{}), outerOnly(&.{}))).len);

    const left = [_]sketch.Point{ .{ .x = 3, .y = 1 }, .{ .x = 2, .y = 1 }, .{ .x = 1, .y = 8 } };
    const right = [_]sketch.Point{ .{ .x = 3, .y = 1 }, .{ .x = 4, .y = 1 }, .{ .x = 5, .y = 8 } };
    const divergent = [_]sketch.EdgePath{ routedPath(0, 10, 20, &left), routedPath(1, 10, 21, &right) };
    try testing.expectEqual(@as(usize, 0), (try bridge_claims.rebuild(a, scene(sr, outer, &divergent, &divergent, &.{}, &.{}), outerOnly(&.{}))).len);
}

test "bridge-native fan-in requires a genuine shared suffix" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const crossings = [_]split_mod.Crossing{ crossing(0, 0, 1), crossing(1, 0, 1) };
    const sr = try twoTargetSplit(a, &crossings, &.{standIn(0, 0, 3, &.{ 0, 1 })});
    const outer_edges = [_]sketch.EdgePath{outerPath(0, 0, 3)};
    const outer = outerSketch(&outer_edges, &.{});
    const first = [_]sketch.Point{ .{ .x = 1, .y = 1 }, .{ .x = 3, .y = 5 }, .{ .x = 3, .y = 8 } };
    const second = [_]sketch.Point{ .{ .x = 5, .y = 1 }, .{ .x = 3, .y = 5 }, .{ .x = 3, .y = 8 } };
    const routed = [_]sketch.EdgePath{ routedPath(0, 20, 10, &first), routedPath(1, 21, 10, &second) };
    const got = try bridge_claims.rebuild(a, scene(sr, outer, &routed, &routed, &.{}, &.{}), outerOnly(&.{}));
    try testing.expectEqual(@as(usize, 1), got.len);
    try testing.expectEqual(rail_star.RailPolarity.in, got[0].polarity);
    try testing.expect(rail_star.check(got[0]).isValid());
}
