const std = @import("std");
const testing = std.testing;
const sg = @import("../sem_graph.zig");
const pb = @import("../base/ledger.zig");
const sugiyama = @import("sugiyama.zig");
const fan = @import("fan.zig");
const gap_rows = @import("gap_rows.zig");
const pack_mod = @import("gap_rows_pack.zig");
const port_plan = @import("port_plan.zig");
const flt = @import("fan_lanes_test.zig");

const Geom = flt.Geom;
const Claim = gap_rows.Claim;

fn pack(a: std.mem.Allocator, raw: []const Claim, posts: []const gap_rows.Post, bases: []const u32) !gap_rows.Ledger {
    return pack_mod.pack(a, raw, posts, bases, &.{});
}

fn claim(gap: u32, lo: i32, hi: i32, kind: gap_rows.Kind) Claim {
    return .{ .gap = gap, .lo = lo, .hi = hi, .kind = kind };
}

fn rowOf(ledger: gap_rows.Ledger, lo: i32) i32 {
    for (ledger.claims) |c| if (c.lo == lo) return c.row;
    @panic("claim not found");
}

test "spans separated by one blank cell share a row; abutting spans do not" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const bases = [_]u32{2};

    const apart = [_]Claim{ claim(0, 7, 13, .fan_in), claim(0, 15, 36, .fan_in) };
    const l1 = try pack(a, &apart, &.{}, &bases);
    try testing.expectEqual(@as(u32, 1), l1.gaps[0].rows_used);
    try testing.expectEqual(rowOf(l1, 7), rowOf(l1, 15));

    const abutting = [_]Claim{ claim(0, 7, 14, .fan_in), claim(0, 15, 36, .fan_in) };
    const l2 = try pack(a, &abutting, &.{}, &bases);
    try testing.expectEqual(@as(u32, 2), l2.gaps[0].rows_used);
    try testing.expect(rowOf(l2, 7) != rowOf(l2, 15));
}

test "pack row precedence: arrivals sit nearer the target, stems wait for foreign taps, cycles fall back to left-endpoint order" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const bases = [_]u32{2};
    const At = struct { lo: i32, row: i32 };
    const Row = struct { claims: []const Claim, rows: []const At = &.{}, rows_used: ?u32 = null, extra: ?u32 = null };
    const rows = [_]Row{
        // An arrival rail stacks nearer the target than the departure rail it conflicts with.
        .{ .claims = &.{ claim(0, 0, 20, .fan_out), claim(0, 5, 25, .fan_in) }, .rows = &.{ .{ .lo = 5, .row = 0 }, .{ .lo = 0, .row = 1 } }, .extra = 2 },
        // A rail whose stem column is a foreign tap's column sits where that tap ends before the junction.
        .{ .claims = &.{
            .{ .gap = 0, .lo = 0, .hi = 10, .kind = .fan_in, .stems = &.{10}, .taps = &.{ 0, 10 } },
            .{ .gap = 0, .lo = 10, .hi = 30, .kind = .fan_in, .stems = &.{30}, .taps = &.{ 10, 30 } },
        }, .rows = &.{ .{ .lo = 0, .row = 0 }, .{ .lo = 10, .row = 1 } } },
        .{ .claims = &.{
            .{ .gap = 0, .lo = 0, .hi = 10, .kind = .fan_out, .stems = &.{10}, .taps = &.{ 0, 10 } },
            .{ .gap = 0, .lo = 10, .hi = 30, .kind = .fan_out, .stems = &.{30}, .taps = &.{ 10, 30 } },
        }, .rows = &.{ .{ .lo = 0, .row = 1 }, .{ .lo = 10, .row = 0 } } },
        // A precedence cycle falls back to left-endpoint order.
        .{ .claims = &.{
            .{ .gap = 0, .lo = 0, .hi = 20, .kind = .fan_in, .stems = &.{0}, .taps = &.{ 0, 20 } },
            .{ .gap = 0, .lo = 0, .hi = 20, .kind = .fan_in, .stems = &.{20}, .taps = &.{ 0, 20 } },
        }, .rows_used = 2 },
        // A run arriving down a column another run departs from sits nearer the target.
        .{ .claims = &.{
            .{ .gap = 0, .lo = 30, .hi = 59, .kind = .corridor_entry, .end = .entry, .stems = &.{51}, .taps = &.{59} },
            .{ .gap = 0, .lo = 51, .hi = 71, .kind = .fan_out, .stems = &.{71}, .taps = &.{51} },
        }, .rows = &.{ .{ .lo = 51, .row = 0 }, .{ .lo = 30, .row = 1 } } },
        // A fan-OUT run whose span holds another fan-OUT's taps sits nearer the source.
        .{ .claims = &.{
            .{ .gap = 0, .lo = 8, .hi = 46, .kind = .fan_out, .stems = &.{46}, .taps = &.{8} },
            .{ .gap = 0, .lo = 28, .hi = 70, .kind = .fan_out, .stems = &.{ 50, 50 }, .taps = &.{ 28, 70 } },
            .{ .gap = 0, .lo = 52, .hi = 92, .kind = .fan_out, .stems = &.{52}, .taps = &.{92} },
        }, .rows = &.{ .{ .lo = 28, .row = 0 }, .{ .lo = 8, .row = 1 }, .{ .lo = 52, .row = 1 } }, .extra = 2 },
        .{ .claims = &.{
            .{ .gap = 0, .lo = 8, .hi = 92, .kind = .fan_in, .stems = &.{50}, .taps = &.{ 8, 92 } },
            .{ .gap = 0, .lo = 28, .hi = 70, .kind = .fan_in, .stems = &.{40}, .taps = &.{ 28, 70 } },
        }, .rows = &.{ .{ .lo = 8, .row = 0 }, .{ .lo = 28, .row = 1 } } },
    };
    for (rows) |row| {
        const ledger = try pack(a, row.claims, &.{}, &bases);
        for (row.rows) |at| try testing.expectEqual(at.row, rowOf(ledger, at.lo));
        if (row.rows_used) |n| try testing.expectEqual(n, ledger.gaps[0].rows_used);
        if (row.extra) |n| try testing.expectEqual(n, ledger.extraRows(0));
    }
}

