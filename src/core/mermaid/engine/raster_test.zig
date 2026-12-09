const std = @import("std");
const kit = @import("../kit_test.zig");
const prim = @import("prim");
const sketch = @import("sketch.zig");
const lattice = @import("lattice.zig");
const raster = @import("raster.zig");
const ledger = @import("base/ledger.zig");
const bundle_mod = @import("base/bundle.zig");
const ink_paths = @import("raster/ink_paths.zig");

const testing = std.testing;
const pts = kit.pts;
const Edge = sketch.EdgePath;

const Got = struct {
    lat: lattice.Lattice,
    n: raster.Inked,

    fn at(g: Got, x: u32, y: u32) lattice.Cell {
        return g.lat.atConst(x, y).*;
    }

    fn rows(g: Got, y0: usize, want: []const u8) !void {
        try kit.expectRows(g.lat, y0, want);
    }
};

fn inkOn(lat: lattice.Lattice, s: sketch.Sketch, mode: prim.SubgraphEdges) !Got {
    var l = lat;
    return .{ .n = try raster.ink(kit.arena(), &l, s, mode), .lat = l };
}

fn ink(s: sketch.Sketch) !Got {
    return inkOn(try kit.makeLattice(kit.arena(), s.bbox.w, s.bbox.h), s, .bridge);
}

fn scene(w: u32, h: u32, nodes: []const sketch.NodePlacement, edges: []const Edge) sketch.Sketch {
    var s = kit.emptySketch(w, h, .TD);
    s.nodes = nodes;
    s.edges = edges;
    return s;
}

fn line(id: u32, poly: []const sketch.Point) Edge {
    return kit.makeEdge(id, poly, .{ .arrow_to = .none });
}

fn arrow(id: u32, poly: []const sketch.Point) Edge {
    return kit.makeEdge(id, poly, .{});
}

fn box(id: u32, x: i32, y: i32, w: u32, h: u32) sketch.NodePlacement {
    return kit.mkPlacement(id, .{ .x = x, .y = y, .w = w, .h = h });
}

fn mates(comptime members: []const u32) []const bundle_mod.Bundle {
    return &.{.{ .origin = .fan_rail, .members = members }};
}

test "a run inks its interior cells with both arms, keeps its role and leaves its end points blank" {
    defer @import("../kit_test.zig").reset();
    const got = try ink(scene(10, 4, &.{}, &.{kit.makeEdge(1, pts(&.{ 2, 2, 6, 2 }), .{ .arrow_to = .none, .role = .back_edge })}));
    try got.rows(2, "   ───");
    try testing.expectEqual(lattice.EdgeRole.back_edge, got.at(4, 2).occupant.edge_segment.role);
    try testing.expectEqual(@as(u32, 0), got.n.cells_lost);
}

test "a corner carries the arm it came by and the arm it leaves by, twice over where a route doubles back; a head takes the last cell and points into the port; a degenerate polyline inks nothing" {
    defer @import("../kit_test.zig").reset();
    const Row = struct { poly: []const sketch.Point, head: bool = false, y: usize, want: []const u8 };
    const rows = [_]Row{
        .{ .poly = pts(&.{ 2, 2, 2, 6, 6, 6 }), .y = 3, .want = "  │\n  │\n  │\n  └───" },
        .{ .poly = pts(&.{ 1, 7, 2, 7, 2, 5, 8, 5, 2, 5, 2, 3 }), .y = 4, .want = "  │\n  ├─────╴\n  │\n  ┘" },
        .{ .poly = pts(&.{ 0, 0, 5, 0 }), .head = true, .y = 0, .want = " ───▶" },
        .{ .poly = pts(&.{ 0, 0, 5, 0, 5, 1 }), .head = true, .y = 0, .want = " ────▼\n" },
        .{ .poly = pts(&.{ 1, 1 }), .y = 0, .want = "\n\n" },
        .{ .poly = pts(&.{ 1, 1, 1, 1 }), .y = 0, .want = "\n\n" },
        .{ .poly = pts(&.{ 1, 1, 1, 1, 5, 1 }), .y = 0, .want = "\n  ───\n" },
    };
    for (rows) |r| {
        const got = try ink(scene(12, 12, &.{}, &.{if (r.head) arrow(3, r.poly) else line(3, r.poly)}));
        try got.rows(r.y, r.want);
        if (r.head and r.poly.len == 2) try testing.expectEqual(kit.arms("ew"), got.at(4, 0).neighbours);
    }
}

test "a corner arm into a head is refused, for a co-member too; only a stranger's counts a transit" {
    defer @import("../kit_test.zig").reset();
    for ([2]bool{ true, false }) |co_member| {
        var s = scene(12, 10, &.{}, &.{ arrow(1, pts(&.{ 5, 1, 5, 6 })), line(2, pts(&.{ 1, 5, 5, 5, 5, 3 })) });
        if (co_member) s.sharing.bundles = mates(&.{ 1, 2 });
        const got = try ink(s);
        try got.rows(2, "     │\n     │\n     │\n  ───▼");
        try testing.expectEqual(kit.head(1, .south, "ns"), got.at(5, 5));
        try testing.expectEqual(@as(u32, if (co_member) 0 else 1), got.n.crossings.arrowhead_transit_violation);
    }
}

