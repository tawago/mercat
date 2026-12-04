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

test "relations crossing a frame never merge their lines, and the frame stays" {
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
        try std.testing.expect(s.chosen.cand.sketch.clusters.len != 0);
        try std.testing.expectEqual(s.graph.direction, s.chosen.cand.sketch.direction);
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
    std.testing.log_level = .err;
    const source =
        \\classDiagram
        \\    Customer "c1" --> "cs" Card : holds
        \\    Ledger "l1" o-- "a01" Auditor
        \\    Journal "jm" --> "tn" Txn
    ;
    const ends = [_]struct { text: []const u8, at: []const u8, other: []const u8 }{
        .{ .text = "c1", .at = "Customer", .other = "Card" },  .{ .text = "cs", .at = "Card", .other = "Customer" },
        .{ .text = "l1", .at = "Ledger", .other = "Auditor" }, .{ .text = "a01", .at = "Auditor", .other = "Ledger" },
        .{ .text = "jm", .at = "Journal", .other = "Txn" },    .{ .text = "tn", .at = "Txn", .other = "Journal" },
    };
    for ([_]u32{ 60, 120 }) |w| {
        const s = try settled(a, source, w);
        const reported = try omissions(a, s);
        const grid = (try render.render(a, source, .{ .max_width = w })).output;
        var drawn: usize = 0;
        for (ends) |e| {
            const omitted = std.mem.indexOf(u8, reported, try std.fmt.allocPrint(a, "\"{s}\" at {s}", .{ e.text, e.at })) != null;
            const label = rowOf(grid, try std.fmt.allocPrint(a, "{s} ", .{e.text}));
            try std.testing.expectEqual(omitted, label == null);
            const row = label orelse continue;
            drawn += 1;
            const own = rowOf(grid, e.at).?;
            const other = rowOf(grid, e.other).?;
            const r: i64 = @intCast(row);
            try std.testing.expect(@abs(r - @as(i64, @intCast(own))) < @abs(r - @as(i64, @intCast(other))));
        }
        try std.testing.expectEqual(ends.len, drawn);
    }
}

fn rowOf(grid: []const u8, needle: []const u8) ?usize {
    var lines = std.mem.splitScalar(u8, grid, '\n');
    var row: usize = 0;
    while (lines.next()) |line| : (row += 1) {
        const padded = std.fmt.allocPrint(std.testing.allocator, " {s} ", .{line}) catch return null;
        defer std.testing.allocator.free(padded);
        if (std.mem.indexOf(u8, padded, needle) != null) return row;
    }
    return null;
}

test "a decorated back edge into a side port keeps a straight cell before it turns" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const source = "classDiagram\n  A <|-- B\n  A <|-- C\n  B <|.. A\n  B <|.. D\n  B <|.. E\n";
    for ([_]u32{ 60, 90, 120 }) |w| {
        const s = try settled(a, source, w);
        try std.testing.expectEqual(@as(u32, 0), ink_faults.strayHeads(s.chosen.report.lattice));
    }
}

test "an undecorated back edge keeps its own lane beside another back edge" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const source =
        \\classDiagram
        \\  direction BT
        \\  A o-- B : uses
        \\  C .. A
        \\  A *-- C
        \\  A --|> C
        \\  B --> A
        \\  A .. B
        \\  H -- C
        \\  A --> G
    ;
    for ([_]u32{ 60, 90, 120 }) |w| try std.testing.expectEqual(@as(u32, 0), try meets(a, try settled(a, source, w)));
}

test "lines meeting one class each keep room for their multiplicity at its heads" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const source = "classDiagram\n  Order \"*\" --> \"1\" Customer\n  Address \"*\" --> \"1\" Customer\n";
    for ([_]u32{ 60, 120 }) |w| try std.testing.expectEqualStrings("", try omissions(a, try settled(a, source, w)));
}

test "a short width takes the room of the widest multiplicity first, which then stands under its tip" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const source = "classDiagram\n  direction LR\n  Alpha \"1\" --> \"*\" Beta\n  Beta \"1\" --> \"0..5\" Gamma\n  Gamma \"1..*\" --> \"1\" Delta\n";
    const s = try settled(a, source, 58);
    try std.testing.expectEqual(.LR, s.chosen.cand.sketch.direction);
    try std.testing.expectEqualStrings("", try omissions(a, s));
    var under_tip: u32 = 0;
    for (s.chosen.cand.sketch.slots) |sl| under_tip += @intFromBool(sl.place == .border);
    try std.testing.expectEqual(@as(u32, 1), under_tip);
}

test "un-keying a stray inside a drawing with a namespace drops the key of the relation whose ink strayed" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const source =
        \\classDiagram
        \\  direction LR
        \\  namespace N {
        \\    class C3
        \\    class C6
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
    const g = try graph.build(a, &try parse.parse(a, source));
    const s = try settled(a, source, 90);
    try std.testing.expect(s.graph.clusters.len == 1);
    var unkeyed: std.ArrayListUnmanaged(u32) = .empty;
    for (g.edges, s.graph.edges) |before, after| if (before.share_key != null and after.share_key == null) try unkeyed.append(a, after.id);
    try std.testing.expectEqualSlices(u32, &.{2}, unkeyed.items);
    const e = s.graph.edgeById(2).?;
    const ends = [_][]const u8{ s.graph.nodeById(e.from).?.raw_id, s.graph.nodeById(e.to).?.raw_id };
    try std.testing.expect(std.mem.eql(u8, ends[0], "C1") and std.mem.eql(u8, ends[1], "C2") or std.mem.eql(u8, ends[0], "C2") and std.mem.eql(u8, ends[1], "C1"));
}
