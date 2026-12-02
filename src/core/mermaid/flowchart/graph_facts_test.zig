const std = @import("std");
const entry = @import("entry.zig");
const select = @import("select.zig");
const ladder = @import("budget.zig");
const parse = @import("parse.zig").parse;
const sem_graph = @import("sem_graph.zig");
const permits = @import("ledger/permits.zig");
const sugiyama = @import("layout/sugiyama.zig");
const back_edges = @import("layout/back_edges.zig");

const testing = std.testing;

fn drawn(a: std.mem.Allocator, g: sem_graph.SemGraph, w: u32) ![]const u8 {
    return (try entry.renderGraph(a, g, .{ .max_width = w })).output;
}

test "a flowchart Graph states every fact at the value its stages read before facts were stated" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const g = try parse(a, "graph TD\nA-->B\nA---C\nB-.->C\nsubgraph S\nC\nend\n");
    try testing.expect(g.sharing_by_place);
    try testing.expect(!g.plain_base);
    try testing.expect(!g.plain_member_base);
    try testing.expect(!g.one_rail_line);
    try testing.expect(!g.related_divergent_apart);
    try testing.expectEqual(@as(@TypeOf(g.degradation), .{}), g.degradation);
    try testing.expectEqual(.scored, g.degradation.walk);
    for (g.edges) |e| {
        try testing.expect(!e.fusion_closed);
        try testing.expectEqual(@as(?u8, 0), e.share_key);
    }
}

test "back edges from one node share a track only where sharing by place is allowed, and only within one sharing group" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var g = try parse(a, "graph TD\nA-->B\nB-->C\nC-->A\nC-->B\n");
    var lg = try sugiyama.assignLayers(a, g);
    defer lg.deinit(a);
    var led: ?sem_graph.EdgeId = null;
    for (g.edges) |e| led = led orelse back_edges.groupLeader(g, lg, e.id);
    try testing.expect(led != null);

    g.sharing_by_place = false;
    for (g.edges) |e| try testing.expectEqual(@as(?sem_graph.EdgeId, null), back_edges.groupLeader(g, lg, e.id));

    g.sharing_by_place = true;
    const edges = try a.dupe(sem_graph.Edge, g.edges);
    edges[3].share_key = 1;
    g.edges = edges;
    for (g.edges) |e| try testing.expectEqual(@as(?sem_graph.EdgeId, null), back_edges.groupLeader(g, lg, e.id));
}

test "rails of one complete pair set fuse unless the fusion licence is closed to their sharing group" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var g = try parse(a, "graph TD\nA-->C\nA-->D\nB-->C\nB-->D\n");
    const plan = (try select.resolvePermits(a, g)).plan;
    const open = try ladder.runForced(a, g, &plan, 120, .natural);
    try testing.expect(open.sketch.sharing.realized.fused.len != 0);

    const edges = try a.dupe(sem_graph.Edge, g.edges);
    edges[2].fusion_closed = true;
    g.edges = edges;
    const closed = try ladder.runForced(a, g, &plan, 120, .natural);
    try testing.expectEqual(@as(usize, 0), closed.sketch.sharing.realized.fused.len);
}

test "two related divergent nodes share a rail unless the Graph keeps them apart" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var g = try parse(a, "graph TD\nA-->B\nA-->C\nB-->C\n");
    try testing.expectEqualSlices(sem_graph.EdgeId, &.{ 0, 1 }, try permits.prepareRailMembers(a, g, .out, 0, &.{ 0, 1 }));
    g.related_divergent_apart = true;
    try testing.expectEqual(@as(usize, 0), (try permits.prepareRailMembers(a, g, .out, 0, &.{ 0, 1 })).len);
}

test "members of one realized bundle turn onto their rail on one line only where the Graph says so" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var g = try parse(a, "graph LR\nA-->B\nA-->C\nA-->D\n");
    const before = try drawn(a, g, 120);
    g.one_rail_line = true;
    try testing.expect(!std.mem.eql(u8, before, try drawn(a, g, 120)));
}

test "strays lose their sharing group only where the Graph's degradation unshares them" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var g = try parse(a, "graph TD\nA-->C\nA-->D\nB-->C\nB-->D\n");
    const before = try drawn(a, g, 120);
    g.degradation.unshare_strays = true;
    try testing.expect(!std.mem.eql(u8, before, try drawn(a, g, 120)));
}

test "a self loop the width cuts stays drawn unless the Graph's degradation omits it" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var g = try parse(a, "graph TD\nA[a very long label right here]-->A\nA-->B[another long one]\n");
    g.sharing_by_place = false;
    const before = try drawn(a, g, 30);
    g.degradation.omit_cut_loops = true;
    try testing.expect(!std.mem.eql(u8, before, try drawn(a, g, 30)));
}

test "cluster boundaries stay drawn unless the Graph's degradation omits them" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var g = try parse(a, "graph TD\nsubgraph S\nA\nB\nC\nend\nsubgraph T\nD\nE\nend\nA-->A\nD---F\nD---G\n");
    g.sharing_by_place = false;
    g.degradation = .{ .walk = .in_order, .unshare_strays = true, .omit_cut_loops = true };
    const edges = try a.dupe(sem_graph.Edge, g.edges);
    for (edges) |*e| e.share_key = null;
    g.edges = edges;
    try testing.expect((try select.settle(a, g, 20, .bridge)).graph.clusters.len != 0);
    g.degradation.omit_cluster_boundaries = true;
    try testing.expectEqual(@as(usize, 0), (try select.settle(a, g, 20, .bridge)).graph.clusters.len);
}
