const std = @import("std");
const render = @import("render.zig");
const parse = @import("parse.zig");
const graph = @import("graph.zig");
const check = @import("../check.zig");
const entry = @import("../flowchart/entry.zig");
const select = @import("../flowchart/select.zig");
const ink_faults = @import("../flowchart/raster/ink_faults.zig");

fn settled(a: std.mem.Allocator, source: []const u8, width: u32) !select.Settled {
    std.testing.log_level = .err;
    const g = try graph.build(a, &try parse.parse(a, source));
    return select.settle(a, g, width, .bridge);
}

fn omissions(a: std.mem.Allocator, s: select.Settled) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(a);
    try entry.writeOmissions(&out.writer, s.graph, s.chosen.cand.sketch, s.chosen.report.label_plan);
    return out.written();
}

fn meets(a: std.mem.Allocator, s: select.Settled) !u32 {
    const keys = try a.alloc(?u8, s.graph.edges.len);
    for (s.graph.edges, keys) |e, *k| k.* = e.share_key;
    return ink_faults.meets(a, s.chosen.cand.sketch, keys);
}

test "a shared tree never closes a loop of ink" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const source =
        \\classDiagram
        \\  direction BT
        \\  class C0 {
        \\    +run() void
        \\    +run() void
        \\  }
        \\  class C2 {
        \\    +id int
        \\    +name
        \\    +id int
        \\  }
        \\  class C4 {
        \\    +run() void
        \\  }
        \\  C1 ..|> C3
        \\  C1 ..|> C6
        \\  C1 ..|> C2
        \\  C1 ..|> C0
        \\  C2 --|> C5
        \\  C2 --|> C7
        \\  C2 "1" --|> "*" C6
        \\  C2 --|> C4
    ;
    const s = try settled(a, source, 60);
    try std.testing.expectEqual(@as(usize, 0), (try ink_faults.loopEdges(a, s.chosen.report.lattice)).len);
}

test "sharing never turns a direction the separate lines keep" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const source =
        \\classDiagram
        \\  class C1 {
        \\    +name
        \\    +run() void
        \\  }
        \\  class C5 {
        \\    +id int
        \\  }
        \\  class C8 {
        \\    +run() void
        \\  }
        \\  C0 <|-- C1
        \\  C0 <|-- C6
        \\  C0 <|-- C3
        \\  C0 <|-- C7
        \\  C7 --* C4
        \\  C7 --* C8
        \\  C7 --* C6
        \\  C7 --* C2
        \\  C2 -- C7
    ;
    const s = try settled(a, source, 58);
    try std.testing.expectEqual(.TD, s.chosen.cand.sketch.direction);
}

test "links with one more link at their class still share where the closure allows" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const s = try settled(a, "classDiagram\n  A -- B\n  A -- C\n  B -- C\n  A -- D\n", 90);
    try std.testing.expectEqual(@as(usize, 1), s.chosen.cand.sketch.rails.len);
}

test "a wide multiplicity across the layers gets a run long enough to keep its own half" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_][]const u8{
        "classDiagram\n  direction LR\n  A \"1\" --> \"0..many\" B\n",
        "classDiagram\n  direction RL\n  A \"0..many\" --> B\n",
        "classDiagram\n  direction LR\n  A \"1\" --> \"0..5\" B\n",
    }) |source| for ([_]u32{ 60, 120 }) |w| {
        try std.testing.expectEqualStrings("", try omissions(a, try settled(a, source, w)));
    };
}

test "an end label too wide to place keeps the declared direction" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const s = try settled(a, "classDiagram\n  A \"1\" --> \"0..twentyfive_chars_long_x\" B\n", 28);
    try std.testing.expectEqual(.TD, s.chosen.cand.sketch.direction);
    try std.testing.expect(std.mem.indexOf(u8, try omissions(a, s), "0..twentyfive_chars_long_x") != null);
}

test "two lines leaving one class each keep room for their multiplicity there" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const source = "classDiagram\n  Customer \"1\" --> \"*\" Order\n  Customer \"1\" --> \"*\" Address\n";
    for ([_]u32{ 60, 120 }) |w| try std.testing.expectEqualStrings("", try omissions(a, try settled(a, source, w)));
}

test "an end label is never as near another relation's corner as its own line" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const source =
        \\classDiagram
        \\  class Customer {
        \\    +String name
        \\    +orders() List
        \\  }
        \\  class Order {
        \\    +int id
        \\  }
        \\  class Address
        \\  Customer "1" --> "0..*" Order : places
        \\  Customer "1" --> "1..2" Address : lives at
        \\  Order "*" --> "1" Address
    ;
    const result = try render.render(a, source, .{ .max_width = 120 });
    var lines = std.mem.splitScalar(u8, result.output, '\n');
    while (lines.next()) |line| {
        const at = std.mem.indexOf(u8, line, "* ") orelse continue;
        const after = line[at + 2 ..];
        try std.testing.expect(!std.mem.startsWith(u8, after, "┌") and !std.mem.startsWith(u8, after, "┐"));
    }
}

