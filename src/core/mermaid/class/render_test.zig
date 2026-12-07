const std = @import("std");
const render = @import("render.zig");
const parse = @import("parse.zig");
const graph = @import("graph.zig");
const check = @import("../check.zig");
const candidates = @import("../flowchart/candidates.zig");
const validate = @import("../flowchart/layout/validate.zig");
const sem_graph = @import("../flowchart/sem_graph.zig");

fn end(a: sem_graph.ArrowEnd) check.End {
    return switch (a) {
        .none => .none,
        .filled => .filled,
        .open => .open,
        .circle => .circle,
        .cross => .cross,
        .diamond_filled => .diamond_filled,
        .diamond_hollow => .diamond_hollow,
    };
}

/// Draws `source` at `width`, checks the grid against `want`, reads it back as faithful, and
/// checks that no port of the chosen layout sits on a separator row.
fn expectDrawn(source: []const u8, width: u32, want: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const d = try parse.parse(a, source);
    const g = try graph.build(a, &d);
    const result = try render.render(a, source, .{ .max_width = width });
    try std.testing.expect(!result.is_fallback);
    try std.testing.expectEqualStrings(want, std.mem.trimEnd(u8, result.output, "\n"));

    const labels = try a.alloc([]const u8, g.nodes.len);
    for (g.nodes, labels) |n, *l| l.* = n.label;
    const edges = try a.alloc(check.Relation, g.edges.len);
    for (g.edges, edges) |e, *r| r.* = .{
        .a = .{ .label = labels[e.from] },
        .end_a = end(e.arrow_from),
        .b = .{ .label = labels[e.to] },
        .end_b = end(e.arrow_to),
        .stroke = if (e.kind == .dotted) .dotted else .solid,
    };
    const j = try check.judge(a, .{ .labels = labels, .edges = edges }, result.output);
    try std.testing.expectEqual(check.Verdict.faithful, j.verdict);

    const list = try candidates.list(a, g, width);
    const chosen = list[try candidates.choose(a, g, list, .bridge)];
    try std.testing.expectEqual(@as(u32, 0), validate.portsOnRules(chosen.sketch));
}

test "a single class shows its stereotype, name, attributes and operations" {
    try expectDrawn(
        \\classDiagram
        \\    class Account {
        \\        <<entity>>
        \\        +String owner
        \\        -List~Txn~ history
        \\        +deposit(amount) bool
        \\        #audit()$ void
        \\    }
    , 80,
        \\┌───────────────────────┐
        \\│       «entity»        │
        \\│        Account        │
        \\├───────────────────────┤
        \\│ +String owner         │
        \\│ -List<Txn> history    │
        \\├───────────────────────┤
        \\│ +deposit(amount) bool │
        \\│ #audit()$ void        │
        \\└───────────────────────┘
    );
}

test "a class with operations only shows a blank attribute compartment above them" {
    try expectDrawn(
        \\classDiagram
        \\    class Runner {
        \\        +run() void
        \\    }
        \\    class Plain
    , 80,
        \\┌─────────────┐    ┌───────┐
        \\│   Runner    │    │ Plain │
        \\├─────────────┤    └───────┘
        \\│             │
        \\├─────────────┤
        \\│ +run() void │
        \\└─────────────┘
    );
}

test "an inheritance fan meets its parent under one hollow triangle" {
    try expectDrawn(
        \\classDiagram
        \\    Shape <|-- Circle
        \\    Shape <|-- Square
        \\    Shape <|-- Star
    , 80,
        \\              ┌───────┐
        \\              │ Shape │
        \\              └───────┘
        \\                  △
        \\                  │
        \\     ┌────────────┴┬────────────┐
        \\     │             │            │
        \\┌────┴───┐    ┌────┴───┐    ┌───┴──┐
        \\│ Circle │    │ Square │    │ Star │
        \\└────────┘    └────────┘    └──────┘
    );
}

