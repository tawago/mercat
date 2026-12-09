const std = @import("std");
const kit = @import("../../kit_test.zig");
const prim = @import("prim");
const sketch = @import("../sketch.zig");
const lattice = @import("../lattice.zig");
const labels = @import("labels.zig");
const raster = @import("../raster.zig");

const testing = std.testing;
const pts = kit.pts;
const Form = labels.Form;

const Placed = struct {
    lat: lattice.Lattice,
    plan: labels.LabelPlan,

    fn rows(p: Placed, y: usize, want: []const u8) !void {
        try kit.expectRows(p.lat, y, want);
    }

    fn form(p: Placed) ?Form {
        return p.plan.edges[0].form;
    }
};

fn place(lat: lattice.Lattice, s: sketch.Sketch) !Placed {
    var l = lat;
    const plan = try labels.rasterizeLabels(kit.arena(), &l, s);
    return .{ .lat = l, .plan = plan };
}

fn grid(w: u32, h: u32) !lattice.Lattice {
    return kit.makeLattice(kit.arena(), w, h);
}

fn onEdge(lat: lattice.Lattice, edge: sketch.EdgePath) !Placed {
    var s = kit.emptySketch(lat.width, lat.height, .LR);
    s.edges = try kit.arena().dupe(sketch.EdgePath, &.{edge});
    return place(lat, s);
}

fn labelled(lat: lattice.Lattice, id: u32, poly: []const sketch.Point, text: []const u8) !Placed {
    return onEdge(lat, kit.makeEdge(id, poly, .{ .label = text }));
}

fn onTaps(lat: lattice.Lattice, stem: []const sketch.Point, crossbar: [4]i32, taps: []const sketch.Tap) !Placed {
    var s = kit.emptySketch(lat.width, lat.height, .TD);
    s.rails = try kit.arena().dupe(sketch.Rail, &.{.{ .pivot = 0, .stem = stem, .crossbar = .{ .{ .x = crossbar[0], .y = crossbar[1] }, .{ .x = crossbar[2], .y = crossbar[3] } }, .taps = taps, .kind = .solid }});
    return place(lat, s);
}

fn stamp(lat: lattice.Lattice, edge: u32, poly: []const sketch.Point) void {
    for (poly[0 .. poly.len - 1], poly[1..]) |p, q| {
        const d = sketch.Dir4.of(p, q).?;
        var c = p;
        while (true) : (c = c.step(d)) {
            const cell = lat.at(@intCast(c.x), @intCast(c.y));
            if (cell.occupant != .edge_segment) cell.* = kit.seg(edge, "", .{});
            var mask = cell.neighbours.toMask();
            if (!c.eql(p)) mask |= @as(u4, 1) << @intFromEnum(d.reverse());
            if (!c.eql(q)) mask |= @as(u4, 1) << @intFromEnum(d);
            cell.neighbours = lattice.Neighbours.fromMask(mask);
            if (c.eql(q)) break;
        }
    }
}

const short = pts(&.{ 1, 3, 4, 3 });

fn shortRun() !lattice.Lattice {
    const lat = try grid(8, 7);
    stamp(lat, 42, short);
    return lat;
}

test "a beside label goes over the middle of its run, under it when the row above is off the grid, and one place on in middle-out order when the middle is taken" {
    defer @import("../../kit_test.zig").reset();
    try (try labelled(try shortRun(), 42, short, "x")).rows(2, "  x\n ╶──╴");

    const top = try grid(10, 4);
    stamp(top, 9, pts(&.{ 1, 0, 5, 0 }));
    try (try labelled(top, 9, pts(&.{ 1, 0, 5, 0 }), "lbl")).rows(0, " ╶───╴\n   lbl");

    const taken = try shortRun();
    taken.at(2, 2).* = kit.seg(7, "nw", .{});
    try (try labelled(taken, 42, short, "x")).rows(2, "  ┘x\n ╶──╴");
}

test "an edge label with no free cell is dropped for room; one on an unrouted edge is omitted for its host and keeps its origin" {
    defer @import("../../kit_test.zig").reset();
    const crowded = try labelled(try grid(10, 1), 9, pts(&.{ 1, 0, 5, 0 }), "lbl");
    try testing.expectEqual(labels.Omission.no_room, crowded.plan.edges[0].omitted.?);
    try testing.expectEqual([2]u32{ 1, 1 }, .{ crowded.plan.dropped(), crowded.plan.omittedRouted() });

    const unrouted = try onEdge(try grid(10, 6), kit.makeEdge(9, &.{}, .{ .label = "lbl", .origin = 4 }));
    try testing.expectEqual(labels.Omission.unrouted_host, unrouted.plan.edges[0].omitted.?);
    try testing.expectEqual([2]u32{ 1, 0 }, .{ unrouted.plan.dropped(), unrouted.plan.omittedRouted() });
    try testing.expectEqual(@as(u32, 4), unrouted.plan.edges[0].origin);
}

