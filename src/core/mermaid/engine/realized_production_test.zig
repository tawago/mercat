const std = @import("std");
const kit = @import("../kit_test.zig");
const permits = @import("ledger/permits.zig");
const select = @import("select.zig");
const raster = @import("raster.zig");
const paint = @import("paint.zig");
const pb = @import("base/ledger.zig");
const sg = @import("sem_graph.zig");
const Sketch = @import("sketch.zig").Sketch;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;

const Won = struct {
    graph: sg.SemGraph,
    plan: pb.BundlePermits,
    all: []const @import("budget.zig").Candidate,
    sketch: Sketch,
    realized: pb.RealizedBundles,

    fn node(w: Won, raw: []const u8) u32 {
        for (w.graph.nodes) |n| if (std.mem.eql(u8, n.raw_id, raw)) return n.id;
        unreachable;
    }

    fn edge(w: Won, from: []const u8, to: []const u8) u32 {
        for (w.graph.edges) |e| if (e.from == w.node(from) and e.to == w.node(to)) return e.id;
        unreachable;
    }

    fn membership(w: Won, from: []const u8, to: []const u8) pb.RealizedEdgeMembership {
        for (w.realized.memberships) |rm| if (rm.edge == w.edge(from, to)) return rm;
        unreachable;
    }

    fn fanIn(w: Won, realized: pb.RealizedBundles, pivot: []const u8) ?pb.SelectedBundle {
        for (realized.selected_bundles) |sj| for (w.plan.groups) |g| if (g.id == sj.candidate_bundle and g.direction == .in and g.pivot == w.node(pivot)) return sj;
        return null;
    }

    fn neverBothEnds(w: Won) !void {
        for (w.realized.memberships) |rm| try expect(!(rm.source != null and rm.source.? == .selected and rm.target != null and rm.target.? == .selected));
    }

    fn fusedEdgeJunctions(w: Won) !usize {
        var n: usize = 0;
        for ((try raster.rasterize(kit.arena(), w.sketch, .bridge)).lattice.cells) |cell| switch (cell.occupant) {
            .edge_segment => |seg| n += @intFromBool((seg.role == .forward or seg.role == .back_edge) and @popCount(cell.neighbours.toMask()) > 2),
            else => {},
        };
        return n;
    }
};

fn win(source: []const u8, width: u32) !Won {
    const a = kit.arena();
    const graph = try kit.graph(source);
    const plan = (try permits.build(a, graph, .joined)).plan;
    const s = (try select.choose(a, graph, &plan, width, .bridge)).cand.sketch;
    return .{ .graph = graph, .plan = plan, .all = try select.enumerateAll(a, graph, &plan, width), .sketch = s, .realized = s.sharing.realized };
}

fn edgesLost(s: Sketch) !u32 {
    return (try raster.rasterize(kit.arena(), s, .bridge)).edge_cells_lost;
}

test "forward-subset composition: reversed fan-in member independent, forward pair merges in every candidate, whatever the declaration order" {
    defer @import("../kit_test.zig").reset();
    const w = try win("flowchart TD\n  A --> B\n  A --> C\n  B --> D\n  C --> D\n  D --> E\n  E --> F\n  F --> D\n", 94);
    const fi = w.fanIn(w.realized, "D").?;
    try std.testing.expectEqualSlices(u32, &.{ w.edge("B", "D"), w.edge("C", "D") }, fi.members);
    const fd = w.membership("F", "D");
    try expect(fd.target.? == .independent and fd.source == null);
    try expect(w.membership("B", "D").target.? == .selected and w.membership("C", "D").target.? == .selected);
    try w.neverBothEnds();
    var has_d_rail = false;
    for (w.sketch.rails) |rail| has_d_rail = has_d_rail or rail.pivot == w.node("D");
    try expect(has_d_rail);
    var saw_fanin = false;
    for (w.all) |candidate| if (w.fanIn(candidate.sketch.sharing.realized, "D")) |sj| {
        saw_fanin = true;
        try expectEqual(@as(usize, 2), sj.members.len);
    };
    try expect(saw_fanin);
    const swapped = try win("flowchart TD\n  A --> C\n  A --> B\n  C --> D\n  B --> D\n  D --> E\n  E --> F\n  F --> D\n", 94);
    try std.testing.expectEqualSlices(u32, &.{ swapped.edge("B", "D"), swapped.edge("C", "D") }, swapped.fanIn(swapped.realized, "D").?.members);
}

test "V-D-PORT-01: mixed-kind 1x3 renders as three pitch-2 independent components" {
    defer @import("../kit_test.zig").reset();
    const w = try win("flowchart TD\n  S --> A\n  S -.-> B\n  S ==> C\n", 94);
    try expectEqual(@as(usize, 0), w.sketch.rails.len);
    try expectEqual(@as(usize, 3), w.sketch.edges.len);
    var offsets: [3]u32 = undefined;
    for (w.sketch.edges, &offsets) |edge, *o| o.* = edge.port_from.offset;
    std.mem.sort(u32, &offsets, {}, std.sort.asc(u32));
    try expect(offsets[1] >= offsets[0] + 2 and offsets[2] >= offsets[1] + 2);
    try expectEqual(@as(u32, 0), try edgesLost(w.sketch));
}