test "composition and aggregation draw filled and hollow diamonds at the whole" {
    try expectDrawn(
        \\classDiagram
        \\    Car *-- Engine
        \\    Car o-- Driver
    , 80,
        \\         ┌─────┐
        \\         │ Car │
        \\         └─────┘
        \\           ◆ ◇
        \\     ┌─────┘ └─────┐
        \\     │             │
        \\     │             │
        \\┌────┴───┐    ┌────┴───┐
        \\│ Engine │    │ Driver │
        \\└────────┘    └────────┘
    );
}

test "dashed association and dependency keep their line and head" {
    try expectDrawn(
        \\classDiagram
        \\    Client ..> Api : calls
        \\    Client .. Log
        \\    Api --> Store
    , 80,
        \\┌────────┐
        \\│ Client │
        \\└───┬─┬──┘
        \\    ┊ └╌╌╌╌╌╌╌╌╌┐
        \\    └┐          ┊
        \\     ┊          ┊
        \\   calls        ┊
        \\     ┊          ┊
        \\     ▼          ┊
        \\  ┌─────┐    ┌──┴──┐
        \\  │ Api │    │ Log │
        \\  └──┬──┘    └─────┘
        \\     │
        \\     ▼
        \\ ┌───────┐
        \\ │ Store │
        \\ └───────┘
    );
}

test "a two-way relation, a self loop and a label" {
    try expectDrawn(
        \\classDiagram
        \\    Parent <--> Child : family
        \\    Child --> Child : next
    , 80,
        \\┌────────┐          ┌───────┐
        \\│ Parent │◀─family─▶│ Child │
        \\└────────┘          └──┬────┘
        \\                       │ ▲
        \\                  next │ │
        \\                       └─┘
    );
}

test "a self loop on a top-row class rises above it, clear of a class beside it" {
    try expectDrawn(
        \\classDiagram
        \\    Node --> Node : next
        \\    Node --> B
        \\    A --> B
    , 60,
        \\
        \\    ┌─next─┐
        \\    │      │
        \\    ▼      │
        \\┌──────┐   │┌───┐
        \\│ Node ├───┘│ A │
        \\└───┬──┘    └─┬─┘
        \\    └────┬────┘
        \\         │
        \\         ▼
        \\       ┌───┐
        \\       │ B │
        \\       └───┘
    );
}

test "left-right: a port moves off the separator row at the east midpoint" {
    try expectDrawn(
        \\classDiagram
        \\    direction LR
        \\    class Order {
        \\        +total int
        \\        +pay()
        \\        +ship()
        \\        +close()
        \\    }
        \\    Order --> Invoice
    , 80,
        \\┌────────────┐
        \\│   Order    │
        \\├────────────┤
        \\│ +total int │    ┌─────────┐
        \\├────────────┤ ┌─▶│ Invoice │
        \\│ +pay()     ├─┘  └─────────┘
        \\│ +ship()    │
        \\│ +close()   │
        \\└────────────┘
    );
}

test "bottom-up: the parent stands below its child" {
    try expectDrawn(
        \\classDiagram
        \\    direction BT
        \\    class Animal {
        \\        +String name
        \\        +eat() void
        \\    }
        \\    Animal <|-- Dog
    , 80,
        \\     ┌─────┐
        \\     │ Dog │
        \\     └──┬──┘
        \\        │
        \\        ▽
        \\┌──────────────┐
        \\│    Animal    │
        \\├──────────────┤
        \\│ +String name │
        \\├──────────────┤
        \\│ +eat() void  │
        \\└──────────────┘
    );
}

test "wide, backticked and generic names" {
    try expectDrawn(
        \\classDiagram
        \\    class 顧客 {
        \\        +名前 String
        \\    }
        \\    顧客 --> `Order Line`
        \\    `Order Line` --> Box~T~
    , 80,
        \\┌──────────────┐
        \\│     顧客     │
        \\├──────────────┤
        \\│ +名前 String │
        \\├──────────────┤
        \\│              │
        \\└───────┬──────┘
        \\        │
        \\        ▼
        \\ ┌────────────┐
        \\ │ Order Line │
        \\ └──────┬─────┘
        \\        │
        \\        ▼
        \\   ┌────────┐
        \\   │ Box<T> │
        \\   └────────┘
    );
}