test "beside a vertical run the label stands at the anchor layout reserved, on either side" {
    defer @import("../../kit_test.zig").reset();
    const poly = pts(&.{ 10, 2, 10, 4 });
    for ([2]bool{ false, true }) |left| {
        const lat = try grid(20, 10);
        stamp(lat, 1, poly);
        var e = kit.makeEdge(1, poly, .{ .label = "abc" });
        e.label_left_of_run = left;
        const placed = try onEdge(lat, e);
        const want = if (left) prim.leftOfRailAnchor(10, 2, 10, 4, 3) else prim.edgeLabelAnchor(10, 2, 10, 4, 3, .{});
        try placed.rows(@intCast(want.y), if (left) "      abc │" else "          │ abc");
        try testing.expectEqual(@as(u21, 'a'), kit.textAt(placed.lat, @intCast(want.x), @intCast(want.y)));
    }
}

test "the longest own run hosts the label first; a short own run that takes it on the run beats a place beside the long one, and counts as displaced" {
    defer @import("../../kit_test.zig").reset();
    const long = try grid(16, 18);
    const elbow = pts(&.{ 2, 0, 2, 5, 8, 5, 8, 15 });
    stamp(long, 3, elbow);
    const first = try onEdge(long, kit.makeEdge(3, elbow, .{ .to = 9, .label = "ok" }));
    try first.rows(10, "        ok");
    try testing.expectEqual(@as(u21, 0), kit.textAt(first.lat, 2, 2));
    try testing.expectEqual(Form.on_run, first.form().?);
    try testing.expectEqual(@as(u32, 0), first.plan.displaced());

    const lat = try grid(26, 12);
    const bend = pts(&.{ 1, 3, 20, 3, 20, 8 });
    stamp(lat, 4, bend);
    lat.at(10, 3).occupant.edge_segment.cohabit = .joined;
    const second = try onEdge(lat, kit.makeEdge(4, bend, .{ .to = 9, .label = "ok" }));
    try second.rows(4, "                    │\n                    ok");
    try testing.expectEqual(Form.on_run, second.form().?);
    try testing.expectEqual(@as(u32, 1), second.plan.displaced());
    try testing.expectEqual(@as(u32, 2), kit.textCells(second.lat));
}

fn dropper(head_y: u32, ink: kit.Ink) !lattice.Lattice {
    const lat = try grid(12, 9);
    lat.at(5, 1).* = kit.seg(7, "ns", .{ .role = .fan_out_rail });
    kit.fill(lat, 5, 2, 5, head_y - 1, kit.seg(7, "ns", ink));
    lat.at(5, head_y).* = kit.head(7, .south, "n");
    return lat;
}

fn tapOn(lat: lattice.Lattice, head_y: i32) !Placed {
    return onTaps(lat, pts(&.{ 2, 0, 2, 1 }), .{ 2, 1, 8, 1 }, &.{.{ .edge = 7, .node = 1, .at = .{ .x = 5, .y = 1 }, .landing = .{ .x = 5, .y = head_y + 1 }, .label = "ok" }});
}

test "a tap label interrupts its own dropper for one row, a run cell above and below it; a foreign run meeting it end-on does not refuse it" {
    defer @import("../../kit_test.zig").reset();
    for ([2]bool{ false, true }) |foreign| {
        const lat = try dropper(5, .{ .role = .fan_out_dropper });
        if (foreign) lat.at(7, 3).* = kit.seg(99, "ns", .{});
        const placed = try tapOn(lat, 5);
        try placed.rows(1, if (foreign) "     │\n     │\n     ok│\n     │\n     ▼" else "     │\n     │\n     ok\n     │\n     ▼");
        try testing.expectEqual(Form.on_run, placed.form().?);
        try testing.expectEqual([2]u32{ 0, 0 }, .{ placed.plan.dropped(), placed.plan.displaced() });
    }
}