test "an edge cell that meets a box is lost and leaves the box as it was" {
    defer @import("../kit_test.zig").reset();
    const lat = try kit.makeLattice(kit.arena(), 10, 4);
    kit.fill(lat, 3, 2, 5, 2, .{ .occupant = .{ .node_interior = 7 }, .neighbours = .{} });
    const got = try inkOn(lat, scene(10, 4, &.{}, &.{line(1, pts(&.{ 2, 2, 8, 2 }))}), .bridge);
    try testing.expectEqual(@as(u32, 3), got.n.cells_lost);
    try testing.expect(got.at(4, 2).occupant == .node_interior);
    try got.rows(2, "      ──");
}

test "a cluster boundary: bridge mode keeps it under a through run and refuses a corner arm, cross mode welds both; an edge that ends on it welds or stamps its head in either mode" {
    defer @import("../kit_test.zig").reset();
    const border: lattice.Cell = .{ .occupant = .{ .cluster_border = .{ .cluster = 0, .role = .edge_s } }, .neighbours = .{} };
    const through = pts(&.{ 5, 2, 5, 8 });
    const corner = pts(&.{ 2, 5, 6, 5, 6, 9 });
    const ending = pts(&.{ 5, 1, 5, 6 });
    const Row = struct { mode: prim.SubgraphEdges = .bridge, poly: []const sketch.Point, head: bool = false, x: u32, border: []const u8, want: []const u8 };
    const rows = [_]Row{
        .{ .poly = through, .x = 5, .border = "ew", .want = "     │\n     ─\n     │" },
        .{ .poly = corner, .x = 6, .border = "ns", .want = "\n   ───│\n      │" },
        .{ .mode = .cross, .poly = through, .x = 5, .border = "ew", .want = "     │\n     ┼\n     │" },
        .{ .mode = .cross, .poly = corner, .x = 6, .border = "ns", .want = "\n   ───┐\n      │" },
        .{ .poly = ending, .x = 5, .border = "ew", .want = "     │\n     ┼\n" },
        .{ .poly = ending, .head = true, .x = 5, .border = "ew", .want = "     │\n     ▼\n" },
    };
    for (rows) |r| {
        const lat = try kit.makeLattice(kit.arena(), 12, 12);
        lat.at(r.x, 5).* = border;
        inline for ("nesw") |c| if (std.mem.indexOfScalar(u8, r.border, c) != null) {
            @field(lat.at(r.x, 5).neighbours, &.{c}) = true;
        };
        const got = try inkOn(lat, scene(12, 12, &.{}, &.{if (r.head) arrow(1, r.poly) else line(1, r.poly)}), r.mode);
        try got.rows(4, r.want);
        const kept = r.mode == .bridge and r.poly.ptr != ending.ptr;
        try testing.expectEqual(kept, got.at(r.x, 5).occupant == .cluster_border);
    }
}

test "a member stroke paints no port and no head where it joins its rail, and both at its private end" {
    defer @import("../kit_test.zig").reset();
    const taps = [_]sketch.Tap{
        .{ .edge = 6, .node = 2, .at = .{ .x = 4, .y = 4 }, .landing = .{ .x = 4, .y = 7 } },
        .{ .edge = 7, .node = 1, .at = .{ .x = 8, .y = 4 }, .landing = .{ .x = 8, .y = 5 }, .continues = true },
    };
    var s = scene(12, 12, &.{box(1, 6, 10, 5, 2)}, &.{kit.makeEdge(7, pts(&.{ 8, 4, 8, 10 }), .{ .role = .member_stroke, .sides = .{ .south, .north } })});
    s.rails = &.{.{ .pivot = 0, .stem = pts(&.{ 4, 2, 4, 4 }), .crossbar = .{ .{ .x = 4, .y = 4 }, .{ .x = 8, .y = 4 } }, .taps = &taps, .kind = .solid }};
    const got = try ink(s);
    try got.rows(3, "    │\n    ├───┐\n    │   │\n    ▼   │\n        │\n        │\n        ▼\n      ┌───┐");
    try testing.expectEqual(@as(u32, 0), got.n.heads_lost);
}

test "sibling drops bending at one shared cell make a tee there, not a cross" {
    defer @import("../kit_test.zig").reset();
    var s = scene(12, 12, &.{}, &.{
        line(1, pts(&.{ 5, 2, 5, 5, 2, 5, 2, 8 })),
        line(2, pts(&.{ 5, 2, 5, 5, 4, 5, 4, 8 })),
        line(3, pts(&.{ 5, 2, 5, 5, 8, 5, 8, 8 })),
    });
    s.sharing.bundles = mates(&.{ 1, 2, 3 });
    try (try ink(s)).rows(4, "     │\n  ┌─┬┴──┐\n  │ │   │");
}

