const std = @import("std");
const kit = @import("../kit_test.zig");
const prim = @import("prim");
const sketch = @import("sketch.zig");
const sem_graph = @import("sem_graph.zig");
const coords = @import("layout.zig");
const cluster_split = @import("cluster/split.zig");
const cluster_stitch = @import("cluster/stitch.zig");
const recurse = @import("recurse.zig");
const raster = @import("raster.zig");
const ledger = @import("base/ledger.zig");
const bundle_mod = @import("base/bundle.zig");
const rail_star = @import("base/rail_star.zig");
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const frame = kit.frame;
const placed = kit.placed;
const chain = "a[alphaalpha]\nb[bravobravo]\nc[charliecharlie]\nd[deltadelta]\nend\nTop --> a --> b --> c --> d";
const nested = "flowchart TD\nTop\nsubgraph S\nsubgraph T\ndirection LR\n" ++ chain ++ "\nend";
const single = "flowchart TD\nTop\nsubgraph S\ndirection LR\n" ++ chain;
const sibling_fans = "flowchart TD\nTop\nsubgraph S\na1\na2\na3\nend\nsubgraph R\nb1\nb2\nb3\nend\nEnd\nTop --> a1\na1 --> a2\na1 --> a3\nTop --> b1\nb1 --> b2\nb1 --> b3\na2 --> End\nb2 --> End\nTop --> End";
const fan_into_two = "flowchart TD\nTop\nsubgraph S\na1\na2\nend\nsubgraph R\nb1\nb2\nend\nTop -->{s} a1\na1 --> a2\nTop -->{s} b1\nb1 --> b2";

fn lay(source: []const u8, opts: coords.LayoutOptions) !sketch.Sketch {
    return recurse.layoutPieces(kit.arena(), try kit.graph(source), opts);
}

test "nested cluster: outer super-node pad tracks framePadX(scale) across two recursion levels" {
    defer @import("../kit_test.zig").reset();
    for ([_]u8{ 0, 1 }) |scale| {
        const s = try lay(nested, .{ .max_width = 400, .spacing_scale = scale });
        try expectEqual(frame(s, "T").rect.w + 2 * prim.framePadX(scale), frame(s, "S").rect.w);
        try expectEqual(sem_graph.Direction.LR, frame(s, "T").direction.?);
    }
}

test "an arrival inherited through every nesting level clears the innermost frame" {
    defer @import("../kit_test.zig").reset();
    const pad: i32 = @intCast(prim.framePadY(0));
    const names = [_][]const u8{ "C1", "C2", "C3" };
    for ([_]usize{ 1, 2, 3 }) |depth| {
        const opens = "subgraph C1\nsubgraph C2\nsubgraph C3\n"[0 .. 12 * depth];
        const s = try lay(try std.fmt.allocPrint(kit.arena(), "flowchart TD\nX\n{s}A\n{s}X --> A", .{ opens, "end\nend\nend\n"[0 .. 4 * depth] }), .{ .max_width = 120 });
        try expectEqual(pad + 1, placed(s, "A").rect.y - frame(s, names[depth - 1]).rect.y);
        for (1..depth) |level| try expectEqual(pad, frame(s, names[level]).rect.y - frame(s, names[level - 1]).rect.y);
    }
}

test "nested cluster: an inner leaf keeps LR only where it fits after every level's frame overhead" {
    defer @import("../kit_test.zig").reset();
    for ([_]u8{ 0, 1 }) |scale| {
        var mw: u32 = 70;
        while (mw <= 100) : (mw += 2) {
            const s = try lay(nested, .{ .max_width = mw, .spacing_scale = scale });
            if (frame(s, "T").direction.? == .LR) try expect(s.bbox.w <= mw);
        }
        try expectEqual(sem_graph.Direction.TD, frame(try lay(nested, .{ .max_width = 60, .spacing_scale = scale }), "T").direction.?);
    }
    _ = try lay(nested, .{ .max_width = 1, .spacing_scale = 1 });
}

test "declared baseline is always computed and never exceeded when a child flips" {
    defer @import("../kit_test.zig").reset();
    const a = kit.arena();
    const opts: coords.LayoutOptions = .{ .max_width = 40 };
    const sr = try cluster_split.split(a, try kit.graph(single), .{});
    try expect(!sr.isFlat());
    var child_opts = opts;
    child_opts.max_width = opts.max_width -| recurse.pieceFrameOverheadX(sr, 1, opts.spacing_scale);
    const cc = try recurse.layoutChild(a, sr.pieces[1].graph, child_opts, .{});
    try expect(cc.flipped != null);
    const declared_children = try a.alloc(cluster_stitch.Clustered, sr.pieces.len);
    declared_children[1] = cc.declared;
    const declared_out = try recurse.stitchOuter(a, sr, opts, declared_children);
    try expect((try lay(single, opts)).bbox.w <= declared_out.sketch.bbox.w);
}