test "a class name breaks at its spaces when the width is short" {
    try expectDrawn(
        \\classDiagram
        \\    class `Order Line Price Adjustment` {
        \\        +x int
        \\    }
    , 20,
        \\┌──────────────────┐
        \\│ Order Line Price │
        \\│    Adjustment    │
        \\├──────────────────┤
        \\│ +x int           │
        \\├──────────────────┤
        \\│                  │
        \\└──────────────────┘
    );
}

test "a class with no features keeps a name with no space whole and reports the clip" {
    const source =
        \\classDiagram
        \\    class VeryLongClassNameWithoutAnySpaces
    ;
    try expectDrawn(source, 30,
        \\┌────────────────────────────»
        \\│VeryLongClassNameWithoutAnyS»
        \\└────────────────────────────»
    );
    try expectClipped(source, 30);
}

test "a feature wider than the width is clipped and reported, never broken" {
    try expectDrawn(
        \\classDiagram
        \\    class Bean {
        \\        +setTransactionInterceptorChain(Config c) void
        \\    }
    , 30,
        \\┌────────────────────────────»
        \\│                     Bean   »
        \\├────────────────────────────»
        \\│                            »
        \\├────────────────────────────»
        \\│+setTransactionInterceptorCh»
        \\└────────────────────────────»
    );
    try expectClipped(
        \\classDiagram
        \\    class Bean {
        \\        +setTransactionInterceptorChain(Config c) void
        \\    }
    , 30);
}

/// The render at `width` reports that it cut the drawing.
fn expectClipped(source: []const u8, width: u32) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const result = try render.render(arena.allocator(), source, .{ .max_width = width });
    try std.testing.expect(result.clipped);
}

test "two decorated ends keep a run cell between them in every rung" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_][]const u8{ "A <|--|> B", "A *--* B", "A <--> B", "A o--|> B" }) |rel| {
        for ([_][]const u8{ "", "    direction LR\n" }) |dir| {
            const source = try std.fmt.allocPrint(a, "classDiagram\n{s}    {s}\n", .{ dir, rel });
            const d = try parse.parse(a, source);
            const g = try graph.build(a, &d);
            for (try candidates.list(a, g, 80)) |c| {
                try std.testing.expect(candidates.routes(c));
                const drawn = try candidates.draw(a, c, .bridge);
                try std.testing.expectEqual(@as(usize, 2), try countEnds(drawn.text));
                try expectRunBetweenEnds(drawn.text);
            }
        }
    }
}

fn isEnd(cp: u21) bool {
    return std.mem.indexOfScalar(u21, &[_]u21{ '△', '▷', '▽', '◁', '▲', '▶', '▼', '◀', '◆', '◇', '○' }, cp) != null;
}

fn countEnds(text: []const u8) !usize {
    var n: usize = 0;
    var it = (try std.unicode.Utf8View.init(text)).iterator();
    while (it.nextCodepoint()) |cp| n += @intFromBool(isEnd(cp));
    return n;
}

fn expectRunBetweenEnds(text: []const u8) !void {
    var rows: std.ArrayList([]const u21) = .empty;
    defer {
        for (rows.items) |r| std.testing.allocator.free(r);
        rows.deinit(std.testing.allocator);
    }
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        var cps: std.ArrayList(u21) = .empty;
        var it = (try std.unicode.Utf8View.init(line)).iterator();
        while (it.nextCodepoint()) |cp| try cps.append(std.testing.allocator, cp);
        try rows.append(std.testing.allocator, try cps.toOwnedSlice(std.testing.allocator));
    }
    for (rows.items, 0..) |row, y| for (row, 0..) |cp, x| {
        if (!isEnd(cp)) continue;
        if (x + 1 < row.len) try std.testing.expect(!isEnd(row[x + 1]));
        if (y + 1 < rows.items.len and x < rows.items[y + 1].len) try std.testing.expect(!isEnd(rows.items[y + 1][x]));
    };
}

