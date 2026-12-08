const std = @import("std");
const kit = @import("../../kit_test.zig");
const sg = @import("../sem_graph.zig");
const sketch = @import("../sketch.zig");
const sketch_clearance = @import("../sketch_clearance.zig");
const coords = @import("../layout.zig");

const testing = std.testing;

fn findById(nodes: []const sketch.NodePlacement, id: sketch.NodeId) sketch.NodePlacement {
    for (nodes) |n| if (n.id == id) return n;
    @panic("missing node");
}

test "inter-layer gap is 2 rows for TD but 4 columns for LR (same graph, default v_spacing)" {
    const nodes = [_]sg.Node{ kit.mkNode(0, "A"), kit.mkNode(1, "B") };
    const edges = [_]sg.Edge{kit.mkEdge(0, 0, 1)};
    const td_g = kit.mkGraph(.TD, &nodes, &edges);
    const lr_g = kit.mkGraph(.LR, &nodes, &edges);


    const s_td = try coords.layout(kit.arena(), td_g, .{});
    const s_lr = try coords.layout(kit.arena(), lr_g, .{});

    const a_td = findById(s_td.nodes, 0);
    const b_td = findById(s_td.nodes, 1);
    try testing.expectEqual(@as(i32, 2), b_td.rect.y - a_td.rect.bottom());

    const a_lr = findById(s_lr.nodes, 0);
    const b_lr = findById(s_lr.nodes, 1);
    try testing.expectEqual(@as(i32, 4), b_lr.rect.x - a_lr.rect.right());
    try testing.expectEqual(a_lr.rect.y, b_lr.rect.y);
}

test "BT mirrors canonical TD layout" {
    const nodes = [_]sg.Node{ kit.mkNode(0, "A"), kit.mkNode(1, "B") };
    const edges = [_]sg.Edge{kit.mkEdge(0, 0, 1)};
    const g = kit.mkGraph(.BT, &nodes, &edges);

    const s = try coords.layout(kit.arena(), g, .{});

    const a = findById(s.nodes, 0);
    const b = findById(s.nodes, 1);
    try testing.expectEqual(sketch.Direction.BT, s.direction);
    try testing.expect(a.rect.y > b.rect.y);
}

test "drift compaction fires on natural TD but is suppressed by is_direction_rotated, and never fires for LR" {
    const td_nodes = [_]sg.Node{
        kit.mkNode(0, "A"),
        kit.mkNode(1, "BBBBBBBBBBBBBBBBBBBB"),
        kit.mkNode(2, "C"),
        kit.mkNode(3, "D"),
    };
    const td_edges = [_]sg.Edge{
        kit.mkEdge(0, 0, 1),
        kit.mkEdge(1, 0, 2),
        kit.mkEdge(2, 1, 3),
        kit.mkEdge(3, 2, 3),
    };
    const td_g = kit.mkGraph(.TD, &td_nodes, &td_edges);


    {
        const s = try coords.layout(kit.arena(), td_g, .{});
        const a = findById(s.nodes, 0);
        const b = findById(s.nodes, 1);
        const c = findById(s.nodes, 2);
        const a_cx = a.rect.x + @as(i32, @intCast(a.rect.w / 2));
        const b_cx = b.rect.x + @as(i32, @intCast(b.rect.w / 2));
        const c_cx = c.rect.x + @as(i32, @intCast(c.rect.w / 2));
        const mean_bc = @divTrunc(b_cx + c_cx, 2);
        try testing.expectEqual(mean_bc, a_cx);
    }

    {
        const s = try coords.layout(kit.arena(), td_g, .{ .is_direction_rotated = true });
        const a = findById(s.nodes, 0);
        const b = findById(s.nodes, 1);
        const c = findById(s.nodes, 2);
        const a_cx = a.rect.x + @as(i32, @intCast(a.rect.w / 2));
        const b_cx = b.rect.x + @as(i32, @intCast(b.rect.w / 2));
        const c_cx = c.rect.x + @as(i32, @intCast(c.rect.w / 2));
        const mean_bc = @divTrunc(b_cx + c_cx, 2);
        try testing.expect(mean_bc != a_cx);
    }

    const lr_nodes = [_]sg.Node{
        kit.mkNode(0, "A"),
        kit.mkNode(1, "B1\nB2\nB3\nB4"),
        kit.mkNode(2, "C"),
        kit.mkNode(3, "D"),
    };
    const lr_edges = td_edges;
    const lr_g = kit.mkGraph(.LR, &lr_nodes, &lr_edges);
    const s_normal = try coords.layout(kit.arena(), lr_g, .{});
    const s_flagged = try coords.layout(kit.arena(), lr_g, .{ .is_direction_rotated = true });

    for (0..4) |id| {
        const n_id: sketch.NodeId = @intCast(id);
        const normal = findById(s_normal.nodes, n_id);
        const flagged = findById(s_flagged.nodes, n_id);
        try testing.expectEqual(normal.rect, flagged.rect);
    }
    const a = findById(s_normal.nodes, 0);
    const b = findById(s_normal.nodes, 1);
    const c = findById(s_normal.nodes, 2);
    const a_cy = a.rect.y + @as(i32, @intCast(a.rect.h / 2));
    const b_cy = b.rect.y + @as(i32, @intCast(b.rect.h / 2));
    const c_cy = c.rect.y + @as(i32, @intCast(c.rect.h / 2));
    const mean_bc_cy = @divTrunc(b_cy + c_cy, 2);
    try testing.expect(mean_bc_cy != a_cy);
}
