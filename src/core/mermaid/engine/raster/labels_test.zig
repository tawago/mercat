const std = @import("std");
const kit = @import("../../kit_test.zig");
const prim = @import("prim");
const sketch = @import("../sketch.zig");
const lattice = @import("../lattice.zig");
const labels = @import("labels.zig");

const testing = std.testing;
const ELLIPSIS: u21 = 0x2026;

fn fillNodeInterior(lat: *lattice.Lattice, rect: sketch.Rect, nid: u32) void {
    var y: i32 = rect.y + 1;
    while (y < rect.bottom() - 1) : (y += 1) {
        var x: i32 = rect.x + 1;
        while (x < rect.right() - 1) : (x += 1) {
            lat.at(@intCast(x), @intCast(y)).* = .{
                .occupant = .{ .node_interior = nid },
                .neighbours = .{},
            };
        }
    }
}

fn cellChar(lat: lattice.Lattice, x: u32, y: u32) u21 {
    return switch (lat.atConst(x, y).occupant) {
        .label_char => |c| c,
        else => 0,
    };
}

test "node label fits centered" {
    const alloc = kit.arena();

    var lat = try kit.makeLattice(alloc, 10, 5);
    const rect: sketch.Rect = .{ .x = 0, .y = 0, .w = 7, .h = 3 };
    fillNodeInterior(&lat, rect, 1);

    const nodes = [_]sketch.NodePlacement{.{
        .id = 1,
        .rect = rect,
        .shape = .rect,
        .lines = &.{"Hi"},
        .cluster_id = null,
    }};
    var s = kit.emptySketch(10, 5, .TD);
    s.nodes = &nodes;

    const plan = try labels.rasterizeLabels(alloc, &lat, s);
    try testing.expectEqual(@as(u32, 0), plan.dropped());

    try testing.expectEqual(@as(u21, 'H'), cellChar(lat, 2, 1));
    try testing.expectEqual(@as(u21, 'i'), cellChar(lat, 3, 1));
}

test "node label truncated ends in an ellipsis" {
    const alloc = kit.arena();

    var lat = try kit.makeLattice(alloc, 10, 5);
    const rect: sketch.Rect = .{ .x = 0, .y = 0, .w = 5, .h = 3 };
    fillNodeInterior(&lat, rect, 7);

    const nodes = [_]sketch.NodePlacement{.{
        .id = 7,
        .rect = rect,
        .shape = .rect,
        .lines = &.{"Hello"},
        .cluster_id = null,
    }};
    var s = kit.emptySketch(10, 5, .TD);
    s.nodes = &nodes;

    const plan = try labels.rasterizeLabels(alloc, &lat, s);
    try testing.expectEqual(@as(u32, 0), plan.dropped());

    try testing.expectEqual(@as(u21, 'H'), cellChar(lat, 1, 1));
    try testing.expectEqual(@as(u21, 'e'), cellChar(lat, 2, 1));
    try testing.expectEqual(ELLIPSIS, cellChar(lat, 3, 1));
}

test "cluster label overwrites top border" {
    const alloc = kit.arena();

    var lat = try kit.makeLattice(alloc, 12, 6);
    var x: u32 = 0;
    while (x < 8) : (x += 1) {
        lat.at(x, 0).* = .{
            .occupant = .{ .cluster_border = .{ .cluster = 3, .role = .edge_n } },
            .neighbours = .{},
        };
    }

    const clusters = [_]sketch.ClusterFrame{.{
        .id = 3,
        .rect = .{ .x = 0, .y = 0, .w = 8, .h = 4 },
        .parent_id = null,
        .label = "Sub",
        .depth = 0,
    }};
    var s = kit.emptySketch(12, 6, .TD);
    s.clusters = &clusters;

    const plan = try labels.rasterizeLabels(alloc, &lat, s);
    try testing.expectEqual(@as(u32, 0), plan.dropped());

    try testing.expectEqual(@as(u21, ' '), cellChar(lat, 2, 0));
    try testing.expectEqual(@as(u21, 'S'), cellChar(lat, 3, 0));
    try testing.expectEqual(@as(u21, 'u'), cellChar(lat, 4, 0));
    try testing.expectEqual(@as(u21, 'b'), cellChar(lat, 5, 0));
    try testing.expectEqual(@as(u21, ' '), cellChar(lat, 6, 0));
}