test "rotation that reduces but does not eliminate overflow is rejected (validator cross-check)" {
    defer @import("../kit_test.zig").reset();
    const a = kit.arena();
    const sr = try cluster_split.split(a, try kit.graph(single), .{});
    const child_opts: coords.LayoutOptions = .{ .max_width = 14 };
    const cc = try recurse.layoutChild(a, sr.pieces[1].graph, child_opts, .{});
    try expect(cc.declared.sketch.bbox.w > child_opts.max_width);
    try expect(cc.flipped == null);
    var rotated_graph = sr.pieces[1].graph;
    rotated_graph.direction = prim.rotatedDirection(sr.pieces[1].graph.direction);
    const rotated = try recurse.layoutClustered(a, rotated_graph, child_opts, .{});
    try expect(rotated.sketch.bbox.w < cc.declared.sketch.bbox.w);
    try expect(rotated.sketch.bbox.w > child_opts.max_width);
}

test "stitch re-clamps a surviving rail's crossbar past a dropped super-node tap" {
    defer @import("../kit_test.zig").reset();
    const a = kit.arena();
    const opts: coords.LayoutOptions = .{ .max_width = 400 };
    const sr = try cluster_split.split(a, try kit.graph("flowchart TD\nP\nA\nB\nsubgraph S\nD\nend\nP --> A\nP --> B\nP --> D"), .{});
    try expect(!sr.isFlat());
    try expectEqual(@as(usize, 1), sr.supers.len);
    const children = try a.alloc(cluster_stitch.Clustered, sr.pieces.len);
    children[1] = (try recurse.layoutChild(a, sr.pieces[1].graph, opts, .{})).declared;
    const fixed = try a.alloc(coords.FixedSize, sr.supers.len);
    for (sr.supers, fixed) |super, *f| {
        const sz = cluster_stitch.superSize(children[super.child_piece].sketch.bbox, opts.spacing_scale, super.synthetic);
        f.* = .{ .node = super.outer_node, .w = sz.w, .h = sz.h };
    }
    var outer_opts = opts;
    outer_opts.fixed_sizes = fixed;
    const outer = try coords.layout(a, sr.pieces[0].graph, outer_opts);
    children[0] = .{ .sketch = outer };
    try expectEqual(@as(usize, 1), outer.rails.len);
    try expectEqual(@as(usize, 3), outer.rails[0].taps.len);
    var dropped_x: ?i32 = null;
    for (outer.rails[0].taps) |tap| if (tap.node == sr.supers[0].outer_node) {
        dropped_x = tap.at.x;
    };
    const merged = try cluster_stitch.stitch(a, sr, outer, children, opts.spacing_scale, false, .plain);
    try expectEqual(@as(usize, 1), merged.sketch.rails.len);
    try expectEqual(@as(usize, 2), merged.sketch.rails[0].taps.len);
    const crossbar = merged.sketch.rails[0].crossbar;
    try expect(crossbar[0].x <= crossbar[1].x);
    try expect(dropped_x.? > crossbar[1].x or dropped_x.? < crossbar[0].x);
}

fn uniqueEdgeIds(s: sketch.Sketch) !std.AutoHashMap(sketch.EdgeId, sketch.NodeId) {
    var owners = std.AutoHashMap(sketch.EdgeId, sketch.NodeId).init(kit.arena());
    for (s.edges) |e| {
        if (e.role != .member_stroke) try expect(!owners.contains(e.id));
        if (!owners.contains(e.id)) try owners.put(e.id, e.from);
    }
    for (s.rails) |b| for (b.taps) |t| {
        if (!t.continues) try expect(!owners.contains(t.edge));
        if (!owners.contains(t.edge)) try owners.put(t.edge, b.pivot);
    };
    return owners;
}

fn clusterOf(s: sketch.Sketch, node: sketch.NodeId) ?sem_graph.ClusterId {
    return sketch.placementById(s.nodes, node).?.cluster_id;
}

