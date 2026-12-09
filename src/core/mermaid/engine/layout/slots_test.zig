const std = @import("std");
const kit = @import("../../kit_test.zig");
const prim = @import("prim");
const sg = @import("../sem_graph.zig");
const sketch = @import("../sketch.zig");
const port_plan = @import("port_plan.zig");
const slots = @import("slots.zig");

const testing = std.testing;
const P = sketch.Point;

fn label(node: sg.NodeId, text: []const u8) prim.EndLabel {
    return .{ .node = node, .text = text };
}

test "a label right of a vertical end run stands in the cell next to it, beside the head's base" {
    defer @import("../../kit_test.zig").reset();
    const s = slots.place(4, 1, label(1, "1..*"), .{ .x = 5, .y = 10 }, .north, true, false);
    const host = s.along(s.first_host);
    try testing.expectEqual(P{ .x = 5, .y = 8 }, host);
    try testing.expectEqual(host.y, s.row);
    try testing.expectEqual(host.x + 1, s.first);
    try testing.expectEqual(s.first + 3, s.last);
}

test "a label below a horizontal end run lies under its host cells and reads left to right" {
    defer @import("../../kit_test.zig").reset();
    const east = slots.place(0, 0, label(0, "0..*"), .{ .x = 10, .y = 3 }, .east, false, false);
    try testing.expectEqual(@as(i32, 4), east.row);
    try testing.expectEqual(@as(i32, 11), east.first);
    try testing.expectEqual(@as(i32, 14), east.last);
    const west = slots.place(0, 1, label(1, "0..*"), .{ .x = 10, .y = 3 }, .west, false, false);
    try testing.expectEqual(@as(i32, 6), west.first);
    try testing.expectEqual(@as(i32, 9), west.last);
}

test "a drawing turned upside down claims the row above, so it reads below once turned" {
    defer @import("../../kit_test.zig").reset();
    const s = slots.place(0, 0, label(0, "1"), .{ .x = 10, .y = 3 }, .east, false, true);
    try testing.expectEqual(@as(i32, 2), s.row);
}

const Plan = struct {
    edges: []const port_plan.EdgePorts,
    pub fn forEdge(self: Plan, id: sg.EdgeId) ?port_plan.EdgePorts {
        for (self.edges) |ep| if (ep.edge == id) return ep;
        return null;
    }
};

test "layout claims one slot for every declared end label, and none for a pre-stitching edge" {
    defer @import("../../kit_test.zig").reset();
    const nodes = [_]sg.Node{
        .{ .id = 0, .raw_id = "A", .label = "A", .shape = .rect, .classes = &.{}, .cluster = null },
        .{ .id = 1, .raw_id = "B", .label = "B", .shape = .rect, .classes = &.{}, .cluster = null },
    };
    const edges = [_]sg.Edge{
        .{ .id = 0, .from = 0, .to = 1, .kind = .solid, .arrow_from = .none, .arrow_to = .filled, .label = null },
        .{ .id = 2, .from = 0, .to = 1, .kind = .solid, .arrow_from = .none, .arrow_to = .none, .label = null, .stands_for_edges = &.{1} },
    };
    const end_labels = [_]prim.EndLabels{
        .{ label(0, "1"), label(1, "*") },
        .{ label(0, "2"), null },
    };
    const graph: sg.SemGraph = .{ .direction = .TD, .nodes = &nodes, .edges = &edges, .clusters = &.{}, .classes = &.{}, .end_labels = &end_labels, .arena = null };
    const placements = [_]sketch.NodePlacement{ kit.mkPlacement(0, .{ .x = 0, .y = 0, .w = 5, .h = 3 }), kit.mkPlacement(1, .{ .x = 0, .y = 10, .w = 5, .h = 3 }) };
    const eps = [_]port_plan.EdgePorts{
        .{ .edge = 0, .source = .{ .node = 0, .side = .south, .offset = 2 }, .target = .{ .node = 1, .side = .north, .offset = 2 }, .source_ordinal = 0, .target_ordinal = 0 },
        .{ .edge = 2, .source = .{ .node = 0, .side = .south, .offset = 3 }, .target = .{ .node = 1, .side = .north, .offset = 3 }, .source_ordinal = 0, .target_ordinal = 0 },
    };
    const got = try slots.claim(testing.allocator, graph, &placements, Plan{ .edges = &eps }, false);
    defer testing.allocator.free(got);
    try testing.expectEqual(@as(usize, 2), got.len);
    for (got) |s| {
        try testing.expectEqual(@as(sg.EdgeId, 0), s.edge);
        try testing.expectEqual(s.along(s.first_host).x + 1, s.first);
    }
    try testing.expectEqual(@as(i32, 3), got[0].row);
    try testing.expectEqual(@as(i32, 8), got[1].row);
}