test "relations crossing a frame never merge their lines, and a frame they cannot cross cleanly is left out" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_][]const u8{
        "classDiagram\n  direction LR\n  namespace Core {\n    class Engine\n  }\n  A ..> Engine\n  B ..> Engine\n  C ..> Engine\n",
        "classDiagram\n  direction LR\n  namespace Core {\n    class P\n  }\n  namespace Ext {\n    class Q\n    class R\n  }\n  P ..> Q\n  P ..> R\n",
        "classDiagram\n  namespace Core {\n    class P\n  }\n  namespace Ext {\n    class Q\n    class R\n  }\n  P --> Q\n  P --> R\n  Q <|-- R\n",
        "classDiagram\n  namespace Core {\n    class Engine\n    class Part\n  }\n  Engine --> Part\n  Car --> Part\n",
        "classDiagram\n  namespace Core {\n    class Engine\n    class Part\n  }\n  Car *-- Engine\n  Car *-- Wheel\n  Engine o-- Part\n  Wheel --> Part\n  Car --> Part\n",
    }) |source| for ([_]u32{ 60, 120 }) |w| {
        const s = try settled(a, source, w);
        try std.testing.expectEqual(@as(u32, 0), try meets(a, s));
        try std.testing.expectEqual(@as(u32, 0), s.chosen.report.edge_cells_lost);
        try std.testing.expectEqual(@as(u32, 0), s.chosen.report.crossings.foreign_junction_violation);
    };
}

test "a drawing reads back as relations written out by hand" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    std.testing.log_level = .err;
    const source =
        \\classDiagram
        \\    Animal <|-- Duck
        \\    Animal <|-- Fish
        \\    Pond o-- Duck
        \\    Duck ..> Fish
        \\    Fish *-- Fin
    ;
    const labels = [_][]const u8{ "Animal", "Duck", "Fish", "Pond", "Fin" };
    const r = struct {
        fn of(x: []const u8, ex: check.End, y: []const u8, ey: check.End, stroke: check.Stroke) check.Relation {
            return .{ .a = .{ .label = x }, .end_a = ex, .b = .{ .label = y }, .end_b = ey, .stroke = stroke };
        }
    }.of;
    const relations = [_]check.Relation{
        r("Animal", .open, "Duck", .none, .solid),
        r("Animal", .open, "Fish", .none, .solid),
        r("Pond", .diamond_hollow, "Duck", .none, .solid),
        r("Duck", .none, "Fish", .filled, .dotted),
        r("Fish", .diamond_filled, "Fin", .none, .solid),
    };
    for ([_]u32{ 60, 120 }) |w| {
        const result = try render.render(a, source, .{ .max_width = w });
        const j = try check.judge(a, .{ .labels = &labels, .edges = &relations }, result.output);
        try std.testing.expectEqual(check.Verdict.faithful, j.verdict);
    }
}

test "each multiplicity is drawn beside its own end or reported with that end" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const source =
        \\classDiagram
        \\    Customer "1" --> "*" Card : holds
        \\    Ledger "1" o-- "0..1" Auditor
        \\    Journal "1..*" --> "n" Txn
    ;
    const ends = [_]struct { text: []const u8, at: []const u8 }{
        .{ .text = "\"1\" at Customer", .at = "1" },      .{ .text = "\"*\" at Card", .at = "*" },
        .{ .text = "\"1\" at Ledger", .at = "1" },        .{ .text = "\"0..1\" at Auditor", .at = "0..1" },
        .{ .text = "\"1..*\" at Journal", .at = "1..*" }, .{ .text = "\"n\" at Txn", .at = "n" },
    };
    for ([_]u32{ 60, 120 }) |w| {
        const s = try settled(a, source, w);
        const reported = try omissions(a, s);
        var drawn: usize = 0;
        for (ends) |e| drawn += @intFromBool(std.mem.indexOf(u8, reported, e.text) == null);
        var placed: usize = 0;
        for (s.chosen.report.label_plan.ends) |p| placed += @intFromBool(p.omitted == null);
        try std.testing.expectEqual(drawn, placed);
        try std.testing.expectEqual(@as(usize, ends.len), s.chosen.report.label_plan.ends.len);
        try std.testing.expect(placed >= 4);
    }
}