test "a head on a foreign run takes the cell whole and counts a transit; at a box it is lost with its cell; on a foreign head it rides only when both point one way" {
    defer @import("../kit_test.zig").reset();
    const Row = struct { second: Edge, wall: bool = false, want: []const u8, transit: u32, cells: u32, heads: u32 };
    const rows = [_]Row{
        .{ .second = kit.makeEdge(2, pts(&.{ 2, 5, 6, 5 }), .{ .kind = .thick, .arrow_to = .cross }), .want = "     │\n   ══✕\n     │", .transit = 1, .cells = 0, .heads = 0 },
        .{ .second = arrow(2, pts(&.{ 2, 5, 6, 5 })), .wall = true, .want = "     │\n   ──\n     │", .transit = 0, .cells = 3, .heads = 1 },
    };
    for (rows) |r| {
        const lat = try kit.makeLattice(kit.arena(), 12, 10);
        if (r.wall) lat.at(5, 5).* = kit.wall(3, .edge_s, "");
        const got = try inkOn(lat, scene(12, 10, &.{}, &.{ line(1, pts(&.{ 5, 1, 5, 9 })), r.second }), .bridge);
        try got.rows(4, r.want);
        try testing.expectEqual(r.transit, got.n.crossings.arrowhead_transit_violation);
        try testing.expectEqual(r.cells, got.n.cells_lost);
        try testing.expectEqual(r.heads, got.n.heads_lost);
    }
    const taken = (try ink(scene(12, 10, &.{}, &.{ line(1, pts(&.{ 5, 1, 5, 9 })), kit.makeEdge(2, pts(&.{ 2, 5, 6, 5 }), .{ .kind = .thick, .arrow_to = .cross }) }))).at(5, 5);
    try testing.expectEqual(kit.arms("ew"), taken.neighbours);
    try testing.expectEqual(lattice.EdgeKind.thick, taken.stroke_kind);

    const Meet = struct { poly: []const sketch.Point, cells: u32, heads: u32 };
    const meets = [_]Meet{
        .{ .poly = pts(&.{ 1, 5, 6, 5 }), .cells = 1, .heads = 1 },
        .{ .poly = pts(&.{ 5, 9, 5, 4 }), .cells = 1, .heads = 1 },
        .{ .poly = pts(&.{ 5, 2, 5, 6 }), .cells = 0, .heads = 0 },
    };
    for (meets) |m| {
        const got = try ink(scene(12, 10, &.{}, &.{ arrow(4, pts(&.{ 5, 1, 5, 6 })), arrow(9, m.poly) }));
        try testing.expectEqual(kit.head(4, .south, "ns"), got.at(5, 5));
        try testing.expectEqual(m.cells, got.n.cells_lost);
        try testing.expectEqual(m.heads, got.n.heads_lost);
    }
}

test "a joined cell stays joined under a later legal crossing; a crossed cell a later writer joins becomes joined" {
    defer @import("../kit_test.zig").reset();
    const across = line(3, pts(&.{ 0, 5, 10, 5 }));
    const down = line(9, pts(&.{ 5, 0, 5, 10 }));
    const along = line(7, pts(&.{ 2, 5, 8, 5 }));
    const Row = struct { edges: []const Edge, want: lattice.Cohabit };
    const rows = [_]Row{
        .{ .edges = &.{ across, down }, .want = .crossed },
        .{ .edges = &.{ across, down, along }, .want = .joined },
        .{ .edges = &.{ across, along, down }, .want = .joined },
    };
    for (rows) |r| {
        const got = try ink(scene(11, 11, &.{}, r.edges));
        try testing.expectEqual(r.want, got.at(5, 5).occupant.edge_segment.cohabit);
        try testing.expectEqual(@as(u32, 3), got.at(5, 5).occupant.edge_segment.edge);
    }
}

test "foreign runs cross as a transversal the first writer keeps; co-members weld a cross; a foreign run through a head or along a run is refused and counted" {
    defer @import("../kit_test.zig").reset();
    const h = pts(&.{ 0, 5, 10, 5 });
    const v = pts(&.{ 5, 0, 5, 10 });
    const Row = struct { edges: []const Edge, shared: bool = false, want: []const u8, owner: u32, junction: u32 = 0, transit: u32 = 0 };
    const rows = [_]Row{
        .{ .edges = &.{ line(0, h), line(1, v) }, .want = "     │\n ─────────\n     │", .owner = 0 },
        .{ .edges = &.{ line(1, v), line(0, h) }, .want = "     │\n ────│────\n     │", .owner = 1 },
        .{ .edges = &.{ line(0, h), line(1, v) }, .shared = true, .want = "     │\n ────┼────\n     │", .owner = 0 },
        .{ .edges = &.{ arrow(0, pts(&.{ 5, 2, 5, 6 })), line(1, h) }, .want = "     │\n ────▼────\n", .owner = 0, .transit = 1 },
        .{ .edges = &.{ line(0, h), line(1, pts(&.{ 11, 5, 7, 5, 7, 9 })) }, .want = "\n ──────────\n       │", .owner = 0, .junction = 3 },
    };
    for (rows) |r| {
        var s = scene(12, 12, &.{}, r.edges);
        const members = [_]ledger.EdgeId{ 0, 1 };
        const selected = [_]ledger.SelectedBundle{.{ .id = 0, .candidate_bundle = 0, .members = &members }};
        if (r.shared) s.sharing.realized = .{ .selected_bundles = &selected };
        const got = try ink(s);
        try got.rows(4, r.want);
        try testing.expectEqual(r.junction, got.n.crossings.foreign_junction_violation);
        try testing.expectEqual(r.transit, got.n.crossings.arrowhead_transit_violation);
        const owner = switch (got.at(5, 5).occupant) {
            .edge_segment => |seg| seg.edge,
            .arrowhead => |a| a.edge,
            else => return error.NoInk,
        };
        try testing.expectEqual(r.owner, owner);
    }
}

const hub_box = [_]sketch.NodePlacement{box(0, 3, 2, 5, 3)};