test "a relation's two end labels keep two blank cells between them along the end runs" {
    defer @import("../../kit_test.zig").reset();
    for ([_]i32{ 3, 4 }) |far| {
        const s = slots.place(0, 0, label(0, "1"), .{ .x = 0, .y = 0 }, .east, false, false);
        const t = slots.place(0, 1, label(1, "*"), .{ .x = far + 1, .y = 0 }, .west, false, false);
        const poly = [_]P{ .{ .x = 1, .y = 0 }, .{ .x = far, .y = 0 } };
        try testing.expectEqual(far >= 4, slots.apart(s, t, &poly));
    }
    const s = slots.place(0, 0, label(0, "1"), .{ .x = 0, .y = 0 }, .east, false, false);
    const t = slots.place(0, 1, label(1, "*"), .{ .x = 2, .y = 4 }, .north, false, false);
    const bent = [_]P{ .{ .x = 1, .y = 0 }, .{ .x = 2, .y = 0 }, .{ .x = 2, .y = 3 } };
    try testing.expect(slots.apart(s, t, &bent));
    const near = slots.place(0, 1, label(1, "*"), .{ .x = 2, .y = 2 }, .north, false, false);
    const tight = [_]P{ .{ .x = 1, .y = 0 }, .{ .x = 2, .y = 0 }, .{ .x = 2, .y = 1 } };
    try testing.expect(!slots.apart(s, near, &tight));
}

test "only the owner's reserved stretch enters the clearing; its later ink and foreign ink stay out" {
    defer @import("../../kit_test.zig").reset();
    const s = [_]sketch.Slot{slots.place(7, 0, label(0, "1"), .{ .x = 0, .y = 0 }, .south, false, false)};
    const straight = [_]P{ .{ .x = 0, .y = 1 }, .{ .x = 0, .y = 6 } };
    try testing.expect(slots.kept(&s, 7, &straight));
    const turns_in = [_]P{ .{ .x = 0, .y = 1 }, .{ .x = 0, .y = 2 }, .{ .x = 4, .y = 2 } };
    try testing.expect(!slots.kept(&s, 7, &turns_in));
    const short = [_]P{ .{ .x = 0, .y = 1 }, .{ .x = 4, .y = 1 } };
    try testing.expect(!slots.kept(&s, 7, &short));
    const foreign = [_]P{ .{ .x = 2, .y = -3 }, .{ .x = 2, .y = 6 } };
    try testing.expect(!slots.kept(&s, 9, &foreign));
    const beyond = [_]P{ .{ .x = 3, .y = -3 }, .{ .x = 3, .y = 6 } };
    try testing.expect(slots.kept(&s, 9, &beyond));
}

test "a turn past the clearing keeps out of it on either side" {
    defer @import("../../kit_test.zig").reset();
    const s = slots.place(0, 0, label(0, "many"), .{ .x = 5, .y = 10 }, .north, true, false);
    const turn = s.along(slots.pastClearing(true, 4, true));
    for ([2]i32{ -6, 6 }) |dx| try testing.expect(slots.kept(&.{s}, 0, &.{ .{ .x = 5, .y = 10 }, turn, .{ .x = turn.x + dx, .y = turn.y } }));
    const early = s.along(slots.pastClearing(true, 4, true) - 1);
    try testing.expect(!slots.kept(&.{s}, 0, &.{ .{ .x = 5, .y = 10 }, early, .{ .x = early.x + 6, .y = early.y } }));
}