test "a dropper refuses its label on the row beside the head, on a rail cell, where another tap shares the drop, and when it is one cell long" {
    defer @import("../../kit_test.zig").reset();
    const Row = struct { head_y: u32, ink: kit.Ink = .{ .role = .fan_out_dropper }, rail_at_3: bool = false, row: u32 = 3 };
    const rows = [_]Row{
        .{ .head_y = 4 },
        .{ .head_y = 5, .rail_at_3 = true },
        .{ .head_y = 5, .ink = .{ .role = .fan_out_dropper, .cohabit = .joined } },
        .{ .head_y = 3, .row = 2 },
    };
    for (rows) |r| {
        const lat = try dropper(r.head_y, r.ink);
        if (r.rail_at_3) lat.at(5, 3).* = kit.seg(7, "ns", .{ .role = .fan_out_rail });
        const placed = try tapOn(lat, @intCast(r.head_y));
        try testing.expect(placed.form() != .on_run);
        try testing.expectEqual(@as(u21, 0), kit.textAt(placed.lat, 5, r.row));
    }
}

test "tap labels are set into their own droppers, never beside the crossbar; one with no faithful place by its dropper is omitted" {
    defer @import("../../kit_test.zig").reset();
    const lat = try grid(30, 15);
    stamp(lat, 1, pts(&.{ 5, 3, 20, 3 }));
    for (5..21) |x| lat.at(@intCast(x), 3).occupant.edge_segment.role = .fan_out_rail;
    stamp(lat, 1, pts(&.{ 12, 3, 12, 8 }));
    stamp(lat, 2, pts(&.{ 5, 3, 5, 12 }));
    const both = try onTaps(lat, pts(&.{ 5, 8, 5, 3 }), .{ 5, 3, 20, 3 }, &.{
        .{ .edge = 1, .node = 10, .at = .{ .x = 12, .y = 3 }, .landing = .{ .x = 12, .y = 8 }, .label = "ab" },
        .{ .edge = 2, .node = 11, .at = .{ .x = 5, .y = 3 }, .landing = .{ .x = 5, .y = 12 }, .label = "cd" },
    });
    for (both.plan.edges) |el| try testing.expectEqual(Form.on_run, el.form.?);
    try both.rows(4, "     │      │\n     │      ab\n     │      │\n     cd     │");
    try testing.expectEqual(@as(u32, 4), kit.textCells(both.lat));

    const tight = try grid(22, 11);
    stamp(tight, 5, pts(&.{ 2, 3, 18, 3 }));
    stamp(tight, 5, pts(&.{ 5, 3, 5, 10 }));
    stamp(tight, 6, pts(&.{ 18, 3, 18, 10 }));
    const none = try onTaps(tight, pts(&.{ 2, 1, 2, 3 }), .{ 2, 3, 18, 3 }, &.{
        .{ .edge = 5, .node = 1, .at = .{ .x = 5, .y = 3 }, .landing = .{ .x = 5, .y = 10 } },
        .{ .edge = 6, .node = 2, .at = .{ .x = 18, .y = 3 }, .landing = .{ .x = 18, .y = 10 }, .label = "long label" },
    });
    try testing.expectEqual(labels.Omission.no_faithful_place, none.plan.edges[0].omitted.?);
    try testing.expectEqual(@as(u32, 0), kit.textCells(none.lat));
}

fn column(box_x: ?u32, node: u32) !Placed {
    const lat = try grid(12, 8);
    kit.fill(lat, 5, 1, 5, 5, kit.seg(3, "ns", .{}));
    if (box_x) |x| kit.fill(lat, x, 1, x, 5, kit.wall(node, .edge_w, ""));
    return onEdge(lat, kit.makeEdge(3, pts(&.{ 5, 0, 5, 6 }), .{ .label = "ok", .sides = .{ .south, .north } }));
}

test "a private vertical run hosts its label; a foreign box two blanks along the row refuses it, three blanks does not; a touching box refuses it unless the edge ends there" {
    defer @import("../../kit_test.zig").reset();
    try (try column(null, 0)).rows(2, "     │\n     ok\n     │");
    const Row = struct { x: u32, node: u32, on_run: bool };
    for ([_]Row{ .{ .x = 9, .node = 9, .on_run = false }, .{ .x = 10, .node = 9, .on_run = true }, .{ .x = 7, .node = 9, .on_run = false }, .{ .x = 7, .node = 1, .on_run = true } }) |r| {
        try testing.expectEqual(r.on_run, (try column(r.x, r.node)).form() == .on_run);
    }
}