test "a run with no decorated end keeps the base row only when no claim or post shares a column with it" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const bases = [_]u32{2};
    var alone = [_]Claim{claim(0, 0, 10, .run)};
    alone[0].base_ok = true;
    const l1 = try pack(a, &alone, &.{}, &bases);
    try testing.expectEqual(@as(i32, -1), rowOf(l1, 0));
    try testing.expectEqual(@as(u32, 0), l1.extraRows(0));

    const posts = [_]gap_rows.Post{.{ .gap = 0, .x = 5 }};
    const l2 = try pack(a, &alone, &posts, &bases);
    try testing.expectEqual(@as(i32, 0), rowOf(l2, 0));
    try testing.expectEqual(@as(u32, 1), l2.extraRows(0));

    var crowded = [_]Claim{ claim(0, 0, 10, .run), claim(0, 8, 30, .fan_in) };
    crowded[0].base_ok = true;
    const l3 = try pack(a, &crowded, &.{}, &bases);
    try testing.expect(rowOf(l3, 0) >= 0);
}

test "rows the base spacing already holds cost nothing" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const bases = [_]u32{4};
    const claims = [_]Claim{ claim(0, 0, 10, .run), claim(0, 5, 15, .run), claim(0, 8, 20, .run) };
    const l = try pack(a, &claims, &.{}, &bases);
    try testing.expectEqual(@as(u32, 3), l.gaps[0].rows_used);
    try testing.expectEqual(@as(u32, 1), l.extraRows(0));
}

test "fans of one class sharing a column fuse into one claim; other classes stay apart" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const bases = [_]u32{2};
    var fused = [_]Claim{ claim(0, 0, 20, .fan_in), claim(0, 0, 20, .fan_in) };
    fused[0].fuse = 0;
    fused[1].fuse = 0;
    const l1 = try pack(a, &fused, &.{}, &bases);
    try testing.expectEqual(@as(usize, 1), l1.claims.len);
    try testing.expectEqual(@as(u32, 1), l1.gaps[0].rows_used);

    var apart = [_]Claim{ claim(0, 0, 20, .fan_in), claim(0, 0, 20, .fan_in) };
    apart[0].fuse = 0;
    apart[1].fuse = 1;
    const l2 = try pack(a, &apart, &.{}, &bases);
    try testing.expectEqual(@as(usize, 2), l2.claims.len);
    try testing.expectEqual(@as(u32, 2), l2.gaps[0].rows_used);
}

fn port(node: sg.NodeId, side: @import("../sketch.zig").Dir4, offset: u32) @import("../sketch.zig").Port {
    return .{ .node = node, .side = side, .offset = offset };
}