fn hub(edges: []const Edge) sketch.Sketch {
    return scene(11, 7, &hub_box, edges);
}

test "a port stroke tees the wall on every face and stamps a thick or dotted kind on it; an invisible edge leaves the wall as it was" {
    defer @import("../kit_test.zig").reset();
    try (try ink(hub(&.{ line(1, pts(&.{ 5, 0, 5, 2 })), line(2, pts(&.{ 10, 3, 7, 3 })), line(3, pts(&.{ 5, 6, 5, 4 })), line(4, pts(&.{ 0, 3, 3, 3 })) }))).rows(0,
        \\
        \\     │
        \\   ┌─┴─┐
        \\ ──┤   ├──
        \\   └─┬─┘
        \\     │
    );
    for ([_]lattice.EdgeKind{ .solid, .thick, .dotted, .invisible }) |kind| {
        const got = try ink(hub(&.{kit.makeEdge(1, pts(&.{ 5, 4, 5, 6 }), .{ .kind = kind, .arrow_to = .none }), kit.makeEdge(2, pts(&.{ 5, 0, 5, 2 }), .{ .kind = kind, .arrow_to = .none })}));
        for ([2]lattice.Cell{ got.at(5, 4), got.at(5, 2) }, [2]bool{ got.at(5, 4).neighbours.s, got.at(5, 2).neighbours.n }) |wall, armed| {
            try testing.expectEqual(kind != .invisible, armed);
            try testing.expectEqual(if (kind == .invisible) .solid else kind, wall.stroke_kind);
        }
    }
}

test "a head against a wall leaves the wall plain, whether its polyline ends on the wall or one cell short, where the head slides into the gap" {
    defer @import("../kit_test.zig").reset();
    const on_wall = [_]Edge{ arrow(1, pts(&.{ 5, 0, 5, 3 })), arrow(2, pts(&.{ 12, 4, 7, 4 })), arrow(3, pts(&.{ 5, 8, 5, 5 })), arrow(4, pts(&.{ 0, 4, 3, 4 })) };
    const short = [_]Edge{ arrow(1, pts(&.{ 5, 0, 5, 2 })), arrow(2, pts(&.{ 12, 4, 8, 4 })), arrow(3, pts(&.{ 5, 8, 5, 6 })), arrow(4, pts(&.{ 0, 4, 2, 4 })) };
    for ([2][]const Edge{ &on_wall, &short }) |edges| {
        try (try ink(scene(13, 9, &.{box(0, 3, 3, 5, 3)}, edges))).rows(1,
            \\     │
            \\     ▼
            \\   ┌───┐
            \\ ─▶│   │◀───
            \\   └───┘
            \\     ▲
            \\     │
        );
    }
}

test "one cell short of a wall an undecorated arrival inks the gap and tees the wall; a taken gap is never inked nor probed across, and keeps a head from sliding; a corner takes no arm and no slide" {
    defer @import("../kit_test.zig").reset();
    const Row = struct { edge: Edge, taken: bool = false, node: sketch.NodePlacement = box(0, 6, 3, 3, 3), want: []const u8 };
    const short = pts(&.{ 1, 4, 5, 4 });
    const rows = [_]Row{
        .{ .edge = kit.makeEdge(3, short, .{ .kind = .dotted, .arrow_to = .none }), .want = "      ┌─┐\n  ╌╌╌╌┤ │" },
        .{ .edge = line(3, short), .taken = true, .want = "      ┌─┐\n  ───x│ │" },
        .{ .edge = arrow(3, short), .taken = true, .want = "      ┌─┐\n  ──▶x│ │" },
        .{ .edge = arrow(3, short), .node = box(0, 6, 4, 3, 3), .want = "\n  ──▶ ┌─┐" },
        .{ .edge = line(3, pts(&.{ 1, 4, 6, 4 })), .node = box(0, 6, 4, 3, 3), .want = "\n  ────┌─┐" },
        .{ .edge = arrow(3, pts(&.{ 1, 4, 6, 4 })), .want = "      ┌─┐\n  ───▶│ │" },
    };
    for (rows) |r| {
        const lat = try kit.makeLattice(kit.arena(), 10, 8);
        if (r.taken) lat.at(5, 4).* = .{ .occupant = .{ .label_char = 'x' }, .neighbours = .{} };
        try (try inkOn(lat, scene(10, 8, &.{r.node}, &.{r.edge}), .bridge)).rows(3, r.want);
    }
}

test "two heads of one edge in the one cell between two walls: the target's is drawn, the source's is counted lost, both walls stay plain" {
    defer @import("../kit_test.zig").reset();
    const got = try ink(scene(5, 5, &.{ box(0, 0, 0, 5, 2), box(1, 0, 3, 5, 2) }, &.{kit.makeEdge(1, pts(&.{ 2, 1, 2, 3 }), .{ .arrow_from = .filled })}));
    try got.rows(1, "└───┘\n  ▼\n┌───┐");
    try testing.expectEqual(@as(u32, 1), got.n.heads_lost);
}

const fan_nodes = [_]sketch.NodePlacement{ box(0, 10, 0, 5, 3), box(1, 0, 7, 5, 3), box(2, 10, 7, 5, 3), box(3, 20, 7, 5, 3) };