test "a routed fan-in member hosts its label on its own dropper, centred on the run" {
    defer @import("../../kit_test.zig").reset();
    const lat = try grid(14, 8);
    kit.fill(lat, 5, 1, 5, 3, kit.seg(3, "ns", .{ .role = .fan_in_dropper }));
    const placed = try onEdge(lat, kit.makeEdge(3, pts(&.{ 5, 0, 5, 4, 9, 4 }), .{ .label = "grpc", .role = .fan_in_dropper, .sides = .{ .south, .north } }));
    try placed.rows(1, "     │\n    grpc\n     │");
    try testing.expectEqual(Form.on_run, placed.form().?);
}

const long_h = pts(&.{ 2, 4, 12, 4 });
const tight_h = pts(&.{ 2, 4, 7, 4 });

fn rowRun(x1: u32) !lattice.Lattice {
    const lat = try grid(16, 9);
    kit.fill(lat, 3, 4, x1, 4, kit.seg(7, "ew", .{}));
    return lat;
}

test "a label sits inline in its own horizontal run with a run cell on each flank; foreign ink above the run does not refuse it" {
    defer @import("../../kit_test.zig").reset();
    try (try labelled(try rowRun(11), 7, long_h, "ok")).rows(4, "   ───ok────");
    const lat = try rowRun(6);
    lat.at(4, 3).* = kit.seg(99, "ew", .{});
    const placed = try labelled(lat, 7, tight_h, "ok");
    try placed.rows(3, "    ─\n   ─ok─");
    try testing.expectEqual(Form.on_run, placed.form().?);
}

test "a horizontal run refuses its label inline on a shared crossbar cell, beside a corner or a head, when it is too short, and anywhere along a stretch that holds a collinear joined cell" {
    defer @import("../../kit_test.zig").reset();
    const Change = enum { crossbar_cell, corner_flank, head_flank, too_short, joined };
    for (std.enums.values(Change)) |m| {
        const lat = try rowRun(switch (m) {
            .head_flank, .too_short => 5,
            .joined => 11,
            else => 6,
        });
        switch (m) {
            .crossbar_cell => lat.at(4, 4).* = kit.seg(7, "ew", .{ .role = .fan_out_rail }),
            .corner_flank => lat.at(3, 4).neighbours.n = true,
            .head_flank => lat.at(6, 4).* = kit.head(7, .east, "w"),
            .joined => lat.at(10, 4).* = kit.seg(7, "ew", .{ .cohabit = .joined }),
            .too_short => {},
        }
        const placed = try labelled(lat, 7, switch (m) {
            .too_short => pts(&.{ 2, 4, 6, 4 }),
            .joined => long_h,
            else => tight_h,
        }, "ok");
        try testing.expect(placed.form() != .on_run);
        for (3..6) |x| try testing.expect(placed.lat.atConst(@intCast(x), 4).occupant == .edge_segment);
    }
}

test "a crossed run stays private: the label is set in clear of the piercing cell, whichever edge wrote first" {
    defer @import("../../kit_test.zig").reset();
    for ([2]lattice.Cell{ kit.seg(7, "ew", .{ .cohabit = .crossed }), kit.seg(9, "ns", .{}) }, [2][]const u8{ "   ─ok──────", "   ─ok─│────" }) |pierced, want| {
        const lat = try rowRun(11);
        lat.at(7, 4).* = pierced;
        const placed = try labelled(lat, 7, long_h, "ok");
        try placed.rows(4, want);
        try testing.expectEqual(Form.on_run, placed.form().?);
    }
}

test "the longer own stretch is tried first; equal stretches go in polyline order" {
    defer @import("../../kit_test.zig").reset();
    const Row = struct { x1: u32, end: i32, y: usize, want: []const u8 };
    for ([_]Row{ .{ .x1 = 13, .end = 14, .y = 6, .want = "      ───ok───" }, .{ .x1 = 9, .end = 10, .y = 3, .want = "     ok" } }) |r| {
        const lat = try grid(18, 10);
        kit.fill(lat, 5, 2, 5, 5, kit.seg(7, "ns", .{ .role = .fan_out_dropper }));
        kit.fill(lat, 6, 6, r.x1, 6, kit.seg(7, "ew", .{}));
        const poly = try kit.arena().dupe(sketch.Point, &.{ .{ .x = 5, .y = 1 }, .{ .x = 5, .y = 6 }, .{ .x = r.end, .y = 6 } });
        const placed = try onEdge(lat, kit.makeEdge(7, poly, .{ .label = "ok", .sides = .{ .south, .west } }));
        try placed.rows(r.y, r.want);
        try testing.expectEqual(@as(u32, 2), kit.textCells(placed.lat));
    }
}

