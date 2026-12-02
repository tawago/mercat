const std = @import("std");
const prim = @import("prim");
const sg = @import("../sem_graph.zig");
const sugiyama = @import("sugiyama.zig");
const sizing = @import("sizing.zig");
const mirror = @import("mirror.zig");
const node_geom = @import("node_geom.zig");

const testing = std.testing;
const NodeGeom = node_geom.NodeGeom;

test "labelLines hard-break-only path matches wrapToWidth at an effectively infinite cap" {
    const a = testing.allocator;
    const label = "Alpha One\nBeta Gamma Delta\nEcho";

    const hard = try sizing.labelLines(a, label, null);
    defer a.free(hard);
    const wrapped = try prim.wrapToWidth(a, label, 1_000_000);
    defer a.free(wrapped);

    try testing.expectEqual(hard.len, wrapped.len);
    for (hard, wrapped) |h, w| {
        try testing.expectEqualStrings(h, w);
    }
}

test "sizeNodes pre-swaps an LR multi-line label so post-applyDirection dims match the visual box" {
    const a = testing.allocator;
    const nodes = [_]sg.Node{
        .{ .id = 1, .raw_id = "A", .label = "AB\nCDEF", .shape = .rect, .classes = &.{}, .cluster = null },
    };
    const graph: sg.SemGraph = .{
        .direction = .LR,
        .nodes = &nodes,
        .edges = &.{},
        .clusters = &.{},
        .classes = &.{},
        .arena = null,
    };
    var lg = try sugiyama.assignLayers(a, graph);
    defer lg.deinit(a);

    var geom: [1]NodeGeom = undefined;
    var node_lines: [1][]const []const u8 = undefined;
    try sizing.sizeNodes(a, graph, lg, &geom, 0, &.{}, null, &node_lines);
    defer a.free(node_lines[0]);

    mirror.applyDirection(&geom, .LR);
    try testing.expectEqual(@as(u32, 6), geom[0].w);
    try testing.expectEqual(@as(u32, 4), geom[0].h);
}

test "forcedWraps names each node whose label wrapped beyond its authored line breaks" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const nodes = [_]sg.Node{
        .{ .id = 1, .raw_id = "A", .label = "AAAA BBBB CCCC", .shape = .rect, .classes = &.{}, .cluster = null },
        .{ .id = 2, .raw_id = "B", .label = "AB" ++ [_]u8{prim.LINE_BREAK} ++ "CD", .shape = .rect, .classes = &.{}, .cluster = null },
        .{ .id = 3, .raw_id = "C", .label = "OK", .shape = .rect, .classes = &.{}, .cluster = null },
    };
    const graph: sg.SemGraph = .{
        .direction = .TD,
        .nodes = &nodes,
        .edges = &.{},
        .clusters = &.{},
        .classes = &.{},
        .arena = null,
    };
    var lg = try sugiyama.assignLayers(a, graph);
    defer lg.deinit(a);

    var geom: [3]NodeGeom = undefined;
    var node_lines: [3][]const []const u8 = undefined;
    try sizing.sizeNodes(a, graph, lg, &geom, 0, &.{}, 4, &node_lines);

    const wraps = try sizing.forcedWraps(a, graph, lg, &node_lines);
    try testing.expectEqual(@as(usize, 1), wraps.len);
    try testing.expectEqual(@as(sg.NodeId, 1), wraps[0].forced_label_wrap.node);
}

fn classGraph(nodes: []const sg.Node, direction: sg.Direction) sg.SemGraph {
    return .{ .direction = direction, .nodes = nodes, .edges = &.{}, .clusters = &.{}, .classes = &.{}, .arena = null };
}

fn sizeOne(a: std.mem.Allocator, node: sg.Node, cap: ?u32, padding: u32) !struct { geom: NodeGeom, lines: []const []const u8 } {
    const nodes = [_]sg.Node{node};
    const graph = classGraph(&nodes, .TD);
    var lg = try sugiyama.assignLayers(a, graph);
    var geom: [1]NodeGeom = undefined;
    var node_lines: [1][]const []const u8 = undefined;
    try sizing.sizeNodes(a, graph, lg, &geom, padding, &.{}, cap, &node_lines);
    lg.deinit(a);
    return .{ .geom = geom[0], .lines = node_lines[0] };
}