test "edge label fits above midpoint" {
    const alloc = kit.arena();

    var lat = try kit.makeLattice(alloc, 10, 6);
    const poly = [_]sketch.Point{ .{ .x = 1, .y = 3 }, .{ .x = 4, .y = 3 } };
    stampPolyline(&lat, 42, &poly);
    const edges = [_]sketch.EdgePath{kit.makeEdge(42, &poly, .{ .label = "x" })};
    var s = kit.emptySketch(10, 6, .LR);
    s.edges = &edges;

    const plan = try labels.rasterizeLabels(alloc, &lat, s);
    try testing.expectEqual(@as(u32, 0), plan.dropped());

    try testing.expectEqual(@as(u21, 'x'), cellChar(lat, 2, 2));
}

test "an edge label with no free cell is dropped" {
    const alloc = kit.arena();

    var lat = try kit.makeLattice(alloc, 10, 1);
    const poly = [_]sketch.Point{ .{ .x = 1, .y = 0 }, .{ .x = 5, .y = 0 } };
    const edges = [_]sketch.EdgePath{kit.makeEdge(9, &poly, .{ .label = "lbl" })};
    var s = kit.emptySketch(10, 1, .LR);
    s.edges = &edges;

    const plan = try labels.rasterizeLabels(alloc, &lat, s);
    try testing.expectEqual(@as(u32, 1), plan.dropped());
    try testing.expectEqual(@as(usize, 1), plan.edges.len);
    try testing.expectEqual(labels.Omission.no_room, plan.edges[0].omitted.?);
    try testing.expectEqual(@as(u32, 1), plan.omittedRouted());
}

test "an edge label on an unrouted edge is omitted for its host, not for room" {
    const alloc = kit.arena();

    var lat = try kit.makeLattice(alloc, 10, 6);
    var e = kit.makeEdge(9, &.{}, .{ .label = "lbl" });
    e.origin = 4;
    const edges = [_]sketch.EdgePath{e};
    var s = kit.emptySketch(10, 6, .LR);
    s.edges = &edges;

    const plan = try labels.rasterizeLabels(alloc, &lat, s);
    try testing.expectEqual(@as(u32, 1), plan.dropped());
    try testing.expectEqual(@as(u32, 0), plan.omittedRouted());
    try testing.expectEqual(labels.Omission.unrouted_host, plan.edges[0].omitted.?);
    try testing.expectEqual(@as(u32, 9), plan.edges[0].owner.edge);
    try testing.expectEqual(@as(u32, 4), plan.edges[0].origin);
}

test "a tap label set into its own dropper is recorded on-run at first choice" {
    const alloc = kit.arena();

    var lat = try kit.makeLattice(alloc, 12, 9);
    const roles = [_]lattice.EdgeRole{ .fan_out_rail, .fan_out_dropper, .fan_out_dropper, .fan_out_dropper };
    for (roles, 1..) |role, y| {
        lat.at(5, @intCast(y)).* = .{
            .occupant = .{ .edge_segment = .{ .edge = 7, .kind = .solid, .role = role } },
            .neighbours = .{ .n = true, .s = true },
        };
    }
    lat.at(5, 5).* = .{ .occupant = .{ .arrowhead = .{ .dir = .south, .edge = 7 } }, .neighbours = .{ .n = true } };

    const taps = [_]sketch.Tap{.{ .edge = 7, .node = 1, .at = .{ .x = 5, .y = 1 }, .landing = .{ .x = 5, .y = 6 }, .label = "ok" }};
    const stem = [_]sketch.Point{ .{ .x = 2, .y = 0 }, .{ .x = 2, .y = 1 } };
    const rails = [_]sketch.Rail{.{
        .pivot = 0,
        .stem = &stem,
        .crossbar = .{ .{ .x = 2, .y = 1 }, .{ .x = 8, .y = 1 } },
        .taps = &taps,
        .kind = .solid,
        .role = .fan_out_dropper,
    }};
    var s = kit.emptySketch(12, 9, .TD);
    s.rails = &rails;

    const plan = try labels.rasterizeLabels(alloc, &lat, s);
    try testing.expectEqual(@as(u32, 0), plan.dropped());
    try testing.expectEqual(labels.Form.on_run, plan.edges[0].form.?);
    try testing.expect(plan.edges[0].first_choice);
    try testing.expectEqual(@as(u32, 0), plan.displaced());
}