test "a private stretch that runs straight into a foreign run is refused; one blank between them frees it" {
    defer @import("../../kit_test.zig").reset();
    for ([2]u32{ 12, 13 }) |x0| {
        const lat = try rowRun(11);
        kit.fill(lat, x0, 4, 14, 4, kit.seg(9, "ew", .{}));
        try testing.expectEqual(x0 == 13, (try labelled(lat, 7, long_h, "ok")).form() == .on_run);
    }
}

test "beside: a foreign run alongside as near as the own run refuses the place, one strictly farther does not; the nearest own run sets that distance, not only the host" {
    defer @import("../../kit_test.zig").reset();
    const tied = try shortRun();
    kit.fill(tied, 0, 1, 7, 1, kit.seg(9, "ew", .{}));
    kit.fill(tied, 0, 5, 7, 5, kit.seg(9, "ew", .{}));
    const refused = try labelled(tied, 42, short, "x");
    try testing.expectEqual(labels.Omission.no_faithful_place, refused.plan.edges[0].omitted.?);
    try testing.expectEqual(@as(u32, 0), kit.textCells(tied));

    const far = try shortRun();
    kit.fill(far, 0, 0, 7, 0, kit.seg(9, "ew", .{}));
    const placed = try labelled(far, 42, short, "x");
    try placed.rows(2, "  x");
    try testing.expectEqual(Form.beside_run, placed.form().?);

    const bent = try grid(9, 9);
    stamp(bent, 42, pts(&.{ 4, 1, 8, 1, 8, 7 }));
    kit.fill(bent, 2, 0, 2, 8, kit.seg(9, "ns", .{}));
    try (try labelled(bent, 42, pts(&.{ 4, 1, 8, 1, 8, 7 }), "abc")).rows(2, "  │ abc │");
}

test "beside a vertical run a parallel foreign run at the own distance past the label's far end refuses that side" {
    defer @import("../../kit_test.zig").reset();
    for ([2]u32{ 8, 9 }, [2][]const u8{ "ab │    │", "   │ ab  │" }) |x, want| {
        const lat = try grid(12, 5);
        stamp(lat, 42, pts(&.{ 3, 1, 3, 3 }));
        kit.fill(lat, x, 0, x, 4, kit.seg(9, "ns", .{}));
        try (try labelled(lat, 42, pts(&.{ 3, 1, 3, 3 }), "ab")).rows(2, want);
    }
}

test "beside: shared ink, foreign ink or rail interior on the run across from the label refuses it; so does a run whose only near own ink is a head" {
    defer @import("../../kit_test.zig").reset();
    for ([_]lattice.Cell{ kit.seg(42, "ew", .{ .cohabit = .joined }), kit.seg(9, "ew", .{}), kit.seg(42, "ew", .{ .role = .fan_out_rail }) }) |cell| {
        const lat = try shortRun();
        kit.fill(lat, 2, 3, 3, 3, cell);
        try testing.expectEqual(labels.Omission.no_faithful_place, (try labelled(lat, 42, short, "x")).plan.edges[0].omitted.?);
        try testing.expectEqual(@as(u32, 0), kit.textCells(lat));
    }
    const lat = try grid(12, 4);
    lat.at(3, 0).* = kit.wall(0, .edge_s, "");
    lat.at(3, 1).* = kit.head(42, .south, "n");
    lat.at(3, 2).* = kit.wall(1, .edge_n, "");
    const headed = try labelled(lat, 42, pts(&.{ 3, 0, 3, 2 }), "ab");
    try testing.expectEqual(labels.Omission.no_faithful_place, headed.plan.edges[0].omitted.?);
    try testing.expectEqual(@as(u32, 0), kit.textCells(lat));
}