test "four disjoint realized rails share one row and the gap is rail, run, head" {
    const a = testing.allocator;
    var nodes = [_]sugiyama.LayerNode{
        .{ .real = 0 }, .{ .real = 1 }, .{ .real = 2 },
        .{ .real = 3 }, .{ .real = 4 }, .{ .real = 5 },
        .{ .real = 6 },
    };
    var row0 = [_]u32{ 0, 1, 2 };
    var row1 = [_]u32{ 3, 4, 5, 6 };
    var layers = [_][]u32{ &row0, &row1 };
    var edges = [_]sugiyama.LayerEdge{
        .{ .from = 0, .to = 3, .reversed = false, .edge = 0 },
        .{ .from = 0, .to = 4, .reversed = false, .edge = 1 },
        .{ .from = 1, .to = 4, .reversed = false, .edge = 2 },
        .{ .from = 1, .to = 5, .reversed = false, .edge = 3 },
        .{ .from = 2, .to = 5, .reversed = false, .edge = 4 },
        .{ .from = 2, .to = 6, .reversed = false, .edge = 5 },
    };
    var reversed = [_]sg.EdgeId{};
    const lg = flt.mkLg(&nodes, &layers, &edges, &reversed);
    const geom = [_]Geom{
        .{ .x = 10, .w = 3 }, .{ .x = 28, .w = 3 }, .{ .x = 46, .w = 3 },
        .{ .x = 1, .w = 3 },  .{ .x = 19, .w = 3 }, .{ .x = 37, .w = 3 },
        .{ .x = 55, .w = 3 },
    };
    var ad_members = [_]pb.EdgeId{ 1, 2 };
    var rs_members = [_]pb.EdgeId{ 3, 4 };
    var selected = [_]pb.SelectedBundle{
        .{ .id = 0, .candidate_bundle = 0, .members = &ad_members },
        .{ .id = 1, .candidate_bundle = 1, .members = &rs_members },
    };
    const ind: pb.MembershipDisposition = .{ .independent = .{ .candidate_bundle = 9, .reason = .not_selected } };
    var memberships = [_]pb.RealizedEdgeMembership{
        .{ .edge = 0, .source = ind, .target = null },
        .{ .edge = 1, .source = ind, .target = .{ .selected = 0 } },
        .{ .edge = 2, .source = ind, .target = .{ .selected = 0 } },
        .{ .edge = 3, .source = ind, .target = .{ .selected = 1 } },
        .{ .edge = 4, .source = ind, .target = .{ .selected = 1 } },
        .{ .edge = 5, .source = ind, .target = null },
    };
    const bundles: pb.RealizedBundles = .{ .selected_bundles = &selected, .memberships = &memberships };
    const plan_edges = [_]port_plan.EdgePorts{
        .{ .edge = 0, .source = port(0, .south, 0), .target = port(3, .north, 1), .source_ordinal = 0, .target_ordinal = 0 },
        .{ .edge = 1, .source = port(0, .south, 2), .target = port(4, .north, 1), .source_ordinal = 1, .target_ordinal = 0 },
        .{ .edge = 2, .source = port(1, .south, 0), .target = port(4, .north, 1), .source_ordinal = 0, .target_ordinal = 0 },
        .{ .edge = 3, .source = port(1, .south, 2), .target = port(5, .north, 1), .source_ordinal = 1, .target_ordinal = 0 },
        .{ .edge = 4, .source = port(2, .south, 0), .target = port(5, .north, 1), .source_ordinal = 0, .target_ordinal = 0 },
        .{ .edge = 5, .source = port(2, .south, 2), .target = port(6, .north, 1), .source_ordinal = 1, .target_ordinal = 0 },
    };
    const plan: port_plan.Plan = .{ .edges = &plan_edges };

    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const aa = arena.allocator();
    const graph = try flt.mkGraph(aa, &edges);
    const fans = try fan.detect(aa, graph, lg);
    const bases = [_]u32{2};
    const ledger = try flt.buildPiece(aa, graph, lg, &geom, fans, bundles, plan, &bases, &.{}, &.{});

    try testing.expectEqual(@as(usize, 4), ledger.claims.len);
    for (ledger.claims) |c| try testing.expectEqual(@as(i32, 0), c.row);
    try testing.expectEqual(@as(u32, 1), ledger.gaps[0].rows_used);
    try testing.expectEqual(@as(u32, 1), ledger.extraRows(0));
    try testing.expectEqual(@as(?i32, 0), ledger.rowOfFan(4, .in, 0));
    try testing.expectEqual(@as(?i32, 0), ledger.rowOfFan(5, .in, 0));
    try testing.expectEqual(@as(?i32, null), ledger.rowOfFan(0, .out, 0));
    try testing.expectEqual(@as(u32, 1), ledger.laneOfEdge(0, .exit));
    try testing.expectEqual(@as(u32, 1), ledger.laneOfEdge(5, .exit));
}

test "a skip edge claims one row in the gap above its target layer, a plain chain claims none" {
    const a = testing.allocator;
    var nodes = [_]sugiyama.LayerNode{
        .{ .real = 0 }, .{ .real = 1 }, .{ .real = 2 }, .{ .real = 3 }, .{ .virtual = .{ .edge = 2, .index = 0 } },
    };
    var row0 = [_]u32{ 0, 3 };
    var row1 = [_]u32{ 1, 4 };
    var row2 = [_]u32{2};
    var layers = [_][]u32{ &row0, &row1, &row2 };
    var edges = [_]sugiyama.LayerEdge{
        .{ .from = 0, .to = 1, .reversed = false, .edge = 0 },
        .{ .from = 1, .to = 2, .reversed = false, .edge = 1 },
        .{ .from = 3, .to = 4, .reversed = false, .edge = 2 },
        .{ .from = 4, .to = 2, .reversed = false, .edge = 2 },
    };
    var reversed = [_]sg.EdgeId{};
    const lg = flt.mkLg(&nodes, &layers, &edges, &reversed);
    const geom = [_]Geom{ .{ .x = 0, .w = 3 }, .{ .x = 0, .w = 3 }, .{ .x = 0, .w = 3 }, .{ .x = 20, .w = 3 }, .{ .x = 21, .w = 1 } };
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const aa = arena.allocator();
    var graph_edges = [_]sg.Edge{
        .{ .id = 0, .from = 0, .to = 1, .kind = .solid, .arrow_from = .none, .arrow_to = .filled, .label = null },
        .{ .id = 1, .from = 1, .to = 2, .kind = .solid, .arrow_from = .none, .arrow_to = .filled, .label = null },
        .{ .id = 2, .from = 3, .to = 2, .kind = .solid, .arrow_from = .none, .arrow_to = .filled, .label = null },
    };
    const graph: sg.SemGraph = .{ .direction = .TD, .nodes = &.{}, .edges = &graph_edges, .clusters = &.{}, .classes = &.{}, .arena = null };
    const bases = [_]u32{ 2, 2 };
    const ledger = try flt.buildPiece(aa, graph, lg, &geom, &.{}, .{}, .{}, &bases, &.{}, &.{});
    try testing.expectEqual(@as(u32, 0), ledger.extraRows(0));
    try testing.expectEqual(@as(u32, 1), ledger.extraRows(1));
    try testing.expectEqual(@as(?i32, 0), ledger.rowOfEdge(2, .exit));
    try testing.expectEqual(@as(?i32, null), ledger.rowOfEdge(2, .entry));

    var plain_edges = [_]sugiyama.LayerEdge{ edges[0], edges[1] };
    var plain_row0 = [_]u32{0};
    var plain_row1 = [_]u32{1};
    var plain_layers = [_][]u32{ &plain_row0, &plain_row1, &row2 };
    const plain_lg = flt.mkLg(nodes[0..3], &plain_layers, &plain_edges, &reversed);
    const plain_graph: sg.SemGraph = .{ .direction = .TD, .nodes = &.{}, .edges = graph_edges[0..2], .clusters = &.{}, .classes = &.{}, .arena = null };
    const plain = try flt.buildPiece(aa, plain_graph, plain_lg, geom[0..3], &.{}, .{}, .{}, &bases, &.{}, &.{});
    try testing.expectEqual(@as(u32, 0), plain.extraRows(0));
    try testing.expectEqual(@as(u32, 0), plain.extraRows(1));
}