test "vertical edge label paints at the exact prim anchor for both rail sides" {
    const alloc = kit.arena();

    const poly = [_]sketch.Point{ .{ .x = 10, .y = 2 }, .{ .x = 10, .y = 4 } };
    const label = "abc";
    const label_w = prim.displayWidth(label);

    {
        var lat = try kit.makeLattice(alloc, 20, 10);
        stampPolyline(&lat, 1, &poly);
        var e = kit.makeEdge(1, &poly, .{ .label = label });
        e.label_left_of_run = false;
        const edges = [_]sketch.EdgePath{e};
        var s = kit.emptySketch(20, 10, .LR);
        s.edges = &edges;

        const plan = try labels.rasterizeLabels(alloc, &lat, s);
        try testing.expectEqual(@as(u32, 0), plan.dropped());

        const want = prim.edgeLabelAnchor(10, 2, 10, 4, label_w, .{});
        try testing.expectEqual(@as(u21, 'a'), cellChar(lat, @intCast(want.x), @intCast(want.y)));
        try testing.expectEqual(@as(u21, 'b'), cellChar(lat, @intCast(want.x + 1), @intCast(want.y)));
        try testing.expectEqual(@as(u21, 'c'), cellChar(lat, @intCast(want.x + 2), @intCast(want.y)));
    }

    {
        var lat = try kit.makeLattice(alloc, 20, 10);
        stampPolyline(&lat, 2, &poly);
        var e = kit.makeEdge(2, &poly, .{ .label = label });
        e.label_left_of_run = true;
        const edges = [_]sketch.EdgePath{e};
        var s = kit.emptySketch(20, 10, .LR);
        s.edges = &edges;

        const plan = try labels.rasterizeLabels(alloc, &lat, s);
        try testing.expectEqual(@as(u32, 0), plan.dropped());

        const want = prim.leftOfRailAnchor(10, 2, 10, 4, label_w);
        try testing.expectEqual(@as(u21, 'a'), cellChar(lat, @intCast(want.x), @intCast(want.y)));
        try testing.expectEqual(@as(u21, 'b'), cellChar(lat, @intCast(want.x + 1), @intCast(want.y)));
        try testing.expectEqual(@as(u21, 'c'), cellChar(lat, @intCast(want.x + 2), @intCast(want.y)));
        const right = prim.edgeLabelAnchor(10, 2, 10, 4, label_w, .{});
        try testing.expect(want.x != right.x);
    }
}