test "beside: touching a foreign box refuses the place, touching an own end box does not; corners, heads and runs that meet the label end-on or diagonally do not pull it" {
    defer @import("../../kit_test.zig").reset();
    for ([2]u32{ 7, 1 }, [2]u32{ 3, 2 }) |node, x| {
        const lat = try shortRun();
        lat.at(2, 1).* = kit.wall(node, .edge_s, "");
        const placed = try labelled(lat, 42, short, "x");
        try testing.expectEqual(@as(u21, 'x'), kit.textAt(placed.lat, x, 2));
        try testing.expectEqual(@as(u32, 1), kit.textCells(placed.lat));
    }
    const lat = try shortRun();
    lat.at(2, 0).* = kit.seg(9, "ns", .{});
    lat.at(2, 1).* = kit.seg(9, "n", .{});
    lat.at(1, 1).* = kit.seg(8, "sw", .{});
    lat.at(3, 2).* = kit.head(8, .east, "w");
    lat.at(0, 2).* = kit.seg(7, "ew", .{});
    lat.at(1, 2).* = kit.seg(7, "w", .{});
    const placed = try labelled(lat, 42, short, "x");
    try testing.expectEqual(Form.beside_run, placed.form().?);
    try placed.rows(2, "─╴x▶");
}

fn drawn(w: u32, h: u32, nodes: []const sketch.NodePlacement, clusters: []const sketch.ClusterFrame) !raster.RasterReport {
    var s = kit.emptySketch(w, h, .TD);
    s.nodes = nodes;
    s.clusters = clusters;
    return raster.rasterize(kit.arena(), s, .bridge);
}

fn boxed(w: u32, h: u32, lines: []const []const u8) sketch.NodePlacement {
    return .{ .id = 1, .rect = .{ .x = 0, .y = 0, .w = w, .h = h }, .shape = .rect, .lines = lines, .cluster_id = null };
}

test "a node label is centred, cut with an ellipsis when it does not fit, and laid out by display cells: a wide scalar is a head and a continuation, a grapheme of several scalars one interned glyph" {
    defer @import("../../kit_test.zig").reset();
    const family = "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}";
    const Row = struct { w: u32, line: []const u8, want: []const u8, glyph_width: ?u8 = null };
    const rows = [_]Row{
        .{ .w = 7, .line = "Hi", .want = "│ Hi  │" },
        .{ .w = 5, .line = "Hello", .want = "│He…│" },
        .{ .w = 8, .line = "日本語", .want = "│日本語│" },
        .{ .w = 6, .line = "cafe\u{0301}", .want = "│cafe\u{0301}│", .glyph_width = 1 },
        .{ .w = 6, .line = family ++ " x", .want = "│" ++ family ++ " x│", .glyph_width = 2 },
    };
    for (rows) |r| {
        const report = try drawn(r.w, 3, &.{boxed(r.w, 3, &.{r.line})}, &.{});
        try kit.expectRows(report.lattice, 1, r.want);
        try testing.expectEqual(@as(u32, 0), report.labels_dropped);
        try testing.expectEqual(@as(usize, @intFromBool(r.glyph_width != null)), report.lattice.glyphs.len);
        if (r.glyph_width) |gw| try testing.expectEqual(gw, report.lattice.glyphs[0].width);
    }
    try testing.expectEqual(lattice.Occupant.label_cont, std.meta.activeTag((try drawn(8, 3, &.{boxed(8, 3, &.{"日本語"})}, &.{})).lattice.atConst(2, 1).occupant));
}

test "a wide node glyph whose second cell is not this node's interior is refused whole" {
    defer @import("../../kit_test.zig").reset();
    const lat = try grid(12, 5);
    kit.fill(lat, 1, 1, 6, 1, .{ .occupant = .{ .node_interior = 1 }, .neighbours = .{} });
    lat.at(2, 1).* = .{ .occupant = .{ .node_interior = 9 }, .neighbours = .{} };
    var s = kit.emptySketch(12, 5, .TD);
    s.nodes = &.{boxed(8, 3, &.{"日本語"})};
    try (try place(lat, s)).rows(1, "   本語");
}

test "a head line is centred, feature lines start one column in or at the outline when no padding is left, and a rule row holds no text" {
    defer @import("../../kit_test.zig").reset();
    for ([2]u32{ 13, 12 }, [2][]const u8{ "│    Pet    │\n├───────────┤\n│ +age      │\n│ +name: Str│", "│   Pet    │\n├──────────┤\n│+age      │\n│+name: Str│" }) |w, want| {
        var n = boxed(w, 6, &.{ "Pet", "+age", "+name: Str" });
        n.head_lines = 1;
        n.rules = &.{2};
        const report = try drawn(w, 6, &.{n}, &.{});
        try kit.expectRows(report.lattice, 1, want);
        try testing.expectEqual(@as(u32, 0), report.labels_dropped);
    }
}

