const std = @import("std");
const kit = @import("../../kit_test.zig");
const sketch = @import("../sketch.zig");
const lattice = @import("../lattice.zig");
const edges = @import("edges.zig");
const ledger = @import("../base/ledger.zig");
const bundle_mod = @import("../base/bundle.zig");

const testing = std.testing;

test "L-shaped corner has reverse-incoming + outgoing bits" {
    const a = testing.allocator;
    var lat = try kit.makeLattice(a, 10, 10);
    defer a.free(lat.cells);

    const pts = [_]sketch.Point{
        .{ .x = 2, .y = 2 },
        .{ .x = 2, .y = 6 },
        .{ .x = 6, .y = 6 },
    };
    const es = [_]sketch.EdgePath{kit.makeEdge(7, &pts, .{ .arrow_to = .none })};
    _ = edges.rasterizeEdges(&lat, kit.makeSketch(&es), .bridge);

    const corner = lat.atConst(2, 6);
    try testing.expect(switch (corner.occupant) {
        .edge_segment => |seg| seg.edge == 7,
        else => false,
    });
    try testing.expectEqual(
        (lattice.Neighbours{ .n = true, .e = true }).toMask(),
        corner.neighbours.toMask(),
    );
    try testing.expectEqual(
        (lattice.Neighbours{ .n = true, .s = true }).toMask(),
        lat.atConst(2, 3).neighbours.toMask(),
    );
    try testing.expectEqual(
        (lattice.Neighbours{ .e = true, .w = true }).toMask(),
        lat.atConst(4, 6).neighbours.toMask(),
    );
}

test "a route that doubles back keeps both visits' arms at the cell it re-enters" {
    const a = testing.allocator;
    var lat = try kit.makeLattice(a, 12, 12);
    defer a.free(lat.cells);

    const pts = [_]sketch.Point{
        .{ .x = 1, .y = 7 }, .{ .x = 2, .y = 7 }, .{ .x = 2, .y = 5 },
        .{ .x = 8, .y = 5 }, .{ .x = 2, .y = 5 }, .{ .x = 2, .y = 3 },
    };
    const es = [_]sketch.EdgePath{kit.makeEdge(2, &pts, .{ .arrow_to = .none })};
    _ = edges.rasterizeEdges(&lat, kit.makeSketch(&es), .bridge);

    try testing.expectEqual(
        (lattice.Neighbours{ .n = true, .e = true, .s = true }).toMask(),
        lat.atConst(2, 5).neighbours.toMask(),
    );
    try testing.expect(lat.atConst(2, 6).neighbours.n);
    try testing.expectEqual(
        (lattice.Neighbours{ .w = true }).toMask(),
        lat.atConst(8, 5).neighbours.toMask(),
    );
}

test "shared rail corner: sibling drops bending at one cell yield ┴, not a phantom ┼" {
    const a = testing.allocator;
    var lat = try kit.makeLattice(a, 12, 12);
    defer a.free(lat.cells);

    const a_pts = [_]sketch.Point{ .{ .x = 5, .y = 2 }, .{ .x = 5, .y = 5 }, .{ .x = 2, .y = 5 }, .{ .x = 2, .y = 8 } };
    const b_pts = [_]sketch.Point{ .{ .x = 5, .y = 2 }, .{ .x = 5, .y = 5 }, .{ .x = 4, .y = 5 }, .{ .x = 4, .y = 8 } };
    const c_pts = [_]sketch.Point{ .{ .x = 5, .y = 2 }, .{ .x = 5, .y = 5 }, .{ .x = 8, .y = 5 }, .{ .x = 8, .y = 8 } };
    const es = [_]sketch.EdgePath{
        kit.makeEdge(1, &a_pts, .{ .arrow_to = .none }),
        kit.makeEdge(2, &b_pts, .{ .arrow_to = .none }),
        kit.makeEdge(3, &c_pts, .{ .arrow_to = .none }),
    };
    const members = [_]ledger.EdgeId{ 1, 2, 3 };
    const bundle_sets = [_]bundle_mod.Bundle{.{ .origin = .fan_rail, .members = &members }};
    var s = kit.makeSketch(&es);
    s.sharing.bundles = &bundle_sets;
    _ = edges.rasterizeEdges(&lat, s, .bridge);

    const rail = lat.atConst(5, 5).neighbours;
    try testing.expect(rail.n and rail.e and rail.w);
    try testing.expect(!rail.s);

    const drop = lat.atConst(4, 5).neighbours;
    try testing.expect(drop.s);
}