test "an offset decorated terminal claims one row; a column-aligned or undecorated one claims none" {
    const a = testing.allocator;
    var nodes = [_]sugiyama.LayerNode{ .{ .real = 0 }, .{ .real = 1 } };
    var row0 = [_]u32{0};
    var row1 = [_]u32{1};
    var layers = [_][]u32{ &row0, &row1 };
    var edges = [_]sugiyama.LayerEdge{.{ .from = 0, .to = 1, .reversed = false, .edge = 0 }};
    var reversed = [_]sg.EdgeId{};
    const lg = flt.mkLg(&nodes, &layers, &edges, &reversed);
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const aa = arena.allocator();
    const bases = [_]u32{2};

    const offset_geom = [_]Geom{ .{ .x = 0, .w = 10 }, .{ .x = 20, .w = 10 } };
    const decorated = try flt.mkGraph(aa, &edges);
    const l1 = try flt.buildPiece(aa, decorated, lg, &offset_geom, &.{}, .{}, .{}, &bases, &.{}, &.{});
    try testing.expectEqual(@as(u32, 1), l1.extraRows(0));
    try testing.expectEqual(@as(u32, 1), l1.laneOfEdge(0, .exit));

    const aligned_geom = [_]Geom{ .{ .x = 0, .w = 10 }, .{ .x = 0, .w = 10 } };
    const l2 = try flt.buildPiece(aa, decorated, lg, &aligned_geom, &.{}, .{}, .{}, &bases, &.{}, &.{});
    try testing.expectEqual(@as(u32, 0), l2.extraRows(0));
    try testing.expectEqual(@as(u32, 0), l2.laneOfEdge(0, .exit));

    var bare = try flt.mkGraph(aa, &edges);
    @constCast(bare.edges)[0].arrow_to = .none;
    const l3 = try flt.buildPiece(aa, bare, lg, &offset_geom, &.{}, .{}, .{}, &bases, &.{}, &.{});
    try testing.expectEqual(@as(u32, 0), l3.extraRows(0));
    try testing.expectEqual(@as(?i32, -1), l3.rowOfEdge(0, .exit));
    _ = &bare;
}

test "a labelled edge claims the rows its label needs on its own run: run, label, run and each head" {
    const a = testing.allocator;
    var nodes = [_]sugiyama.LayerNode{ .{ .real = 0 }, .{ .real = 1 } };
    var row0 = [_]u32{0};
    var row1 = [_]u32{1};
    var layers = [_][]u32{ &row0, &row1 };
    var edges = [_]sugiyama.LayerEdge{.{ .from = 0, .to = 1, .reversed = false, .edge = 0 }};
    var reversed = [_]sg.EdgeId{};
    const lg = flt.mkLg(&nodes, &layers, &edges, &reversed);
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const aa = arena.allocator();
    const aligned = [_]Geom{ .{ .x = 0, .w = 10 }, .{ .x = 0, .w = 10 } };
    const offset = [_]Geom{ .{ .x = 0, .w = 10 }, .{ .x = 20, .w = 10 } };
    const cases = [_]struct { dir: sg.Direction, base: u32, from: sg.ArrowEnd, to: sg.ArrowEnd, geom: []const Geom, gap: u32, lane: u32 }{
        .{ .dir = .TD, .base = 2, .from = .none, .to = .filled, .geom = &aligned, .gap = 4, .lane = 0 },
        .{ .dir = .TD, .base = 2, .from = .none, .to = .none, .geom = &aligned, .gap = 3, .lane = 0 },
        .{ .dir = .TD, .base = 2, .from = .filled, .to = .filled, .geom = &aligned, .gap = 5, .lane = 0 },
        .{ .dir = .TD, .base = 2, .from = .none, .to = .filled, .geom = &offset, .gap = 5, .lane = 3 },
        .{ .dir = .LR, .base = 4, .from = .none, .to = .filled, .geom = &aligned, .gap = 8, .lane = 0 },
    };
    for (cases) |c| {
        var graph = try flt.mkGraph(aa, &edges);
        const e = &@constCast(graph.edges)[0];
        e.label = "carry";
        e.arrow_from = c.from;
        e.arrow_to = c.to;
        graph.direction = c.dir;
        const bases = [_]u32{c.base};
        const ledger = try flt.buildPiece(aa, graph, lg, c.geom, &.{}, .{}, .{}, &bases, &.{}, &.{});
        try testing.expectEqual(c.gap, c.base + ledger.extraRows(0));
        try testing.expectEqual(c.lane, ledger.laneOfEdge(0, .exit));
    }
}