test "notes draw as rounded boxes; a class's note hangs on a dashed line with no head" {
    try expectDrawn(
        \\classDiagram
        \\    note "Totals in cents"
        \\    Invoice --> Refund
        \\    note for Invoice "Issued once<br>never edited"
    , 60,
        \\╭─────────────────╮            ┌─────────┐
        \\│ Totals in cents │            │ Invoice │
        \\╰─────────────────╯            └───┬─┬───┘
        \\                            ┌──────┘ └╌╌╌╌╌╌╌┐
        \\                            │                ┊
        \\                            ▼                ┊
        \\                       ┌────────┐    ╭───────┴──────╮
        \\                       │ Refund │    │ Issued once  │
        \\                       └────────┘    │ never edited │
        \\                                     ╰──────────────╯
    );
}

test "a long note breaks at more of its spaces before the drawing is clipped" {
    try expectDrawn(
        \\classDiagram
        \\    Animal <|-- Duck
        \\    note for Animal "This is a very long note text that should wrap somewhere because it is long enough to exceed the width of a terminal of sixty columns"
    , 58,
        \\             ┌────────┐
        \\             │ Animal │
        \\             └─────┬──┘
        \\                 △ ┊
        \\    ┌────────────┘ └╌╌╌╌╌╌╌╌╌╌╌╌┐
        \\    │                           ┊
        \\    │                           ┊
        \\┌───┴──┐  ╭─────────────────────┴────────────────────╮
        \\│ Duck │  │    This is a very long note text that    │
        \\└──────┘  │ should wrap somewhere because it is long │
        \\          │ enough to exceed the width of a terminal │
        \\          │             of sixty columns             │
        \\          ╰──────────────────────────────────────────╯
    );
}

test "an empty class diagram is not drawn" {
    const result = try render.render(std.testing.allocator, "classDiagram\n", .{});
    try std.testing.expect(result.is_fallback);
    try std.testing.expect(result.fallback_reason == null);
}

/// The layout chosen at `width` runs in `direction` and is drawn whole, uncut.
fn expectChosen(source: []const u8, width: u32, direction: sem_graph.Direction) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const d = try parse.parse(a, source);
    const g = try graph.build(a, &d);
    const list = try candidates.list(a, g, width);
    const chosen = list[try candidates.choose(a, g, list, .bridge)];
    try std.testing.expectEqual(direction, chosen.sketch.direction);
    try std.testing.expect(chosen.sketch.bbox.w <= width);
    for (chosen.sketch.edges) |e| try std.testing.expect(e.routed());
    const result = try render.render(a, source, .{ .max_width = width });
    try std.testing.expect(!result.clipped);
}

test "a direction is kept while its drawing has no illegal ink, even with crossings" {
    const top_down =
        \\classDiagram
        \\    direction TB
        \\    Animal <|-- Dog
        \\    Animal <|-- Cat
        \\    Pet <|-- Dog
        \\    Pet <|-- Cat
    ;
    try expectDrawn(top_down, 120,
        \\  ┌────────┐    ┌─────┐
        \\  │ Animal │    │ Pet │
        \\  └────────┘    └─────┘
        \\      △ △         △ △
        \\      │ │         │ │
        \\┌─────│─┘         │ │
        \\│     └─┬─────────┘ │
        \\│       │           │
        \\└───────│─────────┐ │
        \\     ┌──┴──┐    ┌─┴─┴─┐
        \\     │ Dog │    │ Cat │
        \\     └─────┘    └─────┘
    );
    try expectChosen(top_down, 120, .TD);
    const four_heads =
        \\classDiagram
        \\    A --> C
        \\    A --> D
        \\    B --> C
        \\    B --> D
    ;
    try expectDrawn(four_heads, 120,
        \\┌───┐    ┌───┐
        \\│ A │    │ B │
        \\└┬─┬┘    └┬─┬┘
        \\ │ │      │ │
        \\ └┬───────┘ │
        \\  │└──────┐ │
        \\  ▼       ▼ ▼
        \\┌───┐    ┌───┐
        \\│ C │    │ D │
        \\└───┘    └───┘
    );
    try expectChosen(four_heads, 120, .TD);
    const right_left =
        \\classDiagram
        \\    direction RL
        \\    A --> C
        \\    A --> D
        \\    B --> C
        \\    B --> D
    ;
    try expectDrawn(right_left, 120,
        \\┌───┐    ┌───┐
        \\│ C │◀─┬─┤ A │
        \\└───┘  │ │   │
        \\┌───┐  │┌┤   │
        \\│ D │◀──┤└───┘
        \\└───┘  ││┌───┐
        \\       └─┤ B │
        \\        ││   │
        \\        └┤   │
        \\         └───┘
    );
    try expectChosen(right_left, 120, .RL);
}

