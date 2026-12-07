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
    try std.testing.expect(!g.sharing_by_place);
    try std.testing.expect(g.plain_base and g.plain_member_base and g.one_rail_line and g.related_divergent_apart);
    try std.testing.expectEqual(@as(@TypeOf(g.degradation), .{ .walk = .in_order, .unshare_strays = true, .omit_cluster_boundaries = true }), g.degradation);
    for (g.edges) |e| try std.testing.expect(e.fusion_closed);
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

test "each namespace holding a class or note is a cluster titled by its name; an empty one is not drawn" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const d = try parse.parse(a,
        \\classDiagram
        \\    namespace Empty {
        \\    }
        \\    namespace App {
        \\        class Shell
        \\        namespace Domain {
        \\            class Order
        \\        }
        \\    }
        \\    class Client
        \\    note for Order "priced"
    );
    try std.testing.expectEqualSlices(?u32, &.{ null, 0, 1 }, try graph.drawnNamespaces(a, &d));
    const g = try graph.build(a, &d);
    try std.testing.expectEqual(@as(usize, 2), g.clusters.len);
    const app = g.clusters[0];
    const domain = g.clusters[1];
    try std.testing.expectEqualStrings("App", app.label);
    try std.testing.expect(app.parent == null);
    try std.testing.expectEqualSlices(u32, &.{0}, app.members);
    try std.testing.expectEqualSlices(u32, &.{1}, app.sub_clusters);
    try std.testing.expectEqualStrings("Domain", domain.label);
    try std.testing.expectEqual(@as(?u32, 0), domain.parent);
    try std.testing.expectEqualSlices(u32, &.{ 1, 3 }, domain.members);
    try std.testing.expectEqual(@as(?u32, 0), g.nodes[0].cluster);
    try std.testing.expectEqual(@as(?u32, 1), g.nodes[1].cluster);
    try std.testing.expect(g.nodes[2].cluster == null);
    try std.testing.expectEqual(@as(?u32, 1), g.nodes[3].cluster);
}

test "each relation states its earlier-layer class: the one structural end, else the class written first" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const d = try parse.parse(a,
        \\classDiagram
        \\    Child --|> Parent
        \\    Whole *-- Part
        \\    User ..> Service
        \\    Txn --o Ledger
        \\    Order <-- Cart
        \\    Pair *--* Twin
        \\    note for Child "leaf"
    );
    const g = try graph.build(a, &d);
    const names = [_][]const u8{ "Child", "Parent", "Whole", "Part", "User", "Service", "Txn", "Ledger", "Order", "Cart", "Pair", "Twin" };
    const want = [_][]const u8{ "Parent", "Whole", "User", "Ledger", "Order", "Pair" };
    for (g.edges[0..want.len], want) |e, w| try std.testing.expectEqualStrings(w, names[e.earlier.?]);
    try std.testing.expect(g.edges[want.len].earlier == null);
}

test "the Graph carries the skipped source lines" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const d = try parse.parse(a, "classDiagram\nclass A extra words\nclass B\n<<interface>> A B");
    const g = try graph.build(a, &d);
    try std.testing.expectEqual(@as(u32, 2), g.skipped_lines);
    try std.testing.expectEqual(d.skipped, g.skipped_lines);
}

test "a note takes its place in the naming order where it is written, though the node list holds every class first" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const d = try parse.parse(a,
        \\classDiagram
        \\    note "first"
        \\    class A
        \\    note for B "on B"
        \\    A --> B
        \\    note "last"
    );
    const g = try graph.build(a, &d);
    const want = [_]struct { []const u8, u32 }{
        .{ "A", 1 },
        .{ "B", 3 },
        .{ "`note0`", 0 },
        .{ "`note1`", 2 },
        .{ "`note2`", 4 },
    };
    try std.testing.expectEqual(want.len, g.nodes.len);
    for (g.nodes, want) |n, w| {
        try std.testing.expectEqualStrings(w[0], n.raw_id);
        try std.testing.expectEqual(w[1], n.named);
    }
}
