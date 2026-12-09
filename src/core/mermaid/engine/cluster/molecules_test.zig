const std = @import("std");
const kit = @import("../../kit_test.zig");
const testing = std.testing;
const sketch = @import("../sketch.zig");
const sg = @import("../sem_graph.zig");
const recurse = @import("../recurse.zig");
const coords = @import("../layout.zig");
const budget = @import("../budget.zig");
const permits_mod = @import("../ledger/permits.zig");
const molecules = @import("molecules.zig");

fn graphOf(dir: sg.Direction, body: []const u8) !sg.SemGraph {
    return kit.graph(try std.fmt.allocPrint(kit.arena(), "flowchart {s}\n{s}", .{ @tagName(dir), body }));
}

fn moleculeOf(a: std.mem.Allocator, graph: sg.SemGraph) ![]u32 {
    const stamped = try sg.stampMolecules(a, graph);
    const stamps = try a.alloc([]const u32, graph.nodes.len);
    const named = try a.alloc(u32, graph.nodes.len);
    for (stamped.nodes, stamps, named) |n, *s, *at| {
        s.* = try a.dupe(u32, &.{n.graph_molecule});
        at.* = n.named;
    }
    const part = try sg.partMolecules(a, stamps, named);
    const out = try a.alloc(u32, graph.nodes.len);
    for (graph.nodes, part) |n, m| out[n.id] = m;
    return out;
}

fn expectApart(a: std.mem.Allocator, graph: sg.SemGraph, s: sketch.Sketch) !void {
    const mol = try moleculeOf(a, graph);
    var n: u32 = 0;
    for (mol) |m| n = @max(n, m + 1);
    try testing.expectEqual(@as(usize, n), s.molecules.len);
    const rects = s.molecules;
    for (s.nodes) |p| {
        const r = rects[mol[p.id]];
        try testing.expect(r.x <= p.rect.x and p.rect.right() <= r.right() and r.y <= p.rect.y and p.rect.bottom() <= r.bottom());
    }
    for (s.edges) |e| for (e.polyline) |pt| try testing.expect(rects[mol[e.from]].contains(pt));
    for (s.rails) |rail| {
        const r = rects[mol[rail.pivot]];
        for (rail.stem) |pt| try testing.expect(r.contains(pt));
        for (rail.taps) |t| try testing.expect(r.contains(t.at) and r.contains(t.landing));
    }
    for (s.slots) |sl| {
        const r = rects[mol[sl.node]];
        try testing.expect(r.contains(.{ .x = sl.first, .y = sl.row }) and r.contains(.{ .x = sl.last, .y = sl.row }));
    }
    for (rects, 0..) |r, i| for (rects[i + 1 ..]) |o| {
        const grown: sketch.Rect = .{ .x = r.x - 1, .y = r.y - 1, .w = r.w + 2, .h = r.h + 2 };
        try testing.expect(!grown.overlaps(o));
    };
}

const three = "Mailer --> Queue\nQueue -- pull --> Worker\nWorker --> Mailer";
const eight = "Gateway\nAuth\nStore\nAudit[Audit Log]\nGateway -- login --> Auth\nGateway --> Store\nStore -- back --> Gateway\n" ++ three ++ "\nAudit -- self --> Audit\nLonely";

test "molecule nodes share no cell and stand at least one blank cell apart, at every degradation step and width" {
    defer @import("../../kit_test.zig").reset();
    const a = kit.arena();
    for ([_]sg.Direction{ .TD, .BT, .LR, .RL }) |dir| {
        const graph = try graphOf(dir, eight);
        const plan = (try permits_mod.build(a, graph, .joined)).plan;
        for ([_]u32{ 30, 60, 120 }) |w| for ([_]budget.Rung{ .natural, .tight, .wrap_labels, .switch_direction, .truncate }) |rung| {
            const cand = try budget.run(a, graph, &plan, w, rung, .raw);
            try expectApart(a, graph, cand.sketch);
        };
    }
}

