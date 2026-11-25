const std = @import("std");
const parse = @import("parse.zig");
const graph = @import("graph.zig");

test "a class with any feature shows both feature compartments, an empty one blank" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const d = try parse.parse(a,
        \\classDiagram
        \\    class Full {
        \\        <<interface>>
        \\        +x int
        \\        +run() void
        \\    }
        \\    class OnlyOps {
        \\        +run() void
        \\    }
        \\    class OnlyAttrs {
        \\        +x int
        \\    }
        \\    class Bare
    );
    const g = try graph.build(a, &d);
    const want = [_]struct { []const u8, []const u32 }{
        .{ "«interface»\nFull\n+x int\n+run() void", &.{ 2, 3 } },
        .{ "OnlyOps\n\n+run() void", &.{ 1, 2 } },
        .{ "OnlyAttrs\n+x int\n", &.{ 1, 2 } },
        .{ "Bare", &.{} },
    };
    for (g.nodes, want) |n, w| {
        try std.testing.expectEqualStrings(w[0], n.label);
        try std.testing.expectEqualSlices(u32, w[1], n.compartment_starts);
        try std.testing.expectEqual(.rect, n.shape);
    }
    try std.testing.expectEqual(.TD, g.direction);
    try std.testing.expectEqual(.keyed, g.ink_sharing);
    try std.testing.expectEqual(@as(usize, 0), g.clusters.len);
}

test "relation edges run from the structural end and keep each end's decoration" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const d = try parse.parse(a,
        \\classDiagram
        \\    direction LR
        \\    Child --|> Parent : is a
        \\    Whole *-- Part
        \\    User ..> Service
        \\    Txn --o Ledger
    );
    const g = try graph.build(a, &d);
    try std.testing.expectEqual(.LR, g.direction);
    const names = [_][]const u8{ "Child", "Parent", "Whole", "Part", "User", "Service", "Txn", "Ledger" };
    const E = @TypeOf(g.edges[0]);
    const want = [_]struct { []const u8, []const u8, @FieldType(E, "arrow_from"), @FieldType(E, "arrow_to"), @FieldType(E, "kind") }{
        .{ "Parent", "Child", .open, .none, .solid },
        .{ "Whole", "Part", .diamond_filled, .none, .solid },
        .{ "User", "Service", .none, .filled, .dotted },
        .{ "Ledger", "Txn", .diamond_hollow, .none, .solid },
    };
    for (g.edges, want) |e, w| {
        try std.testing.expectEqualStrings(w[0], names[e.from]);
        try std.testing.expectEqualStrings(w[1], names[e.to]);
        try std.testing.expectEqual(w[2], e.arrow_from);
        try std.testing.expectEqual(w[3], e.arrow_to);
        try std.testing.expectEqual(w[4], e.kind);
    }
    try std.testing.expectEqualStrings("is a", g.edges[0].label.?);
}

test "a note is a rounded box joined to its class by a dashed undecorated anchor" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const d = try parse.parse(a,
        \\classDiagram
        \\    note "Totals in cents"
        \\    Invoice --> Refund
        \\    note for Invoice "Issued once\nnever edited"
        \\    note for Refund "Partial<br>or full"
        \\    note for Ghost "lost"
    );
    const g = try graph.build(a, &d);
    try std.testing.expectEqual(@as(usize, 6), g.nodes.len);
    const want = [_]struct { []const u8, []const u8 }{
        .{ "`note0`", "Totals in cents" },
        .{ "`note1`", "Issued once\nnever edited" },
        .{ "`note2`", "Partial\nor full" },
        .{ "`note3`", "lost" },
    };
    for (g.nodes[2..], want) |n, w| {
        try std.testing.expectEqualStrings(w[0], n.raw_id);
        try std.testing.expectEqualStrings(w[1], n.label);
        try std.testing.expectEqual(.round, n.shape);
        try std.testing.expectEqual(@as(usize, 0), n.compartment_starts.len);
    }
    try std.testing.expectEqual(@as(usize, 3), g.edges.len);
    const anchors = [_]struct { u32, u32 }{ .{ 0, 3 }, .{ 1, 4 } };
    for (g.edges[1..], anchors, 1..) |e, w, id| {
        try std.testing.expectEqual(@as(u32, @intCast(id)), e.id);
        try std.testing.expectEqual(w[0], e.from);
        try std.testing.expectEqual(w[1], e.to);
        try std.testing.expectEqual(.dotted, e.kind);
        try std.testing.expectEqual(.none, e.arrow_from);
        try std.testing.expectEqual(.none, e.arrow_to);
        try std.testing.expect(e.label == null);
    }
    try std.testing.expect(graph.anchorOf(&d, d.notes.items[3]) == null);
}