pub fn fan(taps: []sketch.Tap, rails: []sketch.Rail) sketch.Sketch {
    for (taps, [_]i32{ 2, 12, 22 }, 0..) |*t, x, i| t.* = .{ .edge = @intCast(i), .node = @intCast(i + 1), .at = .{ .x = x, .y = 5 }, .landing = .{ .x = x, .y = 7 } };
    rails[0] = .{ .pivot = 0, .stem = pts(&.{ 12, 2, 12, 5 }), .crossbar = .{ .{ .x = 2, .y = 5 }, .{ .x = 22, .y = 5 } }, .taps = taps, .kind = .solid };
    var s = scene(25, 10, &fan_nodes, &.{});
    s.rails = rails;
    return s;
}

const Fan = struct {
    taps: [3]sketch.Tap = undefined,
    rails: [1]sketch.Rail = undefined,

    fn sketchOf(f: *Fan) sketch.Sketch {
        return fan(&f.taps, &f.rails);
    }
};

test "a rail's junctions are a corner at each end, a tee where no tap drops and a cross where one does; its stem and crossbar wear the rail role and each tap its head" {
    defer @import("../kit_test.zig").reset();
    var f: Fan = .{};
    const got = try ink(f.sketchOf());
    try got.rows(2,
        \\          └─┬─┘
        \\            │
        \\            │
        \\  ┌─────────┼─────────┐
        \\  ▼         ▼         ▼
        \\┌───┐     ┌───┐     ┌───┐
    );
    try testing.expectEqual(lattice.EdgeRole.fan_out_rail, got.at(12, 4).occupant.edge_segment.role);
    try testing.expectEqual(@as(u32, 0), got.n.cells_lost);

    var s = f.sketchOf();
    s.rails = &.{.{ .pivot = 0, .stem = f.rails[0].stem, .crossbar = f.rails[0].crossbar, .taps = &.{ f.taps[0], f.taps[2] }, .kind = .solid }};
    try (try ink(s)).rows(5, "  ┌─────────┴─────────┐");
}

test "a fan-in rail stamps one pivot arrow off the shared run and wears the fan-in roles" {
    defer @import("../kit_test.zig").reset();
    const taps = [_]sketch.Tap{
        .{ .edge = 10, .node = 1, .at = .{ .x = 2, .y = 4 }, .landing = .{ .x = 2, .y = 2 }, .arrow = .none },
        .{ .edge = 11, .node = 2, .at = .{ .x = 22, .y = 4 }, .landing = .{ .x = 22, .y = 2 }, .arrow = .none },
    };
    var s = scene(25, 10, &.{ box(1, 0, 0, 5, 3), box(2, 20, 0, 5, 3), box(0, 10, 7, 5, 3) }, &.{});
    s.rails = &.{.{ .pivot = 0, .stem = pts(&.{ 12, 7, 12, 4 }), .crossbar = .{ .{ .x = 2, .y = 4 }, .{ .x = 22, .y = 4 } }, .taps = &taps, .kind = .solid, .role = .fan_in_dropper, .pivot_arrow = .filled }};
    const got = try ink(s);
    try got.rows(2,
        \\└─┬─┘               └─┬─┘
        \\  │                   │
        \\  └─────────┬─────────┘
        \\            │
        \\            ▼
        \\          ┌───┐
    );
    try testing.expectEqual(lattice.EdgeRole.fan_in_rail, got.at(12, 4).occupant.edge_segment.role);
    try testing.expectEqual(lattice.EdgeRole.fan_in_dropper, got.at(2, 3).occupant.edge_segment.role);
    try testing.expectEqual(@as(u32, 0), got.n.cells_lost);
}

test "a tap or pivot head that faces its box leaves the wall plain; no head, no room for one, or a head a cell off the wall tees it" {
    defer @import("../kit_test.zig").reset();
    const Change = enum { none, bare_taps, no_room, fan_in_head, fan_in_bare, fan_in_off_wall };
    const Row = struct { change: Change, y: usize, want: []const u8 };
    const rows = [_]Row{
        .{ .change = .none, .y = 7, .want = "┌───┐     ┌───┐     ┌───┐" },
        .{ .change = .bare_taps, .y = 7, .want = "┌─┴─┐     ┌─┴─┐     ┌─┴─┐" },
        .{ .change = .no_room, .y = 6, .want = "┌─┴─┐     ┌─┴─┐     ┌─┴─┐" },
        .{ .change = .fan_in_head, .y = 2, .want = "          └───┘\n            ▲" },
        .{ .change = .fan_in_bare, .y = 2, .want = "          └─┬─┘\n            │" },
        .{ .change = .fan_in_off_wall, .y = 2, .want = "          └─┬─┘\n            │\n            ▲" },
    };
    for (rows) |r| {
        var f: Fan = .{};
        var s = f.sketchOf();
        var nodes: [4]sketch.NodePlacement = s.nodes[0..4].*;
        if (r.change != .none and r.change != .no_room) for (&f.taps) |*t| {
            t.arrow = .none;
        };
        switch (r.change) {
            .none, .bare_taps => {},
            .no_room => {
                for (nodes[1..]) |*n| n.rect.y = 6;
                for (&f.taps) |*t| t.landing.y = 6;
                s.nodes = &nodes;
            },
            .fan_in_head, .fan_in_bare, .fan_in_off_wall => {
                f.rails[0].role = .fan_in_dropper;
                f.rails[0].pivot_arrow = if (r.change == .fan_in_bare) .none else .filled;
                if (r.change == .fan_in_off_wall) f.rails[0].stem = pts(&.{ 12, 3, 12, 5 });
            },
        }
        try (try ink(s)).rows(r.y, r.want);
    }
}