test "a molecule nodes cut from a Graph draws as the same nodes written alone" {
    defer @import("../../kit_test.zig").reset();
    const a = kit.arena();
    for ([_]sg.Direction{ .TD, .BT, .LR, .RL }) |dir| {
        const whole = try recurse.layoutPieces(a, try graphOf(dir, eight), .{});
        const alone = try recurse.layoutPieces(a, try graphOf(dir, three), .{});
        const w = whole.molecules[2];
        const dx = w.x - alone.bbox.x;
        const dy = w.y - alone.bbox.y;
        try testing.expectEqual(.{ alone.bbox.w, alone.bbox.h }, .{ w.w, w.h });
        for (alone.nodes) |p| {
            const q = sketch.placementById(whole.nodes, p.id + 4).?;
            try testing.expectEqual(sketch.Rect{ .x = p.rect.x + dx, .y = p.rect.y + dy, .w = p.rect.w, .h = p.rect.h }, q.rect);
        }
        for (alone.edges) |e| {
            const f = sketch.pathById(whole.edges, e.id + 3).?;
            try testing.expectEqual(e.polyline.len, f.polyline.len);
            for (e.polyline, f.polyline) |p, q| try testing.expectEqual(sketch.Point{ .x = p.x + dx, .y = p.y + dy }, q);
        }
    }
}

test "molecule nodes lie side by side in the order the source names them, their first boxes level" {
    defer @import("../../kit_test.zig").reset();
    const a = kit.arena();
    for ([_]sg.Direction{ .TD, .BT, .LR, .RL }) |dir| {
        const s = try recurse.layoutPieces(a, try graphOf(dir, "Node -- next --> Node\nA --> B"), .{});
        try testing.expectEqual(.{ @as(usize, 2), molecules.firstLine(s, &.{0}) }, .{ s.molecules.len, molecules.firstLine(s, &.{1}) });
        const r = s.molecules;
        const spacing: i32 = 4;
        switch (dir) {
            .TD, .BT => try testing.expectEqual(r[0].right() + spacing, r[1].x),
            .LR, .RL => try testing.expectEqual(r[0].bottom() + spacing, r[1].y),
        }
    }
}

test "molecule nodes wrap only when the next would pass the width; one wider than the width stands alone" {
    defer @import("../../kit_test.zig").reset();
    const a = kit.arena();
    const boxes = [_]molecules.Box{
        .{ .across = 10, .along = 3, .rise = 0 },
        .{ .across = 10, .along = 5, .rise = 2 },
        .{ .across = 30, .along = 3, .rise = 0 },
        .{ .across = 5, .along = 3, .rise = 1 },
    };
    const at = try molecules.arrange(a, &boxes, 1, 21, true);
    try testing.expectEqual(.{ sketch.Point{ .x = 0, .y = 2 }, sketch.Point{ .x = 11, .y = 0 }, sketch.Point{ .x = 0, .y = 6 }, sketch.Point{ .x = 0, .y = 10 } }, .{ at[0], at[1], at[2], at[3] });
    const one_row = try molecules.arrange(a, &boxes, 1, 21, false);
    try testing.expectEqual(sketch.Point{ .x = 22, .y = 2 }, one_row[2]);
}

test "in right-left the first boxes stand level at the right; in bottom-up a wrapped row lies above" {
    defer @import("../../kit_test.zig").reset();
    const a = kit.arena();
    const four = "Alpha --> Beta\nGamma -- loop --> Gamma\nDelta";
    const rl = try recurse.layoutPieces(a, try graphOf(.RL, four), .{});
    const right = sketch.placementById(rl.nodes, 0).?.rect.right();
    try testing.expectEqual(.{ right, right }, .{ sketch.placementById(rl.nodes, 2).?.rect.right(), sketch.placementById(rl.nodes, 3).?.rect.right() });
    var narrow: coords.LayoutOptions = .{};
    narrow.max_width = 20;
    const bt = try recurse.layoutPieces(a, try graphOf(.BT, four), narrow);
    try testing.expectEqual(@as(usize, 3), bt.molecules.len);
    try testing.expect(bt.molecules[2].bottom() < bt.molecules[0].y);
}
