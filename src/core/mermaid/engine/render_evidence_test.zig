const std = @import("std");
const kit = @import("../kit_test.zig");
const sg = @import("sem_graph.zig");
const sketch = @import("sketch.zig");
const coords = @import("layout.zig");
const permits_mod = @import("ledger/permits.zig");
const raster = @import("raster.zig");
const painter = @import("paint.zig");
const testing = std.testing;

fn productionLayout(a: std.mem.Allocator, g: sg.SemGraph) !sketch.Sketch {
    const built = try permits_mod.build(a, g, .joined);
    return coords.layout(a, g, .{ .bundle_permits = &built.plan });
}

fn declaredGeometry(s: sketch.Sketch) usize {
    var n = s.edges.len;
    for (s.rails) |rail| n += rail.taps.len;
    return n;
}

fn expectTerminalEvidence(a: std.mem.Allocator, g: sg.SemGraph, s: sketch.Sketch, arrows: usize) !void {
    const report = try raster.rasterize(a, s, .bridge);
    try testing.expectEqual(g.edges.len, declaredGeometry(s));
    try testing.expectEqual(@as(u32, 0), report.edge_cells_lost);
    try testing.expectEqual(@as(u32, 0), report.crossings.foreign_junction_violation);
    try testing.expectEqual(@as(u32, 0), report.crossings.arrowhead_transit_violation);
    const output = try painter.paint(a, report.lattice, 200);
    try testing.expectEqual(arrows, std.mem.count(u8, output, "▼"));
}

test "port plan: two and three identical arrows, and a duplicate (labelled or not) beside a distinct leaf, survive raster and paint" {
    defer @import("../kit_test.zig").reset();
    const Case = struct { dups: usize, leaf: bool = false, label: ?[]const u8 = null };
    for ([_]Case{ .{ .dups = 2 }, .{ .dups = 3 }, .{ .dups = 2, .leaf = true, .label = "dup" }, .{ .dups = 2, .leaf = true } }) |c| {
        const a = kit.arena();
        const nodes = [_]sg.Node{ kit.mkNodeIn(0, "S", null), kit.mkNodeIn(1, "A", null), kit.mkNodeIn(2, "B", null) };
        var edges: [4]sg.Edge = undefined;
        for (edges[0..c.dups], 0..) |*item, i| {
            item.* = kit.mkEdge(@intCast(i), 0, 1);
            item.label = c.label;
        }
        if (c.leaf) edges[c.dups] = kit.mkEdge(@intCast(c.dups), 0, 2);
        const n = c.dups + @intFromBool(c.leaf);
        const g = kit.mkGraph(.TD, nodes[0 .. 2 + @as(usize, @intFromBool(c.leaf))], edges[0..n]);
        const s = try productionLayout(a, g);
        try expectTerminalEvidence(a, g, s, n);
    }
}