test "a straight unlabelled edge with a head at each end claims one shaft row between its heads" {
    const a = testing.allocator;
    var nodes = [_]sugiyama.LayerNode{ .{ .real = 0 }, .{ .real = 1 } };
    var row0 = [_]u32{0};
    var row1 = [_]u32{1};
    var layers = [_][]u32{ &row0, &row1 };
    var edges = [_]sugiyama.LayerEdge{.{ .from = 0, .to = 1, .reversed = false, .edge = 0 }};
    var reversed = [_]sg.EdgeId{};
    const lg = flt.mkLg(&nodes, &layers, &edges, &reversed);
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const aa = arena.allocator();
    const aligned = [_]Geom{ .{ .x = 0, .w = 10 }, .{ .x = 0, .w = 10 } };
    const cases = [_]struct { from: sg.ArrowEnd, to: sg.ArrowEnd, gap: u32 }{
        .{ .from = .none, .to = .filled, .gap = 2 },
        .{ .from = .filled, .to = .filled, .gap = 3 },
        .{ .from = .circle, .to = .circle, .gap = 3 },
    };
    for (cases) |c| {
        const graph = try flt.mkGraph(aa, &edges);
        const e = &@constCast(graph.edges)[0];
        e.arrow_from = c.from;
        e.arrow_to = c.to;
        const bases = [_]u32{2};
        const ledger = try flt.buildPiece(aa, graph, lg, &aligned, &.{}, .{}, .{}, &bases, &.{}, &.{});
        try testing.expectEqual(c.gap, 2 + ledger.extraRows(0));
    }
}

test "a labeled fan claims its rail row and one label band however many members carry labels; an unlabeled fan claims one row" {
    const a = testing.allocator;
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const aa = arena.allocator();
    var nodes = [_]sugiyama.LayerNode{ .{ .real = 0 }, .{ .real = 1 }, .{ .real = 2 }, .{ .real = 3 } };
    var row0 = [_]u32{0};
    var row1 = [_]u32{ 1, 2, 3 };
    var layers = [_][]u32{ &row0, &row1 };
    var edges = [_]sugiyama.LayerEdge{
        .{ .from = 0, .to = 1, .reversed = false, .edge = 0 },
        .{ .from = 0, .to = 2, .reversed = false, .edge = 1 },
        .{ .from = 0, .to = 3, .reversed = false, .edge = 2 },
    };
    var reversed = [_]sg.EdgeId{};
    const lg = flt.mkLg(&nodes, &layers, &edges, &reversed);
    const geom = [_]Geom{ .{ .x = 10, .w = 3 }, .{ .x = 0, .w = 3 }, .{ .x = 10, .w = 3 }, .{ .x = 20, .w = 3 } };
    const graph = try flt.mkGraph(aa, &edges);
    const bases = [_]u32{2};
    // No labels, one labeled member, then all three labeled.
    for ([_][3]u32{ .{ 0, 0, 0 }, .{ 3, 0, 0 }, .{ 3, 3, 3 } }) |widths| {
        var peers = [_]fan.FanEdge{
            .{ .edge_id = 0, .peer_idx = 1, .role = .leftmost, .label_width = widths[0] },
            .{ .edge_id = 1, .peer_idx = 2, .role = .center, .label_width = widths[1] },
            .{ .edge_id = 2, .peer_idx = 3, .role = .rightmost, .label_width = widths[2] },
        };
        const labeled = widths[0] != 0;
        const fans = [_]fan.Fan{.{ .direction = .out, .pivot_idx = 0, .source_layer = 0, .peers = &peers, .labeled = labeled }};
        const ledger = try flt.buildPiece(aa, graph, lg, &geom, &fans, .{}, .{}, &bases, &.{}, &.{});
        try testing.expectEqual(if (labeled) fan.LABEL_RUN_EXTRA_ROWS else 1, ledger.gaps[0].rows_used);
    }
}

test "two unlabeled duplicate arrows claim one fan row and no detour band" {
    const a = testing.allocator;
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const aa = arena.allocator();
    var nodes = [_]sugiyama.LayerNode{ .{ .real = 0 }, .{ .real = 1 } };
    var row0 = [_]u32{0};
    var row1 = [_]u32{1};
    var layers = [_][]u32{ &row0, &row1 };
    var edges = [_]sugiyama.LayerEdge{
        .{ .from = 0, .to = 1, .reversed = false, .edge = 0 },
        .{ .from = 0, .to = 1, .reversed = false, .edge = 1 },
    };
    var reversed = [_]sg.EdgeId{};
    const lg = flt.mkLg(&nodes, &layers, &edges, &reversed);
    const geom = [_]Geom{ .{ .x = 3, .w = 5 }, .{ .x = 3, .w = 5 } };
    const graph = try flt.mkGraph(aa, &edges);
    var peers = [_]fan.FanEdge{
        .{ .edge_id = 0, .peer_idx = 1, .role = .leftmost, .shared = false },
        .{ .edge_id = 1, .peer_idx = 1, .role = .rightmost, .shared = false },
    };
    const fans = [_]fan.Fan{.{ .direction = .out, .pivot_idx = 0, .source_layer = 0, .peers = &peers }};
    const plan_edges = [_]port_plan.EdgePorts{
        .{ .edge = 0, .source = port(0, .south, 1), .target = port(1, .north, 1), .source_ordinal = 0, .target_ordinal = 0 },
        .{ .edge = 1, .source = port(0, .south, 3), .target = port(1, .north, 3), .source_ordinal = 1, .target_ordinal = 1 },
    };
    const plan: port_plan.Plan = .{ .edges = &plan_edges };
    const bases = [_]u32{2};
    const ledger = try flt.buildPiece(aa, graph, lg, &geom, &fans, .{}, plan, &bases, &.{}, &.{});

    try testing.expectEqual(@as(usize, 1), ledger.claims.len);
    try testing.expectEqual(@as(u32, 1), ledger.gaps[0].rows_used);
}