test "a tap label is set into its own dropper, never beside the crossbar" {
    const alloc = kit.arena();

    var lat = try kit.makeLattice(alloc, 30, 15);

    const junction: sketch.Point = .{ .x = 5, .y = 3 };
    const stem = [_]sketch.Point{ .{ .x = 5, .y = 8 }, junction };
    const crossbar = [2]sketch.Point{ junction, .{ .x = 20, .y = 3 } };

    const off_col_tap: sketch.Tap = .{
        .edge = 1,
        .node = 10,
        .at = .{ .x = 12, .y = 3 },
        .landing = .{ .x = 12, .y = 8 },
        .label = "ab",
    };
    const on_col_tap: sketch.Tap = .{
        .edge = 2,
        .node = 11,
        .at = .{ .x = 5, .y = 3 },
        .landing = .{ .x = 5, .y = 12 },
        .label = "cd",
    };
    const taps = [_]sketch.Tap{ off_col_tap, on_col_tap };

    const rail: sketch.Rail = .{
        .pivot = 0,
        .stem = &stem,
        .crossbar = crossbar,
        .taps = &taps,
        .kind = .solid,
    };
    var s = kit.emptySketch(30, 15, .TD);
    s.rails = &[_]sketch.Rail{rail};
    stampPolyline(&lat, 1, &crossbar);
    var x: u32 = 5;
    while (x <= 20) : (x += 1) lat.at(x, 3).occupant.edge_segment.role = .fan_out_rail;
    stampPolyline(&lat, 1, &.{ off_col_tap.at, off_col_tap.landing });
    stampPolyline(&lat, 2, &.{ on_col_tap.at, on_col_tap.landing });

    const plan = try labels.rasterizeLabels(alloc, &lat, s);
    try testing.expectEqual(@as(u32, 0), plan.dropped());
    try testing.expectEqual(@as(usize, 2), plan.edges.len);
    try testing.expectEqual(@as(u32, 1), plan.edges[0].owner.tap.edge);
    try testing.expectEqual(@as(u32, 2), plan.edges[1].owner.tap.edge);
    try testing.expectEqual(@as(u32, 0), plan.edges[1].owner.tap.rail);

    for (plan.edges) |el| try testing.expectEqual(labels.Form.on_run, el.form.?);
    try testing.expectEqual(@as(u21, 'a'), cellChar(lat, 12, 5));
    try testing.expectEqual(@as(u21, 'c'), cellChar(lat, 5, 7));
    x = 0;
    while (x < 30) : (x += 1) {
        try testing.expectEqual(@as(u21, 0), cellChar(lat, x, 2));
        try testing.expectEqual(@as(u21, 0), cellChar(lat, x, 4));
    }
}

fn stampPolyline(lat: *lattice.Lattice, edge: u32, poly: []const sketch.Point) void {
    for (poly[0 .. poly.len - 1], poly[1..]) |p, q| {
        const dx = std.math.sign(q.x - p.x);
        const dy = std.math.sign(q.y - p.y);
        var c = p;
        while (true) {
            const cell = lat.at(@intCast(c.x), @intCast(c.y));
            if (cell.occupant != .edge_segment) cell.* = .{ .occupant = .{ .edge_segment = .{ .edge = edge, .kind = .solid } }, .neighbours = .{} };
            if (c.x == q.x and c.y == q.y) break;
            if (dx > 0) cell.neighbours.e = true;
            if (dx < 0) cell.neighbours.w = true;
            if (dy > 0) cell.neighbours.s = true;
            if (dy < 0) cell.neighbours.n = true;
            c = .{ .x = c.x + dx, .y = c.y + dy };
            const next = lat.at(@intCast(c.x), @intCast(c.y));
            if (next.occupant != .edge_segment) next.* = .{ .occupant = .{ .edge_segment = .{ .edge = edge, .kind = .solid } }, .neighbours = .{} };
            if (dx > 0) next.neighbours.w = true;
            if (dx < 0) next.neighbours.e = true;
            if (dy > 0) next.neighbours.n = true;
            if (dy < 0) next.neighbours.s = true;
        }
    }
}