test "a cluster title overwrites the top of its boundary between two blanks and advances by display cells" {
    defer @import("../../kit_test.zig").reset();
    for ([2][]const u8{ "Sub", "日本" }, [2]u32{ 8, 12 }, [2][]const u8{ "┌─ Sub ┐", "┌─ 日本 ───┐" }) |title, w, want| {
        const report = try drawn(w, 4, &.{}, &.{.{ .id = 3, .rect = .{ .x = 0, .y = 0, .w = w, .h = 4 }, .parent_id = null, .label = title, .depth = 0 }});
        try kit.expectRows(report.lattice, 0, want);
        try testing.expectEqual(@as(u32, 0), report.labels_dropped);
    }
}

test "an edge label claims display cells: a wide one is dropped rather than overwrite ink beside it, a flag and a wide scalar are each a head and a continuation, and a continuation counts as a label neighbour" {
    defer @import("../../kit_test.zig").reset();
    const crowded = try grid(8, 4);
    crowded.at(4, 2).* = kit.seg(77, "ns", .{});
    const dropped = try labelled(crowded, 42, pts(&.{ 1, 3, 5, 3 }), "日本");
    try testing.expectEqual(@as(u32, 1), dropped.plan.dropped());
    try testing.expectEqual(@as(u32, 77), crowded.at(4, 2).occupant.edge_segment.edge);

    const lat = try grid(12, 6);
    stamp(lat, 42, pts(&.{ 1, 3, 8, 3 }));
    const flag = try labelled(lat, 42, pts(&.{ 1, 3, 8, 3 }), "\u{1F1EF}\u{1F1F5} 日");
    try flag.rows(2, "    \u{1F1EF}\u{1F1F5} 日");
    try testing.expectEqualStrings("\u{1F1EF}\u{1F1F5}", flag.lat.glyphs[0].bytes);
    try testing.expectEqual(@as(u32, 5), kit.textCells(flag.lat));

    for ([2]bool{ true, false }) |cont| {
        const flank = try grid(8, 4);
        stamp(flank, 5, pts(&.{ 3, 3, 6, 3 }));
        flank.at(2, 2).* = .{ .occupant = .{ .label_char = '日' }, .neighbours = .{} };
        if (cont) flank.at(3, 2).* = .{ .occupant = .label_cont, .neighbours = .{} };
        try testing.expectEqual(@as(u32, @intFromBool(cont)), (try labelled(flank, 5, pts(&.{ 3, 3, 6, 3 }), "ab")).plan.dropped());
    }
}

test "the relation of a cell to a host: own ink reads by its cohabitation, foreign ink by its line, boxes by the host's ends" {
    defer @import("../../kit_test.zig").reset();
    const R = labels.Relation;
    const Row = struct { i32, i32, ?lattice.Cell, R };
    const rows = [_]Row{
        .{ 0, 1, kit.seg(9, "ew", .{}), .private },
        .{ 1, 1, kit.seg(9, "ew", .{ .cohabit = .crossed }), .piercing },
        .{ 2, 1, kit.seg(9, "ew", .{ .cohabit = .joined }), .joined },
        .{ 3, 1, kit.seg(9, "ew", .{ .role = .fan_out_rail }), .rail_interior },
        .{ 4, 1, kit.seg(8, "ns", .{}), .piercing },
        .{ 5, 1, kit.seg(8, "ew", .{}), .foreign_run },
        .{ 6, 2, kit.seg(8, "ns", .{}), .foreign_run },
        .{ 7, 1, kit.head(9, .east, "w"), .decoration },
        .{ 0, 0, kit.wall(1, .edge_s, ""), .own_box },
        .{ 1, 0, .{ .occupant = .{ .node_interior = 5 }, .neighbours = .{} }, .foreign_box },
        .{ 2, 0, .{ .occupant = .{ .cluster_border = .{ .cluster = 0, .role = .edge_s } }, .neighbours = .{} }, .frame },
        .{ 3, 0, .{ .occupant = .{ .label_char = 'Q' }, .neighbours = .{} }, .label },
        .{ 4, 0, null, .none },
        .{ -1, 1, null, .none },
    };
    const lat = try grid(8, 4);
    for (rows) |r| if (r[2]) |cell| {
        lat.at(@intCast(r[0]), @intCast(r[1])).* = cell;
    };
    const h = labels.Host.of(9, .{ 1, 2 }, .{ .x = 0, .y = 1 }, .{ .x = 7, .y = 1 });
    for (rows) |r| try testing.expectEqual(r[3], labels.relationAt(&lat, h, r[0], r[1]));
}