test "a discharged edge claims no gap row" {
    const a = testing.allocator;
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const aa = arena.allocator();
    var nodes = [_]sugiyama.LayerNode{ .{ .real = 0 }, .{ .real = 1 }, .{ .real = 2 } };
    var row0 = [_]u32{0};
    var row1 = [_]u32{ 1, 2 };
    var layers = [_][]u32{ &row0, &row1 };
    var edges = [_]sugiyama.LayerEdge{
        .{ .from = 0, .to = 1, .reversed = false, .edge = 0 },
        .{ .from = 0, .to = 2, .reversed = false, .edge = 1 },
    };
    var reversed = [_]sg.EdgeId{};
    const lg = flt.mkLg(&nodes, &layers, &edges, &reversed);
    const geom = [_]Geom{ .{ .x = 10, .w = 3 }, .{ .x = 0, .w = 3 }, .{ .x = 20, .w = 3 } };
    const graph = try flt.mkGraph(aa, &edges);
    const ind: pb.MembershipDisposition = .{ .independent = .{ .candidate_bundle = 0, .reason = .not_selected } };
    const memberships = [_]pb.RealizedEdgeMembership{
        .{ .edge = 0, .source = ind, .target = null },
        .{ .edge = 1, .source = ind, .target = null },
    };
    const discharged: pb.RealizedBundles = .{ .memberships = &memberships, .discharged = &.{1} };
    const rows = try flt.buildPiece(aa, graph, lg, &geom, &.{}, discharged, .{}, &.{2}, &.{}, &.{});
    try testing.expectEqual(@as(usize, 1), rows.claims.len);
    for (rows.claims) |c| try testing.expect(std.mem.indexOfScalar(pb.EdgeId, c.edges, 1) == null);
}

test "a route past a box stacked under its source claims its entry in the sub-gap above that box" {
    const a = testing.allocator;
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const aa = arena.allocator();
    var nodes = [_]sugiyama.LayerNode{ .{ .real = 0 }, .{ .real = 1 }, .{ .real = 2 } };
    var row0 = [_]u32{ 0, 1 };
    var row1 = [_]u32{2};
    var layers = [_][]u32{ &row0, &row1 };
    var edges = [_]sugiyama.LayerEdge{.{ .from = 0, .to = 2, .reversed = false, .edge = 0 }};
    var reversed = [_]sg.EdgeId{};
    const lg = flt.mkLg(&nodes, &layers, &edges, &reversed);
    const geom = [_]Geom{ .{ .x = 20, .w = 21, .y = 0, .h = 3 }, .{ .x = 25, .w = 11, .y = 6, .h = 3 }, .{ .x = 0, .w = 11, .y = 0, .h = 3 } };
    const graph = try flt.mkGraph(aa, &edges);
    const bases = [_]u32{2};
    const ledger = try flt.buildPiece(aa, graph, lg, &geom, &.{}, .{}, .{}, &bases, &.{}, &.{});
    try testing.expectEqual(@as(usize, 1), ledger.sub_gaps.len);
    try testing.expectEqual(@as(u32, 1), ledger.sub_gaps[0].gap);
    try testing.expectEqual(@as(u32, 3), ledger.sub_gaps[0].base);
    const entry = ledger.claimOfEdge(0, .entry).?;
    try testing.expectEqual(@as(u32, 1), entry.gap);
    try testing.expectEqual(@as(i32, -1), entry.row);
    try testing.expectEqual(@as(u32, 0), ledger.laneOfEdge(0, .entry));
    try testing.expectEqual(gap_rows.Kind.corridor_entry, entry.kind);
    try testing.expectEqual(@as(?i32, null), ledger.rowOfEdge(0, .exit));
    try testing.expectEqual(@as(u32, 0), ledger.extraRows(0));
    try testing.expectEqual(@as(u32, 0), ledger.extraRows(1));

    const departures = [_]sg.NodeId{0};
    const with = try flt.buildPiece(aa, graph, lg, &geom, &.{}, .{}, .{}, &bases, &.{}, &departures);
    try testing.expectEqual(@as(u32, 1), with.extraRows(0));
    var found = false;
    for (with.claims) |c| if (c.kind == .bridge_return and c.gap == 0) {
        found = true;
    };
    try testing.expect(found);
}