test "V-D-PORT-16: incomplete 2x2 arrival re-merges the pure fan-in, overlap conflict retained, never-both holds" {
    defer @import("../kit_test.zig").reset();
    const w = try win("flowchart TD\n  S1 --> T1\n  S1 --> T2\n  S2 --> T2\n", 94);
    try expectEqual(@as(usize, 1), w.sketch.rails.len);
    try expectEqual(@as(usize, 1), w.realized.selected_bundles.len);
    try expect(w.fanIn(w.realized, "T2") != null);
    const dual = w.membership("S1", "T2");
    try expect(dual.target.? == .selected and dual.source.? == .independent);
    try expect(w.membership("S2", "T2").target.? == .selected);
    try expect(w.membership("S1", "T1").source.? == .independent);
    try w.neverBothEnds();
    try expectEqual(@as(usize, 0), try w.fusedEdgeJunctions());
    const other = try win("flowchart TD\n  S --> X\n  S --> A\n  B --> X\n", 94);
    try expectEqual(@as(usize, 1), other.sketch.rails.len);
    try expectEqual(@as(usize, 0), try other.fusedEdgeJunctions());
}

test "V-D-PORT-16 corrected: a fan-out-pivot target DOES re-merge its pure fan-in arrival (OPEN-1 class-1)" {
    defer @import("../kit_test.zig").reset();
    const w = try win("flowchart TD\n  A --> T\n  A --> Z\n  B --> T\n  T --> X\n  T --> Y\n", 94);
    try std.testing.expectEqualSlices(u32, &.{ w.edge("A", "T"), w.edge("B", "T") }, w.fanIn(w.realized, "T").?.members);
    const dual = w.membership("A", "T");
    try expect(dual.target.? == .selected and dual.source.? == .independent);
    try expect(w.membership("B", "T").target.? == .selected);
    try expectEqual(std.meta.activeTag(w.membership("T", "X").source.?), std.meta.activeTag(w.membership("T", "Y").source.?));
    try w.neverBothEnds();
}

test "an undeclared all-arrow-free fan unfuses; a declared clique keeps the rail and withholds its pair edges" {
    defer @import("../kit_test.zig").reset();
    const refused = try win("flowchart TD\n  A --- Z\n  B --- Z\n  C --- Z\n", 70);
    try expectEqual(@as(usize, 0), refused.realized.selected_bundles.len);
    try expectEqual(@as(usize, 0), refused.realized.discharged.len);
    try expectEqual(@as(usize, 3), refused.sketch.edges.len);
    const grid = try paint.paint(kit.arena(), (try raster.rasterize(kit.arena(), refused.sketch, .bridge)).lattice, 70);
    try expect(std.mem.indexOf(u8, grid, "┼") == null);
    for ((try win("flowchart LR\n  A --- Z\n  B --- Z\n  A --- B\n", 70)).all) |cand| {
        if (cand.rung != .switch_direction) continue;
        const kept = cand.sketch.sharing.realized.discharged;
        try expectEqual(@as(usize, 1), kept.len);
        try expectEqual(@as(usize, 1), cand.sketch.edges.len);
        try expect(cand.sketch.edges[0].id != kept[0]);
        return;
    }
    return error.NoRotatedCandidate;
}

test "a salvaged rail is complete against the commitment the layout drew" {
    defer @import("../kit_test.zig").reset();
    const w = try win("flowchart TD\n  A --- Z\n  B --- Z\n  C --- Z\n  A --- B\n  B --- C\n", 60);
    var rail_members: usize = 0;
    for (w.realized.selected_bundles) |sj| rail_members = @max(rail_members, sj.members.len);
    try expectEqual(@as(usize, 2), rail_members);
    try expectEqual(@as(u32, 0), try edgesLost(w.sketch));
}

test "a complete all-to-all draws one rail per shared endpoint, and the fused run spends one stub per source" {
    defer @import("../kit_test.zig").reset();
    const directed = try win("flowchart TD\n  A --> X\n  A --> Y\n  B --> X\n  B --> Y\n", 70);
    try expectEqual(@as(usize, 2), directed.realized.selected_bundles.len);
    var owners: [4]usize = @splat(0);
    for (directed.realized.selected_bundles) |sj| {
        try expectEqual(@as(usize, 2), sj.members.len);
        const e0 = directed.graph.edges[sj.members[0]];
        const e1 = directed.graph.edges[sj.members[1]];
        try expect(e0.from == e1.from or e0.to == e1.to);
        for (sj.members) |m| owners[m] += 1;
    }
    for (owners) |n| try expectEqual(@as(usize, 1), n);
    try expectEqual(@as(usize, 1), directed.realized.fused.len);
    try expectEqual(@as(usize, 4), directed.realized.fused[0].len);
    const grid = try paint.paint(kit.arena(), (try raster.rasterize(kit.arena(), directed.sketch, .bridge)).lattice, 70);
    try expectEqual(@as(usize, 2), std.mem.count(u8, grid, "┬"));
    const undirected = try win("flowchart TD\n  A --- X\n  A --- Y\n  B --- X\n  B --- Y\n", 70);
    try expectEqual(@as(usize, 0), undirected.realized.selected_bundles.len);
    try expectEqual(@as(usize, 0), undirected.realized.discharged.len);
    try expectEqual(@as(usize, 4), undirected.sketch.edges.len);
}

test "N6 floor: a single-forward-member reversed fan-in commits no rail" {
    defer @import("../kit_test.zig").reset();
    const w = try win("flowchart TD\n  A --> G\n  G --> H\n  H --> I\n  I --> J\n  J --> H\n", 94);
    for (w.all) |candidate| try expect(w.fanIn(candidate.sketch.sharing.realized, "H") == null);
}