const full_class: sg.Node = .{
    .id = 0,
    .raw_id = "Account",
    .label = "«entity»\nBank Account\n+id: Int\n-owner: String\n+deposit(amount Int) Bool",
    .shape = .rect,
    .classes = &.{},
    .cluster = null,
    .compartment_starts = &.{ 2, 4 },
};

test "a box with compartments is as tall as its lines plus one row per separator plus its outline" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const out = try sizeOne(arena.allocator(), full_class, null, 1);
    try testing.expectEqual(@as(usize, 5), out.lines.len);
    try testing.expectEqual(@as(u32, 5 + 2 + 2), out.geom.h);
    try testing.expectEqual(@as(u32, 25 + 2 + 2), out.geom.w);
    try testing.expectEqual(@as(u32, 2), sizing.headLines(full_class, out.lines));
    const rules = try sizing.ruleOffsets(arena.allocator(), full_class, out.lines, out.geom.h, false);
    try testing.expectEqualSlices(u32, &.{ 3, 6 }, rules);
}

test "under a width cap the head wraps at spaces and feature lines never wrap" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const out = try sizeOne(arena.allocator(), full_class, 8, 1);
    try testing.expectEqual(@as(usize, 6), out.lines.len);
    try testing.expectEqualStrings("Bank", out.lines[1]);
    try testing.expectEqualStrings("Account", out.lines[2]);
    try testing.expectEqualStrings("+deposit(amount Int) Bool", out.lines[5]);
    try testing.expectEqual(@as(u32, 3), sizing.headLines(full_class, out.lines));
    const rules = try sizing.ruleOffsets(arena.allocator(), full_class, out.lines, out.geom.h, false);
    try testing.expectEqualSlices(u32, &.{ 4, 7 }, rules);
    try testing.expectEqual(@as(u32, 6 + 2 + 2), out.geom.h);
}

test "a class name with no space keeps its full width under a narrower cap" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var node = full_class;
    node.label = "TransactionLedger\n+id: Int";
    node.compartment_starts = &.{1};
    const out = try sizeOne(arena.allocator(), node, 6, 1);
    try testing.expectEqual(@as(usize, 2), out.lines.len);
    try testing.expectEqualStrings("TransactionLedger", out.lines[0]);
    try testing.expectEqual(@as(u32, 17 + 4), out.geom.w);
}

test "a box without compartments that breaks at spaces keeps a word with no space whole" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var node = full_class;
    node.label = "«VeryLongStereotype»\nTransactionLedger Entry";
    node.compartment_starts = &.{};
    node.head_breaks = .at_spaces;
    const out = try sizeOne(arena.allocator(), node, 10, 1);
    try testing.expectEqual(@as(usize, 3), out.lines.len);
    try testing.expectEqualStrings("«VeryLongStereotype»", out.lines[0]);
    try testing.expectEqualStrings("TransactionLedger", out.lines[1]);
    try testing.expectEqualStrings("Entry", out.lines[2]);
    try testing.expectEqual(@as(u32, 20 + 4), out.geom.w);
}

test "a class with operations only has one separator under its head" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var node = full_class;
    node.label = "Shape\n+area() Int";
    node.compartment_starts = &.{1};
    const out = try sizeOne(arena.allocator(), node, null, 1);
    try testing.expectEqual(@as(u32, 5), out.geom.h);
    const rules = try sizing.ruleOffsets(arena.allocator(), node, out.lines, out.geom.h, false);
    try testing.expectEqualSlices(u32, &.{2}, rules);
}