test "an RL piece claims its offset jogs in the gap beside the target" {
    const a = testing.allocator;
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const aa = arena.allocator();
    var nodes = [_]sugiyama.LayerNode{ .{ .real = 0 }, .{ .real = 1 } };
    var row0 = [_]u32{1};
    var row1 = [_]u32{0};
    var layers = [_][]u32{ &row0, &row1 };
    var edges = [_]sugiyama.LayerEdge{.{ .from = 0, .to = 1, .reversed = false, .edge = 0 }};
    var reversed = [_]sg.EdgeId{};
    const lg = flt.mkLg(&nodes, &layers, &edges, &reversed);
    const geom = [_]Geom{ .{ .x = 0, .w = 3 }, .{ .x = 20, .w = 3 } };
    var graph = try flt.mkGraph(aa, &edges);
    graph.direction = .RL;
    const bases = [_]u32{4};
    const ledger = try flt.buildPiece(aa, graph, lg, &geom, &.{}, .{}, .{}, &bases, &.{}, &.{});
    try testing.expectEqual(@as(?i32, 0), ledger.rowOfEdge(0, .exit));
    try testing.expectEqual(@as(u32, 1), ledger.gaps[0].rows_used);
    try testing.expectEqual(@as(u32, 0), ledger.extraRows(0));
}

test "a bridge into a drawn stand-in claims the arrival row, into a packing stand-in the base row, and the placement edges are proxies" {
    const a = testing.allocator;
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const aa = arena.allocator();
    var nodes = [_]sugiyama.LayerNode{ .{ .real = 0 }, .{ .real = 1 }, .{ .real = 2 } };
    var row0 = [_]u32{0};
    var row1 = [_]u32{ 1, 2 };
    var layers = [_][]u32{ &row0, &row1 };
    var edges = [_]sugiyama.LayerEdge{
        .{ .from = 0, .to = 1, .reversed = false, .edge = 0 },
        .{ .from = 0, .to = 2, .reversed = false, .edge = 1 },
    };
    var reversed = [_]sg.EdgeId{};
    const lg = flt.mkLg(&nodes, &layers, &edges, &reversed);
    const geom = [_]Geom{ .{ .x = 20, .w = 5 }, .{ .x = 0, .w = 11 }, .{ .x = 40, .w = 11 } };
    const graph = try flt.mkGraph(aa, &edges);
    const bases = [_]u32{2};
    const supers = [_]gap_rows.Super{ .{ .node = 1, .drawn = true }, .{ .node = 2, .drawn = false } };
    const ledger = try flt.buildPiece(aa, graph, lg, &geom, &.{}, .{}, .{}, &bases, &supers, &.{});
    try testing.expectEqual(@as(?i32, -2), ledger.rowOfEdge(0, .exit));
    try testing.expectEqual(@as(?i32, -1), ledger.rowOfEdge(1, .exit));
    try testing.expectEqual(@as(u32, 0), ledger.laneOfEdge(0, .exit));
    try testing.expectEqual(@as(u32, 0), ledger.extraRows(0));
    try testing.expect(ledger.isProxy(0) and ledger.isProxy(1));
    for (ledger.claims) |c| try testing.expect(c.kind == .bridge_jog);
}

test "a sub-gap grows by the rows its packed claims need beyond the grid's" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const bases = [_]u32{ 2, 3 };
    var subs = [_]pack_mod.SubGap{.{ .gap = 1, .layer = 0, .top = 6, .far = 3, .base = 3 }};
    const claims = [_]Claim{ claim(1, 0, 10, .run), claim(1, 5, 20, .corridor_entry) };
    const l = try pack_mod.pack(a, &claims, &.{}, &bases, &subs);
    try testing.expectEqual(@as(u32, 2), l.gaps[1].rows_used);
    try testing.expectEqual(@as(u32, 1), l.extraRows(1));
}

test "a skip edge into a plain node joins the bridge band that ends on its port" {
    const a = testing.allocator;
    var nodes = [_]sugiyama.LayerNode{
        .{ .real = 0 }, .{ .real = 1 }, .{ .real = 2 }, .{ .virtual = .{ .edge = 4, .index = 0 } }, .{ .real = 4 },
    };
    var row0 = [_]u32{0};
    var row1 = [_]u32{ 1, 2, 3 };
    var row2 = [_]u32{4};
    var layers = [_][]u32{ &row0, &row1, &row2 };
    var edges = [_]sugiyama.LayerEdge{
        .{ .from = 0, .to = 1, .reversed = false, .edge = 0 },
        .{ .from = 0, .to = 2, .reversed = false, .edge = 1 },
        .{ .from = 1, .to = 4, .reversed = false, .edge = 2 },
        .{ .from = 2, .to = 4, .reversed = false, .edge = 3 },
        .{ .from = 0, .to = 3, .reversed = false, .edge = 4 },
        .{ .from = 3, .to = 4, .reversed = false, .edge = 4 },
    };
    var reversed = [_]sg.EdgeId{};
    const lg = flt.mkLg(&nodes, &layers, &edges, &reversed);
    const geom = [_]Geom{ .{ .x = 20, .w = 5 }, .{ .x = 0, .w = 11 }, .{ .x = 30, .w = 11 }, .{ .x = 50, .w = 1 }, .{ .x = 20, .w = 5 } };
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const aa = arena.allocator();
    var graph_edges = [_]sg.Edge{
        .{ .id = 0, .from = 0, .to = 1, .kind = .solid, .arrow_from = .none, .arrow_to = .filled, .label = null },
        .{ .id = 1, .from = 0, .to = 2, .kind = .solid, .arrow_from = .none, .arrow_to = .filled, .label = null },
        .{ .id = 2, .from = 1, .to = 4, .kind = .solid, .arrow_from = .none, .arrow_to = .filled, .label = null },
        .{ .id = 3, .from = 2, .to = 4, .kind = .solid, .arrow_from = .none, .arrow_to = .filled, .label = null },
        .{ .id = 4, .from = 0, .to = 4, .kind = .solid, .arrow_from = .none, .arrow_to = .filled, .label = null },
    };
    const graph: sg.SemGraph = .{ .direction = .TD, .nodes = &.{}, .edges = &graph_edges, .clusters = &.{}, .classes = &.{}, .arena = null };
    const bases = [_]u32{ 2, 2 };
    const supers = [_]gap_rows.Super{ .{ .node = 1, .drawn = true }, .{ .node = 2, .drawn = true } };
    const ledger = try flt.buildPiece(aa, graph, lg, &geom, &.{}, .{}, .{}, &bases, &supers, &.{});
    try testing.expectEqual(@as(?i32, -1), ledger.rowOfEdge(4, .exit));
    try testing.expectEqual(@as(u32, 0), ledger.extraRows(1));
    const exit = ledger.claimOfEdge(4, .exit).?;
    try testing.expect(exit.kind == .corridor_exit and exit.pin == -1);
    const band = ledger.claimOfEdge(2, .exit).?;
    try testing.expect(band.kind == .bridge_jog and band.row == -1);
    try testing.expectEqual(@as(usize, 2), band.edges.len);
    for (ledger.claims) |c| if (c.gap == 1) try testing.expectEqual(@as(i32, -1), c.row);
    try testing.expectEqual(@as(?i32, 0), ledger.rowOfEdge(4, .entry));
}