test "a continuing tap claims its junction arm and paints neither port nor head" {
    defer @import("../kit_test.zig").reset();
    var f: Fan = .{};
    const s = f.sketchOf();
    f.taps[2].landing = .{ .x = 22, .y = 6 };
    f.taps[2].continues = true;
    try (try ink(s)).rows(5, "  ┌─────────┼─────────┐\n  ▼         ▼\n┌───┐     ┌───┐     ┌───┐");
}

test "a rail arm into the side of a foreign head is refused and counted against the rail; along the head's axis it rides" {
    defer @import("../kit_test.zig").reset();
    for ([2]lattice.Dir4{ .south, .east }, [2]u32{ 1, 0 }, [2][]const u8{ "  ┌────▼────┼─────────┐", "  ┌────▶────┼─────────┐" }) |dir, lost, want| {
        var f: Fan = .{};
        const s = f.sketchOf();
        const lat = try kit.makeLattice(kit.arena(), 25, 10);
        lat.at(7, 5).* = .{ .occupant = .{ .arrowhead = .{ .dir = dir, .edge = 9 } }, .neighbours = lattice.Neighbours.fromMask(if (dir == .south) 0b0101 else 0b1010) };
        const got = try inkOn(lat, s, .bridge);
        try got.rows(5, want);
        try testing.expectEqual(@as(u32, 9), got.at(7, 5).occupant.arrowhead.edge);
        try testing.expectEqual(@as(u4, if (dir == .south) 0b0101 else 0b1010), got.at(7, 5).neighbours.toMask());
        try testing.expectEqual(lost, got.n.cells_lost);
    }
}

test "a rail is inked before edges: a foreign run across it leaves its cell, kind and role as they were" {
    defer @import("../kit_test.zig").reset();
    var f: Fan = .{};
    var s = f.sketchOf();
    s.edges = &.{kit.makeEdge(99, pts(&.{ 7, 1, 7, 9 }), .{ .from = 90, .to = 91, .kind = .dotted, .arrow_to = .none })};
    const r = try raster.rasterize(kit.arena(), s, .bridge);
    try kit.expectRows(r.lattice, 4, "       ┊    │\n  ┌─────────┼─────────┐\n  ▼    ┊    ▼         ▼");
    const seg = r.lattice.atConst(7, 5).occupant.edge_segment;
    try testing.expectEqual(lattice.EdgeKind.solid, seg.kind);
    try testing.expectEqual(lattice.EdgeRole.fan_out_rail, seg.role);
}

test "a zero-sized bbox rasterizes to an empty lattice" {
    defer @import("../kit_test.zig").reset();
    const r = try raster.rasterize(kit.arena(), kit.emptySketch(0, 0, .TD), .bridge);
    try testing.expectEqual(@as(u32, 0), r.lattice.width);
    try testing.expectEqual(@as(u32, 0), r.lattice.height);
}

test "a node is a border around an interior; a taken cell is left to its holder; a node that does not fit the lattice is skipped whole" {
    defer @import("../kit_test.zig").reset();
    const lat = try kit.makeLattice(kit.arena(), 8, 3);
    lat.at(0, 0).* = .{ .occupant = .{ .label_char = 'X' }, .neighbours = .{} };
    const got = try inkOn(lat, scene(8, 3, &.{ box(1, 6, 0, 4, 3), box(9, 0, 0, 5, 3) }, &.{}), .bridge);
    try got.rows(0, "X───┐\n│   │\n└───┘");
    try testing.expectEqual(lattice.Occupant{ .node_interior = 9 }, got.at(2, 1).occupant);
    try testing.expectEqual(lattice.Occupant{ .node_border = .{ .node = 9, .role = .edge_e } }, got.at(4, 1).occupant);
}

test "a subroutine gets its inner walls from width five up; a rule row becomes a separator that meets both walls and keeps the node's colour" {
    defer @import("../kit_test.zig").reset();
    var narrow = box(1, 0, 0, 4, 3);
    var wide = box(2, 5, 0, 5, 3);
    narrow.shape = .subroutine;
    wide.shape = .subroutine;
    try (try ink(scene(10, 3, &.{ narrow, wide }, &.{}))).rows(0, "┌──┐ ┌┬─┬┐\n│  │ ││ ││\n└──┘ └┴─┴┘");

    var ruled = box(3, 1, 0, 6, 6);
    ruled.rules = &.{2};
    ruled.outline = .{ .r = 0xff, .g = 0, .b = 0 };
    const r = try raster.rasterize(kit.arena(), scene(8, 6, &.{ruled}, &.{}), .bridge);
    try kit.expectRows(r.lattice, 1, " │    │\n ├────┤\n │    │");
    for (2..6) |x| {
        const cell = r.lattice.atConst(@intCast(x), 2).*;
        try testing.expectEqual(lattice.Occupant{ .node_border = .{ .node = 3, .role = .rule } }, cell.occupant);
        try testing.expectEqual(r.lattice.atConst(1, 0).colour, cell.colour);
        try testing.expect(cell.colour != 0);
    }
}