test "a tap label with no faithful place beside its dropper is omitted, not set beside the crossbar" {
    const alloc = kit.arena();

    var lat = try kit.makeLattice(alloc, 22, 11);
    stampPolyline(&lat, 5, &.{ .{ .x = 2, .y = 3 }, .{ .x = 18, .y = 3 } });
    stampPolyline(&lat, 5, &.{ .{ .x = 5, .y = 3 }, .{ .x = 5, .y = 10 } });
    stampPolyline(&lat, 6, &.{ .{ .x = 18, .y = 3 }, .{ .x = 18, .y = 10 } });

    const taps = [_]sketch.Tap{
        .{ .edge = 5, .node = 1, .at = .{ .x = 5, .y = 3 }, .landing = .{ .x = 5, .y = 10 } },
        .{ .edge = 6, .node = 2, .at = .{ .x = 18, .y = 3 }, .landing = .{ .x = 18, .y = 10 }, .label = "long label" },
    };
    const stem = [_]sketch.Point{ .{ .x = 2, .y = 1 }, .{ .x = 2, .y = 3 } };
    var s = kit.emptySketch(22, 11, .TD);
    s.rails = &[_]sketch.Rail{.{ .pivot = 0, .stem = &stem, .crossbar = .{ .{ .x = 2, .y = 3 }, .{ .x = 18, .y = 3 } }, .taps = &taps, .kind = .solid }};

    const plan = try labels.rasterizeLabels(alloc, &lat, s);
    try testing.expectEqual(labels.Omission.no_faithful_place, plan.edges[0].omitted.?);
    var y: u32 = 0;
    while (y < 11) : (y += 1) {
        var x: u32 = 0;
        while (x < 22) : (x += 1) try testing.expectEqual(@as(u21, 0), cellChar(lat, x, y));
    }
}

test "the longest own run hosts the label before the middle segment by index" {
    const alloc = kit.arena();

    var lat = try kit.makeLattice(alloc, 16, 18);
    const poly = [_]sketch.Point{ .{ .x = 2, .y = 0 }, .{ .x = 2, .y = 5 }, .{ .x = 8, .y = 5 }, .{ .x = 8, .y = 15 } };
    stampPolyline(&lat, 3, &poly);
    var e = kit.makeEdge(3, &poly, .{ .label = "ok" });
    e.to = 9;
    const edges = [_]sketch.EdgePath{e};
    var s = kit.emptySketch(16, 18, .TD);
    s.edges = &edges;

    const plan = try labels.rasterizeLabels(alloc, &lat, s);
    try testing.expectEqual(labels.Form.on_run, plan.edges[0].form.?);
    try testing.expect(plan.edges[0].first_choice);
    try testing.expectEqual(@as(u21, 'o'), cellChar(lat, 8, 10));
    try testing.expectEqual(@as(u21, 'k'), cellChar(lat, 9, 10));
    try testing.expectEqual(@as(u21, 0), cellChar(lat, 2, 2));
}

test "an on-run trial on a short own run beats a beside trial on the long run" {
    const alloc = kit.arena();

    var lat = try kit.makeLattice(alloc, 26, 12);
    const poly = [_]sketch.Point{ .{ .x = 1, .y = 3 }, .{ .x = 20, .y = 3 }, .{ .x = 20, .y = 8 } };
    stampPolyline(&lat, 4, &poly);
    lat.at(10, 3).occupant.edge_segment.cohabit = .joined;
    var e = kit.makeEdge(4, &poly, .{ .label = "ok" });
    e.to = 9;
    const edges = [_]sketch.EdgePath{e};
    var s = kit.emptySketch(26, 12, .TD);
    s.edges = &edges;

    const plan = try labels.rasterizeLabels(alloc, &lat, s);
    try testing.expectEqual(labels.Form.on_run, plan.edges[0].form.?);
    try testing.expect(!plan.edges[0].first_choice);
    try testing.expectEqual(@as(u32, 1), plan.displaced());
    try testing.expectEqual(@as(u21, 'o'), cellChar(lat, 20, 5));
    var x: u32 = 0;
    while (x < 26) : (x += 1) {
        try testing.expectEqual(@as(u21, 0), cellChar(lat, x, 2));
        try testing.expectEqual(@as(u21, 0), cellChar(lat, x, 4));
    }
}

test "edge label falls back below the segment when above is out of bounds" {
    const alloc = kit.arena();

    var lat = try kit.makeLattice(alloc, 10, 4);
    const poly = [_]sketch.Point{ .{ .x = 1, .y = 0 }, .{ .x = 5, .y = 0 } };
    stampPolyline(&lat, 9, &poly);
    const edges = [_]sketch.EdgePath{kit.makeEdge(9, &poly, .{ .label = "lbl" })};
    var s = kit.emptySketch(10, 4, .LR);
    s.edges = &edges;

    const plan = try labels.rasterizeLabels(alloc, &lat, s);
    try testing.expectEqual(@as(u32, 0), plan.dropped());
    try testing.expectEqual(@as(u21, 'l'), cellChar(lat, 3, 1));
    try testing.expectEqual(@as(u21, 'b'), cellChar(lat, 4, 1));
}