test "a placement edge that stands for two crossings into a plain node claims the base row across its frame" {
    const a = testing.allocator;
    var nodes = [_]sugiyama.LayerNode{ .{ .real = 0 }, .{ .real = 1 } };
    var row0 = [_]u32{0};
    var row1 = [_]u32{1};
    var layers = [_][]u32{ &row0, &row1 };
    var edges = [_]sugiyama.LayerEdge{.{ .from = 0, .to = 1, .reversed = false, .edge = 0 }};
    var reversed = [_]sg.EdgeId{};
    const lg = flt.mkLg(&nodes, &layers, &edges, &reversed);
    const geom = [_]Geom{ .{ .x = 0, .w = 16 }, .{ .x = 4, .w = 8 } };
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const aa = arena.allocator();
    const bases = [_]u32{2};
    const supers = [_]gap_rows.Super{.{ .node = 0, .drawn = true }};
    const declared = [_]sg.EdgeId{ 7, 9 };
    for ([_]u32{ 1, 2 }) |crossings| {
        var graph_edges = [_]sg.Edge{
            .{ .id = 0, .from = 0, .to = 1, .kind = .solid, .arrow_from = .none, .arrow_to = .none, .label = null, .stands_for = .forward_one_way, .stands_for_edges = declared[0..crossings] },
        };
        const graph: sg.SemGraph = .{ .direction = .TD, .nodes = &.{}, .edges = &graph_edges, .clusters = &.{}, .classes = &.{}, .arena = null };
        const ledger = try flt.buildPiece(aa, graph, lg, &geom, &.{}, .{}, .{}, &bases, &supers, &.{});
        try testing.expectEqual(@as(u32, 0), ledger.extraRows(0));
        if (crossings == 1) {
            try testing.expectEqual(@as(?Claim, null), ledger.claimOfEdge(0, .exit));
            try testing.expect(!ledger.gaps[0].base_used);
            continue;
        }
        const band = ledger.claimOfEdge(0, .exit).?;
        try testing.expect(band.kind == .bridge_jog and band.row == -1 and band.height == 1);
        try testing.expectEqual(@as(i32, 0), band.lo);
        try testing.expectEqual(@as(i32, 15), band.hi);
        try testing.expect(ledger.gaps[0].base_used);
    }
}

test "a denial takes an end label's room only on a boundary-crossing edge or in gaps counted in columns" {
    const census = @import("gap_rows_census.zig");
    const prim = @import("prim");
    const nodes = [_]sg.Node{
        .{ .id = 0, .raw_id = "A", .label = "A", .shape = .rect, .classes = &.{}, .cluster = null },
        .{ .id = 1, .raw_id = "B", .label = "B", .shape = .rect, .classes = &.{}, .cluster = null },
    };
    var plain: sg.Edge = .{ .id = 0, .from = 0, .to = 1, .kind = .solid, .arrow_from = .none, .arrow_to = .open, .label = null };
    const end_labels = [_]prim.EndLabels{.{ .{ .node = 0, .text = "1" }, null }};
    const edges = [_]sg.Edge{plain};
    for ([_]sg.Direction{ .TD, .BT, .LR, .RL }) |d| {
        const g: sg.SemGraph = .{ .direction = d, .nodes = &nodes, .edges = &edges, .clusters = &.{}, .classes = &.{}, .end_labels = &end_labels, .arena = null };
        var c: census.Census = .{ .graph = g, .lg = undefined, .geom = &.{}, .plan = undefined, .sub_gaps = &.{}, .supers = &.{}, .departures = &.{}, .room_denied = &.{}, .flow_down = true, .ngaps = 0 };
        try testing.expect(c.endLabelled(plain));
        c.room_denied = &.{0};
        try testing.expectEqual(d == .TD or d == .BT, c.endLabelled(plain));
        plain.stands_for_edges = &.{0};
        try testing.expect(!c.endLabelled(plain));
        plain.stands_for_edges = &.{};
    }
}