fn clustered(w: u32, h: u32, clusters: []const sketch.ClusterFrame) sketch.Sketch {
    var s = kit.emptySketch(w, h, .TD);
    s.clusters = clusters;
    return s;
}

fn cluster(id: u32, x: i32, y: i32, w: u32, h: u32, depth: u8) sketch.ClusterFrame {
    return .{ .id = id, .rect = .{ .x = x, .y = y, .w = w, .h = h }, .parent_id = null, .label = "", .depth = depth };
}

test "a cluster boundary is a border; a deeper cluster's overwrites a shallower one's where they coincide; a synthetic, oversize or degenerate one paints nothing" {
    defer @import("../kit_test.zig").reset();
    const got = try ink(clustered(8, 5, &.{ cluster(20, 0, 0, 4, 3, 1), cluster(10, 0, 0, 8, 5, 0) }));
    try got.rows(0, "┌──┐───┐\n│  │   │\n└──┘   │\n│      │\n└──────┘");
    try testing.expectEqual(@as(u32, 20), got.at(1, 0).occupant.cluster_border.cluster);
    try testing.expectEqual(@as(u32, 10), got.at(5, 0).occupant.cluster_border.cluster);

    var ghost = cluster(99, 1, 1, 3, 3, 0);
    ghost.synthetic = true;
    for ([_]sketch.ClusterFrame{ ghost, cluster(99, 0, 0, 100, 100, 0), cluster(99, 1, 1, 1, 3, 0) }) |f| {
        for ((try ink(clustered(5, 5, &.{f}))).lat.cells) |c| try testing.expect(c.occupant == .empty);
    }
}

test "a cluster boundary takes an empty cell or another cluster's, and leaves any other holder as it was" {
    defer @import("../kit_test.zig").reset();
    const lat = try kit.makeLattice(kit.arena(), 5, 3);
    lat.at(0, 0).* = kit.wall(1, .corner_nw, "");
    lat.at(4, 0).* = kit.seg(1, "", .{});
    lat.at(4, 2).* = .{ .occupant = .{ .label_char = 'x' }, .neighbours = .{} };
    lat.at(0, 2).* = kit.head(1, .south, "");
    lat.at(2, 0).* = .{ .occupant = .{ .node_interior = 3 }, .neighbours = .{} };
    lat.at(1, 0).* = .{ .occupant = .label_cont, .neighbours = .{} };
    lat.at(3, 2).* = .{ .occupant = .{ .cluster_border = .{ .cluster = 9, .role = .edge_s } }, .neighbours = .{} };
    const got = try inkOn(lat, clustered(5, 3, &.{cluster(7, 0, 0, 5, 3, 0)}), .bridge);
    const kept = [_]std.meta.Tag(lattice.Occupant){ .node_border, .edge_segment, .label_char, .arrowhead, .node_interior, .label_cont };
    for ([_][2]u32{ .{ 0, 0 }, .{ 4, 0 }, .{ 4, 2 }, .{ 0, 2 }, .{ 2, 0 }, .{ 1, 0 } }, kept) |p, tag| try testing.expectEqual(tag, std.meta.activeTag(got.at(p[0], p[1]).occupant));
    try testing.expectEqual(@as(u32, 7), got.at(3, 2).occupant.cluster_border.cluster);
    try testing.expectEqual(@as(u32, 7), got.at(0, 1).occupant.cluster_border.cluster);
}

test "where two writers share a cell the rail role beats the dropper role and both beat a routing role; a tie keeps the first writer" {
    defer @import("../kit_test.zig").reset();
    const R = lattice.EdgeRole;
    const rows = [_][3]R{
        .{ .fan_out_rail, .fan_out_dropper, .fan_out_rail },
        .{ .fan_in_dropper, .fan_in_rail, .fan_in_rail },
        .{ .back_edge, .fan_out_dropper, .fan_out_dropper },
        .{ .fan_in_dropper, .self_loop, .fan_in_dropper },
        .{ .forward, .fan_out_dropper, .fan_out_dropper },
        .{ .fan_out_rail, .fan_in_rail, .fan_out_rail },
        .{ .back_edge, .self_loop, .back_edge },
    };
    for (rows) |r| try testing.expectEqual(r[2], ink_paths.mergeRole(r[0], r[1]));
}

const Rgb = prim.Rgb;
const red: Rgb = .{ .r = 0xff, .g = 0, .b = 0 };
const green: Rgb = .{ .r = 0, .g = 0xff, .b = 0 };
const blue: Rgb = .{ .r = 0, .g = 0, .b = 0xff };
const orange: Rgb = .{ .r = 0xff, .g = 0x88, .b = 0 };

const Wear = struct { u32, u32, ?Rgb };

fn expectWears(lat: lattice.Lattice, wants: []const Wear) !void {
    for (wants) |w| try testing.expectEqual(w[2], lat.colourOf(lat.atConst(w[0], w[1]).colour));
}

fn dyed(id: u32, poly: []const sketch.Point, arrow_to: sketch.ArrowKind) Edge {
    return kit.makeEdge(id, poly, .{ .to = 0, .sides = .{ .south, .north }, .arrow_to = arrow_to, .origin = id });
}

