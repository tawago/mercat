const std = @import("std");
const kit = @import("../../kit_test.zig");
const sketch = @import("../sketch.zig");
const validate_mod = @import("validate.zig");
const validate = validate_mod.validate;

const testing = std.testing;

fn makeNode(
    id: sketch.NodeId,
    x: i32,
    y: i32,
    w: u32,
    h: u32,
    cluster_id: ?sketch.ClusterId,
) sketch.NodePlacement {
    return .{
        .id = id,
        .rect = .{ .x = x, .y = y, .w = w, .h = h },
        .shape = .rect,
        .lines = &.{},
        .cluster_id = cluster_id,
    };
}

test "ok sketch passes all validators and tallies all-zero" {
    const a = kit.arena();

    const nodes = [_]sketch.NodePlacement{
        makeNode(1, 0, 0, 5, 3, null),
        makeNode(2, 10, 0, 5, 3, null),
    };
    const poly = [_]sketch.Point{
        .{ .x = 5, .y = 1 },
        .{ .x = 10, .y = 1 },
    };
    const edges = [_]sketch.EdgePath{kit.makeEdge(1, &poly, .{ .from = 1, .to = 2 })};

    const s: sketch.Sketch = .{
        .bbox = .{ .x = 0, .y = 0, .w = 15, .h = 3 },
        .direction = .LR,
        .nodes = &nodes,
        .clusters = &.{},
        .edges = &edges,
        .diagnostics = &.{},
        .budget = .{ .max_width = 80, .rung = 0 },
    };

    const result = try validate(a, s);
    try testing.expect(result == .ok);
    try testing.expectEqual(validate_mod.Counts{}, validate_mod.counts(result));
}

test "edge through node interior is flagged and tallied under its own kind" {
    const a = kit.arena();

    const nodes = [_]sketch.NodePlacement{
        makeNode(1, 0, 0, 5, 5, null),
        makeNode(2, 20, 0, 5, 5, null),
        makeNode(3, 10, 0, 5, 5, null),
    };
    const poly = [_]sketch.Point{
        .{ .x = 5, .y = 2 },
        .{ .x = 20, .y = 2 },
    };
    const edges = [_]sketch.EdgePath{kit.makeEdge(1, &poly, .{ .from = 1, .to = 2 })};

    const s: sketch.Sketch = .{
        .bbox = .{ .x = 0, .y = 0, .w = 25, .h = 5 },
        .direction = .LR,
        .nodes = &nodes,
        .clusters = &.{},
        .edges = &edges,
        .diagnostics = &.{},
        .budget = .{ .max_width = 80, .rung = 0 },
    };

    const result = try validate(a, s);
    try testing.expect(result == .failed);
    var saw_interior = false;
    for (result.failed) |v| {
        if (v.kind == .path_through_interior) saw_interior = true;
    }
    try testing.expect(saw_interior);
    const c = validate_mod.counts(result);
    try testing.expect(c.path_through_interior >= 1);
    try testing.expectEqual(@as(u32, 0), c.edge_unrouted);
}

test "checkPathInteriors exempts a segment adjacent to its own edge's endpoint but flags a genuine cross by an unrelated edge" {
    const a = kit.arena();

    const node_a = [_]sketch.NodePlacement{makeNode(1, 0, 0, 5, 5, null)};

    const poly_own = [_]sketch.Point{ .{ .x = 2, .y = 2 }, .{ .x = 2, .y = 20 } };
    const edge_own = [_]sketch.EdgePath{kit.makeEdge(10, &poly_own, .{ .from = 1, .to = 99 })};
    var v_own: std.ArrayList(validate_mod.Violation) = .empty;
    try validate_mod.checkPathInteriors(a, .{
        .bbox = .{ .x = -10, .y = 0, .w = 40, .h = 20 },
        .direction = .LR,
        .nodes = &node_a,
        .clusters = &.{},
        .edges = &edge_own,
        .diagnostics = &.{},
        .budget = .{ .max_width = 80, .rung = 0 },
    }, &v_own);
    try testing.expectEqual(@as(usize, 0), v_own.items.len);

    const poly_foreign = [_]sketch.Point{ .{ .x = -8, .y = 2 }, .{ .x = 13, .y = 2 } };
    const edge_foreign = [_]sketch.EdgePath{kit.makeEdge(11, &poly_foreign, .{ .from = 3, .to = 4 })};
    var v_foreign: std.ArrayList(validate_mod.Violation) = .empty;
    try validate_mod.checkPathInteriors(a, .{
        .bbox = .{ .x = -10, .y = 0, .w = 40, .h = 20 },
        .direction = .LR,
        .nodes = &node_a,
        .clusters = &.{},
        .edges = &edge_foreign,
        .diagnostics = &.{},
        .budget = .{ .max_width = 80, .rung = 0 },
    }, &v_foreign);
    try testing.expectEqual(@as(usize, 1), v_foreign.items.len);
    try testing.expectEqual(validate_mod.Violation.Kind.path_through_interior, v_foreign.items[0].kind);
}

test "an edge with no polyline counts as unrouted" {
    const a = kit.arena();
    const nodes = [_]sketch.NodePlacement{ makeNode(1, 0, 0, 5, 3, null), makeNode(2, 20, 0, 5, 3, null) };
    const unrouted = kit.makeEdge(1, &.{}, .{ .from = 1, .to = 2 });
    var invisible = kit.makeEdge(2, &.{}, .{ .from = 1, .to = 2 });
    invisible.kind = .invisible;
    const edges = [_]sketch.EdgePath{ unrouted, invisible };
    const s: sketch.Sketch = .{
        .bbox = .{ .x = 0, .y = 0, .w = 25, .h = 3 },
        .direction = .LR,
        .nodes = &nodes,
        .clusters = &.{},
        .edges = &edges,
        .diagnostics = &.{},
        .budget = .{ .max_width = 80, .rung = 0 },
    };
    const c = validate_mod.counts(try validate(a, s));
    try testing.expectEqual(@as(u32, 1), c.edge_unrouted);
}