test "stitched clusters share one edge-id space, siblings and two levels deep" {
    defer @import("../kit_test.zig").reset();
    const s = try lay(sibling_fans, .{ .max_width = 120 });
    try expect(s.clusters.len >= 2);
    const owners = try uniqueEdgeIds(s);
    for (s.sharing.bundles) |set| {
        var seen: ??sem_graph.ClusterId = null;
        for (set.members) |m| {
            const cid = clusterOf(s, owners.get(m) orelse continue);
            if (set.origin == .port_share) continue;
            if (seen) |want| try expectEqual(want, cid) else seen = cid;
        }
    }
    try expect((try uniqueEdgeIds(try lay(nested, .{ .max_width = 400 }))).count() >= 4);
}

test "a nested crossing keeps one name at every level" {
    defer @import("../kit_test.zig").reset();
    const graph = try kit.graph("flowchart TD\nTop\nsubgraph S\nx\nsubgraph T\na\nb\nend\nend\nx --> a\nTop --> b\na --> b\nTop --> x");
    const s = try recurse.layoutPieces(kit.arena(), graph, .{ .max_width = 120 });
    try expectEqual(graph.nodes.len, s.nodes.len);
    for (s.nodes) |p| try std.testing.expectEqualStrings(graph.nodes[p.id].label, p.lines[0]);
    var seen: [4]bool = @splat(false);
    for (s.edges) |e| {
        try expectEqual(e.id, e.origin);
        try expectEqual(graph.edges[e.id].from, e.from);
        try expectEqual(graph.edges[e.id].to, e.to);
        seen[e.id] = true;
    }
    for (s.rails) |rail| for (rail.taps) |tap| {
        seen[tap.edge] = true;
    };
    for (seen) |drawn| try expect(drawn);
}

fn carried(s: sketch.Sketch, edge: sketch.EdgeId) bool {
    for (s.rails) |rail| for (rail.taps) |tap| if (tap.edge == edge) return true;
    return sketch.pathById(s.edges, edge) != null;
}

test "a nested clustered fan-in loses no RailClaim during either stitch" {
    defer @import("../kit_test.zig").reset();
    const s = try lay("flowchart TD\nsubgraph outer\nsubgraph inner\nA\nB\nP\nend\nend\nA --> P\nB --> P", .{ .max_width = 120 });
    try expectEqual(@as(usize, 1), s.sharing.claims.len);
    const claim = s.sharing.claims[0];
    try expectEqual(@as(rail_star.RailClaimId, 1), claim.id);
    try expectEqual(rail_star.RailPolarity.in, claim.polarity);
    try expectEqual(@as(usize, 2), claim.members.len);
    try expect(rail_star.check(claim).isValid());
    for (claim.members) |member| try expect(carried(s, member.edge));
}

fn fanIntoTwo(labels: [2][]const u8, opts: coords.LayoutOptions) !sketch.Sketch {
    return lay(try std.fmt.allocPrint(kit.arena(), fan_into_two, .{ labels[0], labels[1] }), opts);
}

test "an outer fan into sibling subgraphs names its bridges, not the dropped placement edges" {
    defer @import("../kit_test.zig").reset();
    const s = try fanIntoTwo(.{ "", "" }, .{ .max_width = 120 });
    const top = placed(s, "Top").id;
    const owners = try uniqueEdgeIds(s);
    var found = false;
    for (s.sharing.bundles) |set| {
        var live: usize = 0;
        var into_clusters: usize = 0;
        for (set.members) |m| {
            if ((owners.get(m) orelse continue) != top) break;
            live += 1;
            if (sketch.pathById(s.edges, m)) |e| into_clusters += @intFromBool(clusterOf(s, e.to) != null);
        } else found = found or (live >= 2 and into_clusters >= 2);
    }
    try expect(found);
    var claimed = false;
    for (s.sharing.claims) |claim| {
        const checked = rail_star.check(claim);
        if (claim.polarity != .out or claim.members.len < 2 or checked.derived_pivot != top or !checked.isValid()) continue;
        for (claim.members) |member| {
            if (member.node(.source) != top or sketch.pathById(s.edges, member.edge) == null) break;
        } else claimed = true;
    }
    try expect(claimed);
}

fn topToFrameGap(s: sketch.Sketch) i32 {
    return frame(s, "S").rect.y - placed(s, "Top").rect.bottom();
}