fn coloured(outlines: [2]?Rgb, edge_colours: []const ?Rgb) !lattice.Lattice {
    const nodes = try kit.arena().dupe(sketch.NodePlacement, &.{ box(0, 0, 0, 7, 3), box(1, 10, 0, 7, 3), box(2, 3, 8, 7, 3) });
    nodes[0].lines = &.{"Ab"};
    nodes[1].shape = .subroutine;
    for (nodes[0..2], outlines) |*n, o| n.outline = o;
    var s = scene(20, 11, nodes, &.{ dyed(0, pts(&.{ 3, 2, 3, 5, 6, 5, 6, 8 }), .filled), dyed(1, pts(&.{ 13, 3, 13, 8 }), .none), dyed(2, pts(&.{ 9, 6, 18, 6 }), .none) });
    s.edge_colours = edge_colours;
    return (try raster.rasterize(kit.arena(), s, .bridge)).lattice;
}

test "a node wears its outline on its border, its port, its inner wall and its label; an edge wears its colour from departure to arrival, head and port gap included" {
    defer @import("../kit_test.zig").reset();
    const lat = try coloured(.{ red, green }, &.{ blue, orange, null });
    try testing.expect(lat.atConst(3, 2).neighbours.s);
    try testing.expect(lat.atConst(2, 1).occupant == .label_char);
    try testing.expect(lat.atConst(6, 7).occupant == .arrowhead);
    try testing.expect(lat.atConst(13, 3).occupant == .edge_segment);
    try expectWears(lat, &.{
        .{ 0, 0, red },   .{ 3, 2, red },   .{ 2, 1, red },      .{ 11, 1, green },   .{ 3, 8, null },
        .{ 3, 3, blue },  .{ 3, 5, blue },  .{ 6, 7, blue },     .{ 13, 3, orange },  .{ 13, 4, orange },
        .{ 10, 6, null },
    });
}

test "a crossing keeps a colour only when both edges wear it" {
    defer @import("../kit_test.zig").reset();
    try expectWears(try coloured(.{ null, null }, &.{ null, orange, null }), &.{.{ 13, 6, null }});
    try expectWears(try coloured(.{ null, null }, &.{ null, orange, blue }), &.{.{ 13, 6, null }});
    try expectWears(try coloured(.{ null, null }, &.{ null, orange, orange }), &.{.{ 13, 6, orange }});
}

test "colour changes no occupant, neighbour, stroke or shape" {
    defer @import("../kit_test.zig").reset();
    const plain = try coloured(.{ null, null }, &.{});
    const tinted = try coloured(.{ red, green }, &.{ blue, orange, red });
    for (plain.cells, tinted.cells) |p, c| {
        try testing.expectEqual(@as(u8, 0), p.colour);
        var stripped = c;
        stripped.colour = 0;
        try testing.expectEqualDeep(p, stripped);
    }
}

test "a rail's shared cells wear its taps' colour only when they agree; arms and droppers keep their own" {
    defer @import("../kit_test.zig").reset();
    var f: Fan = .{};
    var s = f.sketchOf();
    for (&f.taps, 0..) |*t, i| t.origin = @intCast(i);
    f.rails[0].pivot_arrow = .filled;
    const Row = struct { colours: []const ?Rgb, wants: []const Wear };
    const rows = [_]Row{
        .{ .colours = &.{ red, red, red }, .wants = &.{ .{ 5, 5, red }, .{ 12, 4, red }, .{ 12, 3, red }, .{ 2, 6, red } } },
        .{ .colours = &.{ red, blue, red }, .wants = &.{ .{ 12, 5, null }, .{ 12, 4, null }, .{ 12, 3, null }, .{ 5, 5, red }, .{ 2, 5, red }, .{ 17, 5, red }, .{ 22, 5, red }, .{ 2, 6, red }, .{ 12, 6, blue } } },
        .{ .colours = &.{ red, null, null }, .wants = &.{ .{ 2, 5, red }, .{ 7, 5, red }, .{ 12, 5, null }, .{ 17, 5, null } } },
    };
    for (rows) |r| {
        s.edge_colours = r.colours;
        const lat = (try raster.rasterize(kit.arena(), s, .bridge)).lattice;
        try testing.expect(lat.atConst(12, 3).occupant == .arrowhead);
        try expectWears(lat, r.wants);
    }
}

test "a label set into a coloured run wears no colour; the palette holds each colour once and caps at 255" {
    defer @import("../kit_test.zig").reset();
    var s = scene(14, 3, &.{}, &.{kit.makeEdge(0, pts(&.{ 0, 1, 13, 1 }), .{ .label = "ab", .origin = 0, .arrow_to = .none })});
    s.edge_colours = &.{red};
    const lat = (try raster.rasterize(kit.arena(), s, .bridge)).lattice;
    try kit.expectRows(lat, 1, " ╶────ab────╴");
    try expectWears(lat, &.{ .{ 5, 1, red }, .{ 6, 1, null }, .{ 7, 1, null } });

    var many: [300]?Rgb = undefined;
    for (&many, 0..) |*c, i| c.* = .{ .r = @intCast(i % 256), .g = @intCast(i / 256), .b = 0 };
    many[1] = many[0];
    s.edge_colours = &many;
    const capped = (try raster.rasterize(kit.arena(), s, .bridge)).lattice;
    try testing.expectEqual(@as(usize, 255), capped.palette.len);
    try testing.expectEqual(@as(u8, 0), capped.edge_colours[299]);
    try testing.expectEqual(@as(u8, 1), capped.edge_colours[1]);
}
