const std = @import("std");
const kit = @import("../kit_test.zig");
const ledger = @import("base/ledger.zig");
const bundle_mod = @import("base/bundle.zig");
const permits = @import("ledger/permits.zig");
const select = @import("select.zig");
const raster = @import("raster.zig");
const sketch_mod = @import("sketch.zig");
const sem_graph = @import("sem_graph.zig");
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const Rendered = struct { graph: sem_graph.SemGraph, sketch: sketch_mod.Sketch, report: raster.RasterReport };

fn render(source: []const u8, width: u32) !Rendered {
    const graph = try kit.graph(source);
    const plan = (try permits.build(kit.arena(), graph, .joined)).plan;
    const winner = try select.choose(kit.arena(), graph, &plan, width, .bridge);
    return .{ .graph = graph, .sketch = winner.cand.sketch, .report = winner.report };
}

fn expectNoRasterDefect(report: raster.RasterReport, base: bool) !void {
    const found = [_]u32{ report.crossings.foreign_junction_violation, report.crossings.arrowhead_transit_violation, report.arrow_base.lateral_arms, report.edge_cells_lost };
    for (found) |n| try expectEqual(@as(u32, 0), n);
    if (base) try expectEqual(@as(u32, 0), report.arrow_base.violations);
}

const three_way_port_share = "flowchart TB\n  subgraph S1[Group One]\n    A\n    B\n  end\n  C ==>|lab9| E\n  F -.->|lab3| E\n  F --> D\n  F ==> A\n  F -.-> C\n  C -.-> B\n" ++
    "  B -->|lab1| C\n  E ==>|lab6| F\n  F -->|lab4| D\n  B -.-> E\n  D --> C\n  D --> A\n  D --> F\n";

test "junction licence: a reconstructed three-way port share keeps exact pair scopes" {
    defer @import("../kit_test.zig").reset();
    const r = try render(three_way_port_share, 140);
    var found: ?bundle_mod.Bundle = null;
    for (r.sketch.sharing.bundles) |set| if (set.origin == .port_share and set.members.len == 3) {
        found = set;
    };
    const cells = found.?.cells.?;
    const pairs = found.?.pairwise.?;
    for (cells[1..], cells[0 .. cells.len - 1]) |cell, prev| try expect(prev.x == cell.x and prev.y - 1 == cell.y);
    try expectEqual(@as(usize, 3), pairs.len);
    var longest: usize = 0;
    for (pairs, 0..) |pair, i| {
        try expect(pair.cells.len <= cells.len);
        for (pair.cells, cells[0..pair.cells.len]) |pc, sc| try expect(pc.eql(sc));
        if (pair.cells.len > pairs[longest].cells.len) longest = i;
    }
    const far = pairs[longest].cells[pairs[longest].cells.len - 1];
    for (pairs, 0..) |pair, i| {
        if (i != longest) try expect(pair.cells.len < pairs[longest].cells.len);
        try expectEqual(i == longest, bundle_mod.bundleMembersAt(&.{found.?}, pair.a, pair.b, far));
    }
    try expectNoRasterDefect(r.report, true);
}

test "a stitched rail's natural candidate keeps its arrowhead clear of every other edge" {
    defer @import("../kit_test.zig").reset();
    const a = kit.arena();
    const graph = try kit.graph("flowchart TD\nsubgraph S1\n  A1 --> C\n  A2 --> C\n  A3 --> C\nend\nsubgraph S2\n  B1 --> D\n  B2 --> D\nend\nH --> A1\nC --> E\nC --> H\n");
    const plan = (try select.resolvePermits(a, graph)).plan;
    for (try select.enumerateAll(a, graph, &plan, 120)) |cand| if (cand.rung == .natural and cand.transform.isRaw()) try expectNoRasterDefect(try raster.rasterize(a, cand.sketch, .bridge), false);
}

fn edgeId(graph: sem_graph.SemGraph, from: []const u8, to: []const u8) ledger.EdgeId {
    for (graph.edges) |e| if (std.mem.eql(u8, graph.nodeById(e.from).?.raw_id, from) and std.mem.eql(u8, graph.nodeById(e.to).?.raw_id, to)) return e.id;
    unreachable;
}

fn fanInRailOf(s: sketch_mod.Sketch, edge: ledger.EdgeId) sketch_mod.Rail {
    for (s.rails) |rail| {
        if (rail.role != .fan_in_dropper and rail.role != .fan_in_rail) continue;
        for (rail.taps) |tap| if (tap.edge == edge) return rail;
    }
    unreachable;
}

fn twoStructuralSets(sets: []const bundle_mod.Bundle, edge: ledger.EdgeId) ![2]bundle_mod.Bundle {
    var out: [2]bundle_mod.Bundle = undefined;
    var n: usize = 0;
    for (sets) |set| {
        if (set.cells != null or set.pairwise != null or set.origin == .port_share or !ledger.containsEdge(set.members, edge)) continue;
        try expect(n < 2);
        out[n] = set;
        n += 1;
    }
    try expectEqual(@as(usize, 2), n);
    return out;
}

test "junction licence: rail membership at both ends — the tap cell reads both members as one bundle, mirrored or not" {
    defer @import("../kit_test.zig").reset();
    const both_ends = "flowchart TD\n  A --> B\n  B --> C\n  A --> C\n";
    for ([_]struct { source: []const u8, ac_tap: usize }{ .{ .source = both_ends, .ac_tap = 1 }, .{ .source = both_ends ++ "  D --> B\n  A --> E\n", .ac_tap = 0 } }) |c| {
        const r = try render(c.source, 94);
        const s = r.sketch;
        const bc = edgeId(r.graph, "B", "C");
        const ac = edgeId(r.graph, "A", "C");
        const sets = try twoStructuralSets(s.sharing.bundles, ac);
        try expect(ledger.containsEdge(sets[1].members, bc));
        const rail = fanInRailOf(s, ac);
        try expectEqual(@as(usize, 2), rail.taps.len);
        try expectEqual(ac, rail.taps[c.ac_tap].edge);
        try expect(rail.taps[c.ac_tap].continues);
        try expectEqual(bc, rail.taps[1 - c.ac_tap].edge);
        const x: u32 = @intCast(rail.taps[1].at.x);
        const y: u32 = @intCast(rail.taps[1].at.y);
        try expectEqual(rail.taps[0].edge, r.report.lattice.atConst(x, y).occupant.edge_segment.edge);
        try expect(s.sharing.sameBundle(bc, ac, .{ .x = @intCast(x), .y = @intCast(y) }));
        try expectNoRasterDefect(r.report, true);
        if (c.ac_tap == 0) {
            try expect(ledger.containsEdge(sets[0].members, edgeId(r.graph, "A", "E")));
            continue;
        }
        try expectEqual(@as(usize, 2), s.rails.len);
        try expectEqual(@as(usize, 2), s.sharing.realized.selected_bundles.len);
        for (s.sharing.realized.memberships) |rm| if (rm.edge == ac) try expect(rm.source.? == .selected and rm.target.? == .selected);
        var strokes: usize = 0;
        for (s.edges) |e| strokes += @intFromBool(e.role == .member_stroke);
        try expectEqual(@as(usize, 1), strokes);
    }
}

test "fan labels: explicit clipping reports width overflow and declared loss" {
    defer @import("../kit_test.zig").reset();
    const r = try render("flowchart TD\n  P -->|abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789| A\n  P -->|short| B\n", 20);
    try expect(@import("budget.zig").hasWidthOverflow(r.sketch.diagnostics));
    try expectEqual(@as(u32, 1), r.report.labels_dropped);
}