const Read = struct { i32, i32, i32, bool };

fn readingsOf(nodes: []const sketch.NodePlacement, poly: ?[]const sketch.Point, head: bool, rails: []const sketch.Rail, side: []const bool) ![]const labels.Reading {
    var s = kit.emptySketch(40, 40, .TD);
    s.nodes = nodes;
    if (poly) |p| s.edges = try kit.arena().dupe(sketch.EdgePath, &.{kit.makeEdge(0, p, .{ .arrow_to = if (head) .filled else .none })});
    s.rails = rails;
    s.end_side = side;
    return labels.readings(kit.arena(), s);
}

fn expectReads(all: []const labels.Reading, count: usize, rows: []const Read) !void {
    try testing.expectEqual(count, all.len);
    for (rows) |r| try testing.expectEqual(r[3], labels.reads(all, r[0], r[1], r[2]));
}

const stacked = [_]sketch.NodePlacement{ kit.mkPlacement(0, .{ .x = 0, .y = 0, .w = 5, .h = 3 }), kit.mkPlacement(1, .{ .x = 0, .y = 12, .w = 5, .h = 3 }), kit.mkPlacement(2, .{ .x = 8, .y = 12, .w = 5, .h = 3 }) };

test "an edge the Graph gives no end side has no end reading, so a flowchart's mid labels go where they always went" {
    defer @import("../../kit_test.zig").reset();
    try expectReads(try readingsOf(&stacked, pts(&.{ 2, 2, 2, 12 }), true, &.{}, &.{}), 0, &.{});
    try expectReads(try readingsOf(&stacked, pts(&.{ 2, 2, 2, 12 }), true, &.{}, &.{false}), 0, &.{});
}

test "right of a vertical end run a text reads as the end from beside the head's base to the nearer half, and never on the other side; a middle point on a straight run does not cut the reading short" {
    defer @import("../../kit_test.zig").reset();
    try expectReads(try readingsOf(&stacked, pts(&.{ 2, 2, 2, 12 }), true, &.{}, &.{true}), 2, &.{ .{ 3, 3, 1, true }, .{ 3, 6, 4, true }, .{ 3, 7, 1, false }, .{ 3, 10, 1, true }, .{ 3, 11, 1, false }, .{ -3, 6, 4, false }, .{ 4, 6, 1, false } });
    try expectReads(try readingsOf(&stacked, pts(&.{ 2, 2, 2, 4, 2, 12 }), true, &.{}, &.{true}), 2, &.{.{ 3, 5, 1, true }});
}

test "below a horizontal end run a text reads as the end where a cell stands under a host cell, and under the tip by its first cell at a left face and its last at a right face" {
    defer @import("../../kit_test.zig").reset();
    const nodes = [_]sketch.NodePlacement{ stacked[0], kit.mkPlacement(1, .{ .x = 20, .y = 0, .w = 5, .h = 3 }) };
    try expectReads(try readingsOf(&nodes, pts(&.{ 4, 1, 20, 1 }), false, &.{}, &.{true}), 2, &.{ .{ 6, 2, 3, true }, .{ 6, 0, 3, false }, .{ 12, 2, 1, false }, .{ 1, 2, 5, true }, .{ 0, 2, 5, false }, .{ 19, 2, 4, true }, .{ 20, 2, 4, false } });
}

test "the ends of relations drawn on a shared tree read too: the pivot's end of the stem and each tap's end" {
    defer @import("../../kit_test.zig").reset();
    const taps = [_]sketch.Tap{
        .{ .edge = 0, .node = 1, .at = .{ .x = 2, .y = 6 }, .landing = .{ .x = 2, .y = 12 } },
        .{ .edge = 1, .node = 2, .at = .{ .x = 10, .y = 6 }, .landing = .{ .x = 10, .y = 12 } },
    };
    const rails = [_]sketch.Rail{.{ .pivot = 0, .stem = pts(&.{ 2, 2, 2, 6 }), .crossbar = .{ .{ .x = 2, .y = 6 }, .{ .x = 10, .y = 6 } }, .taps = &taps, .kind = .solid }};
    try expectReads(try readingsOf(&stacked, null, false, &rails, &.{ true, true }), 4, &.{ .{ 3, 4, 1, true }, .{ 11, 9, 1, true }, .{ 11, 5, 1, false } });
    try expectReads(try readingsOf(&stacked, null, false, &rails, &.{ false, false }), 0, &.{});
}