test "breaking a name and dropping the padding combine before any clip" {
    const source =
        \\classDiagram
        \\    class Acct["Bank account holder record of the bank"] {
        \\        +String ownerNameOfTheAccount
        \\    }
    ;
    try expectDrawn(source, 32,
        \\┌─────────────────────────────┐
        \\│ Bank account holder record  │
        \\│         of the bank         │
        \\├─────────────────────────────┤
        \\│+String ownerNameOfTheAccount│
        \\├─────────────────────────────┤
        \\│                             │
        \\└─────────────────────────────┘
    );
    try expectChosen(source, 32, .TD);
}

test "the direction switches, then the padding drops, before any name is clipped" {
    const source =
        \\classDiagram
        \\    Shape <|-- Circle
        \\    Shape <|-- Square
        \\    Shape <|-- Triangle
        \\    Shape <|-- Hexagon
        \\    class Shape {
        \\        <<abstract>>
        \\        +area() double
        \\    }
    ;
    try expectDrawn(source, 32,
        \\┌──────────────┐
        \\│  «abstract»  │
        \\│    Shape     │
        \\├──────────────┤     ┌──────┐
        \\│              │◁─┬──┤Circle│
        \\├──────────────┤  │  └──────┘
        \\│+area() double│  │
        \\└──────────────┘  │
        \\                  │  ┌──────┐
        \\                  ├──┤Square│
        \\                  │  └──────┘
        \\                  │
        \\                  │
        \\                  │  ┌────────┐
        \\                  ├──┤Triangle│
        \\                  │  └────────┘
        \\                  │
        \\                  │
        \\                  │  ┌───────┐
        \\                  └──┤Hexagon│
        \\                     └───────┘
    );
    try expectChosen(source, 32, .LR);
}

test "a self loop the width would cut is still drawn and the clip is reported" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const result = try render.render(arena.allocator(),
        \\classDiagram
        \\    class Node {
        \\        +String aVeryLongAttributeNameThatIsWideEnough
        \\    }
        \\    Node --> Node : next
        \\    Node --> A
        \\    Node --> B
        \\    Node --> C
    , .{ .max_width = 50 });
    try std.testing.expect(result.clipped);
    try std.testing.expectEqualStrings(
        \\
        \\                        ┌───────────next─────────»
        \\                        │                        »
        \\                        ▼                        »
        \\┌──────────────────────────────────────────────┐ »
        \\│                     Node                     │ »
        \\├──────────────────────────────────────────────┤ »
        \\│+String aVeryLongAttributeNameThatIsWideEnough├─»
        \\├──────────────────────────────────────────────┤
        \\│                                              │
        \\└───────────────────────┬──────────────────────┘
        \\                   ┌────┼────┐
        \\                   │    │    │
        \\                   ▼    ▼    ▼
        \\                  ┌─┐  ┌─┐  ┌─┐
        \\                  │A│  │B│  │C│
        \\                  └─┘  └─┘  └─┘
    , std.mem.trimEnd(u8, result.output, "\n"));
}