test "a labeled fan into sibling subgraphs reserves no on-run rows in the outer gap" {
    defer @import("../kit_test.zig").reset();
    const sp = try fanIntoTwo(.{ "", "" }, .{ .max_width = 120 });
    const sl = try fanIntoTwo(.{ "|yes|", "|no|" }, .{ .max_width = 120 });
    const bare = try fanIntoTwo(.{ "|yes|", "|no|" }, .{ .max_width = 120, .crossing_room = false });
    try expect(topToFrameGap(sp) >= 0);
    try expectEqual(topToFrameGap(sp), topToFrameGap(sl));
    try expectEqual(sp.bbox.h, bare.bbox.h);
    try expectEqual(sp.bbox.h + 2, sl.bbox.h);
    var crossings: usize = 0;
    for (sl.edges) |e| crossings += @intFromBool(e.from == placed(sl, "Top").id and clusterOf(sl, e.to) != null);
    try expectEqual(@as(usize, 2), crossings);
}

test "two bridges into one port are one selected bundle at the target end and declare a port-share bundle" {
    defer @import("../kit_test.zig").reset();
    const source = "flowchart TD\nA\nB\nsubgraph S\nC\nD\nend\nA --> C\nB --> C\nC --> D";
    const permits = ledger.BundlePermits{ .policy = .joined, .scope = .skipped_clustered };
    const s = try lay(source, .{ .max_width = 120, .bundle_permits = &permits });
    var bundle: ?ledger.SelectedBundleId = null;
    var arrivals: usize = 0;
    for (s.sharing.realized.memberships) |m| {
        if ((sketch.pathById(s.edges, m.edge) orelse continue).to != placed(s, "C").id) continue;
        arrivals += 1;
        const disp = m.target.?;
        try expect(disp == .selected);
        if (bundle) |b| try expectEqual(b, disp.selected) else bundle = disp.selected;
    }
    try expectEqual(@as(usize, 2), arrivals);
    try expectEqual(@as(usize, 2), s.sharing.realized.selected_bundles[bundle.?].members.len);
    const sd = try lay(source, .{ .max_width = 120 });
    var checked = false;
    for (sd.edges, 0..) |first, i| for (sd.edges[i + 1 ..]) |second| {
        if (first.to != placed(sd, "C").id or second.to != first.to) continue;
        if (!first.polyline[first.polyline.len - 1].eql(second.polyline[second.polyline.len - 1])) continue;
        checked = true;
        var named = false;
        for (sd.sharing.bundles) |set| named = named or (set.origin == .port_share and ledger.containsEdge(set.members, first.id) and ledger.containsEdge(set.members, second.id));
        try expect(named);
    };
    try expect(checked);
}

test "a child rail and cross-border bridge sharing A's final port are licensed" {
    defer @import("../kit_test.zig").reset();
    const s = try lay("flowchart TD\nsubgraph S\nA\nB\nC\nend\nD\nA --> B\nA --> C\nA --> D", .{ .max_width = 120 });
    var bridge: ?sketch.EdgePath = null;
    for (s.edges) |edge| if (edge.from == placed(s, "A").id) {
        bridge = edge;
    };
    const start = bridge.?.polyline[0];
    try expectEqual(@as(usize, 1), s.rails.len);
    var licensed = false;
    for (s.rails[0].taps) |tap| licensed = licensed or bundle_mod.bundleMembersAt(s.sharing.bundles, tap.edge, bridge.?.id, .{ .x = start.x, .y = start.y + 1 });
    try expect(licensed);
    const report = try raster.rasterize(kit.arena(), s, .bridge);
    try expectEqual(@as(u32, 0), report.crossings.foreign_junction_violation);
    try expectEqual(@as(u32, 0), report.crossings.arrowhead_transit_violation);
}

test "inner-flip scenario: inner LR-in-TD subgraph flips to TD at narrow width, stays LR at wide; outer stays TD" {
    defer @import("../kit_test.zig").reset();
    const narrow = try lay(single, .{ .max_width = 40 });
    try expectEqual(sem_graph.Direction.TD, narrow.direction);
    try expectEqual(sem_graph.Direction.TD, frame(narrow, "S").direction.?);
    const wide = try lay(single, .{ .max_width = 400 });
    try expectEqual(sem_graph.Direction.TD, wide.direction);
    try expectEqual(sem_graph.Direction.LR, frame(wide, "S").direction.?);
}

test "layoutChild never widens: rotation rejected when it does not reduce width" {
    defer @import("../kit_test.zig").reset();
    const s = try lay("flowchart TD\nTop\nsubgraph S\ndirection LR\nx[wwwwwwwwwwwwwwww]\nend\nTop --> x", .{ .max_width = 8 });
    try expectEqual(sem_graph.Direction.LR, frame(s, "S").direction.?);
}