test "an occupied middle cell moves a beside label to the next faithful position in middle-out order" {
    const alloc = kit.arena();

    var lat = try kit.makeLattice(alloc, 10, 6);
    const poly = [_]sketch.Point{ .{ .x = 1, .y = 3 }, .{ .x = 4, .y = 3 } };
    stampPolyline(&lat, 42, &poly);
    const edges = [_]sketch.EdgePath{kit.makeEdge(42, &poly, .{ .label = "x" })};
    var s = kit.emptySketch(10, 6, .LR);
    s.edges = &edges;

    lat.at(2, 2).* = .{ .occupant = .{ .edge_segment = .{ .edge = 7, .kind = .solid } }, .neighbours = .{ .n = true, .w = true } };

    const plan = try labels.rasterizeLabels(alloc, &lat, s);
    try testing.expectEqual(@as(u32, 0), plan.dropped());

    try testing.expectEqual(@as(u21, 0), cellChar(lat, 1, 2));
    try testing.expectEqual(@as(u21, 'x'), cellChar(lat, 3, 2));
}

fn ruledBox(alloc: std.mem.Allocator, w: u32) !lattice.Lattice {
    var lat = try kit.makeLattice(alloc, w + 2, 6);
    const rect: sketch.Rect = .{ .x = 0, .y = 0, .w = w, .h = 6 };
    fillNodeInterior(&lat, rect, 1);
    var x: u32 = 1;
    while (x + 1 < w) : (x += 1) lat.at(x, 2).occupant = .{ .node_border = .{ .node = 1, .role = .rule } };
    const nodes = try alloc.alloc(sketch.NodePlacement, 1);
    nodes[0] = .{
        .id = 1,
        .rect = rect,
        .shape = .rect,
        .lines = &.{ "Pet", "+age", "+name: Str" },
        .cluster_id = null,
        .head_lines = 1,
        .rules = &.{2},
    };
    var s = kit.emptySketch(w + 2, 6, .TD);
    s.nodes = nodes;
    const plan = try labels.rasterizeLabels(alloc, &lat, s);
    try testing.expectEqual(@as(u32, 0), plan.dropped());
    return lat;
}

test "a head line is centred, feature lines start one column in, and the rule row is skipped" {
    const lat = try ruledBox(kit.arena(), 13);
    try testing.expectEqual(@as(u21, 'P'), cellChar(lat, 5, 1));
    try testing.expectEqual(@as(u21, 0), cellChar(lat, 4, 1));
    var x: u32 = 1;
    while (x < 12) : (x += 1) try testing.expectEqual(@as(u21, 0), cellChar(lat, x, 2));
    try testing.expectEqual(@as(u21, 0), cellChar(lat, 1, 3));
    try testing.expectEqual(@as(u21, '+'), cellChar(lat, 2, 3));
    try testing.expectEqual(@as(u21, 'a'), cellChar(lat, 3, 3));
    try testing.expectEqual(@as(u21, '+'), cellChar(lat, 2, 4));
    try testing.expectEqual(@as(u21, 'r'), cellChar(lat, 11, 4));
}

test "with no padding left, feature lines start at the outline and are never cut" {
    const lat = try ruledBox(kit.arena(), 12);
    try testing.expectEqual(@as(u21, '+'), cellChar(lat, 1, 3));
    try testing.expectEqual(@as(u21, '+'), cellChar(lat, 1, 4));
    try testing.expectEqual(@as(u21, 'r'), cellChar(lat, 10, 4));
    try testing.expectEqual(@as(u21, 'P'), cellChar(lat, 4, 1));
}