test "a route that cannot keep its own slot gives that up before the other edges' slots" {
    defer @import("../../kit_test.zig").reset();
    const a = testing.allocator;
    const all = [_]sketch.Slot{
        slots.place(0, 0, label(0, "1"), .{ .x = 0, .y = 0 }, .south, false, false),
        slots.place(1, 0, label(2, "2"), .{ .x = 9, .y = 0 }, .south, false, false),
    };
    const foreign = (try slots.relaxed(a, &all, &all, 0)).?;
    defer a.free(foreign);
    try testing.expectEqual(@as(usize, 1), foreign.len);
    try testing.expectEqual(@as(sg.EdgeId, 1), foreign[0].edge);
    try testing.expectEqual(@as(usize, 0), (try slots.relaxed(a, &all, foreign, 0)).?.len);
    try testing.expectEqual(null, try slots.relaxed(a, &all, &.{}, 0));
}

test "at a decorated end the first host is the decoration's base, never the decoration cell" {
    defer @import("../../kit_test.zig").reset();
    for ([_]sketch.Dir4{ .north, .south, .east, .west }) |side| {
        const s = slots.place(0, 0, label(0, "1"), .{ .x = 20, .y = 20 }, side, true, false);
        try testing.expectEqual(@as(u32, 2), s.first_host);
        const deco = s.tip();
        const base = s.along(2);
        if (s.vertical()) {
            try testing.expectEqual(base.y, s.row);
            try testing.expectEqual(base.x + 1, s.first);
            try testing.expect(s.row != deco.y);
        } else {
            try testing.expectEqual(base.y + 1, s.row);
            try testing.expect(s.first <= base.x and base.x <= s.last);
            try testing.expect(deco.x < s.first or deco.x > s.last);
        }
    }
}

test "at an undecorated end the host cells start at the first run cell past the port" {
    defer @import("../../kit_test.zig").reset();
    const s = slots.place(0, 0, label(0, "1"), .{ .x = 5, .y = 10 }, .north, false, false);
    try testing.expectEqual(@as(u32, 1), s.first_host);
    try testing.expectEqual(P{ .x = 5, .y = 9 }, s.along(s.first_host));
}

test "the base keeps its guards: its owner runs through it, no other line crosses it" {
    defer @import("../../kit_test.zig").reset();
    const s = slots.place(0, 0, label(0, "1..*"), .{ .x = 5, .y = 10 }, .north, true, false);
    const own = [_]P{ .{ .x = 5, .y = 9 }, .{ .x = 5, .y = 0 } };
    try testing.expect(slots.kept(&.{s}, 0, &own));
    const across_base = [_]P{ .{ .x = 0, .y = 8 }, .{ .x = 5, .y = 8 } };
    try testing.expect(!slots.kept(&.{s}, 1, &across_base));
}

test "a drawing whose route left a claim without a slot does not keep every slot, though every slot left is lawful" {
    defer @import("../../kit_test.zig").reset();
    const sl = slots.place(0, 0, label(0, "1"), .{ .x = 4, .y = 2 }, .south, false, false);
    const poly = [_]P{ .{ .x = 4, .y = 2 }, .{ .x = 4, .y = 12 } };
    const edges = [_]sketch.EdgePath{.{ .id = 0, .from = 0, .to = 1, .polyline = &poly, .port_from = .{ .node = 0, .side = .south, .offset = 2 }, .port_to = .{ .node = 1, .side = .north, .offset = 2 }, .arrow_from = .none, .arrow_to = .none, .label = null, .kind = .solid }};
    var s: sketch.Sketch = .{ .bbox = .{ .x = 0, .y = 0, .w = 20, .h = 20 }, .direction = .TD, .nodes = &.{}, .clusters = &.{}, .edges = &edges, .slots = &.{sl}, .diagnostics = &.{}, .budget = .{ .max_width = 20, .rung = 0 } };
    try testing.expect(slots.allKept(s));
    s.slots_omitted = 1;
    try testing.expect(!slots.allKept(s));
}