test "rules are stored flipped for a bottom-up layout so the mirror restores them" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const nodes = [_]sg.Node{full_class};
    const graph = classGraph(&nodes, .TD);
    var lg = try sugiyama.assignLayers(a, graph);
    var geom: [1]NodeGeom = undefined;
    var node_lines: [1][]const []const u8 = undefined;
    try sizing.sizeNodes(a, graph, lg, &geom, 1, &.{}, null, &node_lines);
    const up = try sizing.buildPlacements(a, graph, lg, &geom, &node_lines, true);
    const down = try sizing.buildPlacements(a, graph, lg, &geom, &node_lines, false);
    lg.deinit(a);
    try testing.expectEqualSlices(u32, &.{ 5, 2 }, up[0].rules);
    try testing.expectEqualSlices(u32, &.{ 3, 6 }, down[0].rules);
    try testing.expectEqual(@as(u32, 2), down[0].head_lines);
}

test "a plain node keeps all lines centred and no rules" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var node = full_class;
    node.compartment_starts = &.{};
    const out = try sizeOne(arena.allocator(), node, null, 1);
    try testing.expectEqual(@as(u32, 5 + 2), out.geom.h);
    try testing.expectEqual(@as(u32, 0), sizing.headLines(node, out.lines));
}

fn eastClaim(opposite: []const u8, edge: u32) @import("ports.zig").DerivedAttachment {
    return .{
        .node = 0,
        .side = .east,
        .attachment = .{ .key = .{ .opposite = opposite, .endpoint_side = .source_exit, .kind = 0, .arrow_from = 0, .arrow_to = 2, .label = null }, .edge = edge },
    };
}

test "east and west port demand on a ruled box adds one row per rule" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const box: sg.Node = .{ .id = 0, .raw_id = "A", .label = "A\n+x", .shape = .rect, .classes = &.{}, .cluster = null, .compartment_starts = &.{1} };
    const nodes = [_]sg.Node{box};
    const claims = [_]@import("ports.zig").DerivedAttachment{ eastClaim("b", 0), eastClaim("c", 1) };
    for ([_]sg.Direction{ .TD, .LR }) |dir| {
        const graph = classGraph(&nodes, dir);
        var lg = try sugiyama.assignLayers(a, graph);
        var geom = [_]NodeGeom{.{ .x = 0, .y = 0, .w = 5, .h = 5, .layer = 0 }};
        sizing.applyPortDemand(graph, lg, &geom, &.{}, &.{});
        try testing.expectEqual(@as(u32, 5), geom[0].h);
        sizing.applyPortDemand(graph, lg, &geom, &claims, &.{});
        const across = if (dir == .LR) geom[0].w else geom[0].h;
        try testing.expectEqual(@as(u32, 2 * 2 + 1 + 1), across);
        lg.deinit(a);
    }
}

test "with no sharing by place the ends of edges that leave the frame take ports too, and more for an end label" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const nodes = [_]sg.Node{.{ .id = 0, .raw_id = "A", .label = "A", .shape = .rect, .classes = &.{}, .cluster = null }};
    const ends = [_]sizing.CrossingEnd{ .{ .node = 0, .side = .west, .edge = 0, .end = .target }, .{ .node = 0, .side = .west, .edge = 0, .end = .target }, .{ .node = 0, .side = .west, .extra = 1, .edge = 0, .end = .target }, .{ .node = 0, .side = .north, .extra = 4, .edge = 0, .end = .target } };
    for ([_]sg.Direction{ .TD, .LR }) |dir| {
        var graph = classGraph(&nodes, dir);
        var lg = try sugiyama.assignLayers(a, graph);
        defer lg.deinit(a);
        var geom = [_]NodeGeom{.{ .x = 0, .y = 0, .w = 3, .h = 3, .layer = 0 }};
        graph.sharing_by_place = true;
        sizing.applyPortDemand(graph, lg, &geom, &.{}, &ends);
        try testing.expectEqual(@as(u32, 3), geom[0].h);
        try testing.expectEqual(@as(u32, 3), geom[0].w);
        graph.sharing_by_place = false;
        sizing.applyPortDemand(graph, lg, &geom, &.{}, &ends);
        const tall = if (dir == .LR) geom[0].w else geom[0].h;
        const wide = if (dir == .LR) geom[0].h else geom[0].w;
        try testing.expectEqual(@as(u32, 2 * 3 + 1 + 1), tall);
        try testing.expectEqual(@as(u32, 2 * 1 + 1 + 4), wide);
    }
}
