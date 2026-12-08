const std = @import("std");
const kit = @import("../kit_test.zig");
const render = @import("render.zig");
const parse = @import("parse.zig");
const graph = @import("graph.zig");
const entry = @import("../engine/render.zig");
const select = @import("../engine/select.zig");

fn expectGrid(source: []const u8, want: []const u8) !void {
    const result = try render.render(kit.arena(), source, .{ .max_width = 80 });
    try std.testing.expect(!result.is_fallback);
    try std.testing.expectEqualStrings(want, std.mem.trimEnd(u8, result.output, "\n"));
}

fn omissions(a: std.mem.Allocator, source: []const u8) ![]const u8 {
    return omissionsAt(a, source, 80);
}

fn omissionsAt(a: std.mem.Allocator, source: []const u8, width: u32) ![]const u8 {
    const g = try kit.classGraph(source);
    const settled = try select.settle(a, g, width, .bridge);
    var out: std.Io.Writer.Allocating = .init(a);
    try entry.writeOmissions(&out.writer, settled.graph, settled.chosen.cand.sketch, settled.chosen.report.label_plan);
    return out.written();
}

test "a multiplicity stands right of a vertical end run, beside the head's base" {
    try expectGrid(
        \\classDiagram
        \\    Customer "1" --> "*" Order : places
    ,
        \\┌──────────┐
        \\│ Customer │
        \\└─────┬────┘
        \\      │1
        \\      │
        \\      │
        \\    places
        \\      │
        \\      │
        \\      │*
        \\      ▼
        \\  ┌───────┐
        \\  │ Order │
        \\  └───────┘
    );
}

test "a multiplicity stands below a horizontal end run" {
    try expectGrid(
        \\classDiagram
        \\    direction LR
        \\    Customer "1" --> "*" Order : places
    ,
        \\┌──────────┐             ┌───────┐
        \\│ Customer ├───places───▶│ Order │
        \\└──────────┘1          * └───────┘
    );
}

test "a multiplicity keeps off the diamond and its base and stays on its own relation" {
    try expectGrid(
        \\classDiagram
        \\    Car *-- "4" Wheel
        \\    Car o-- "0..5" Seat
    ,
        \\       ┌─────┐
        \\       │ Car │
        \\       └─────┘
        \\         ◆ ◇
        \\    ┌────┘ └─────┐
        \\    │            │
        \\    │4           │0..5
        \\┌───┴───┐    ┌───┴──┐
        \\│ Wheel │    │ Seat │
        \\└───────┘    └──────┘
    );
}

test "a plain relation and a plain self relation leave no end label out" {
    const a = kit.arena();
    try std.testing.expectEqualStrings("", try omissions(a, "classDiagram\n    Customer \"1\" --> \"*\" Order : places\n"));
    try std.testing.expectEqualStrings("", try omissions(a, "classDiagram\n    Node \"1\" --> \"*\" Node : next\n"));
}

test "for now a self relation's loop grows as far as its two end labels need" {
    try expectGrid(
        \\classDiagram
        \\    Node "1" --> "*" Node : next
    ,
        \\
        \\    ┌─next─┐
        \\    │      │
        \\    │*     │
        \\    ▼      │
        \\┌──────┐   │
        \\│ Node ├───┘
        \\└──────┘1
    );
    try expectGrid(
        \\classDiagram
        \\    direction LR
        \\    Node "1" --> "*" Node
    ,
        \\┌──────┐
        \\│ Node │
        \\└┬─────┘
        \\ │1   ▲
        \\ │    │*
        \\ └────┘
    );
}

test "a self relation whose labels' growth the width would cut keeps the loop it is drawn with without them" {
    const a = kit.arena();
    const cases = [_]struct { source: []const u8, width: u32, middle: []const u8 }{
        .{ .source = "classDiagram\n    Employee \"0..1 manager\" --> \"0..* reports\" Employee : manages\n", .width = 20, .middle = "manages" },
        .{ .source = "classDiagram\n    Node \"abcdefghijklmnopqrstuvwx\" --> \"ABCDEFGHIJKLMNOPQRSTUVWX\" Node : link\n", .width = 30, .middle = "link" },
        .{ .source =
        \\classDiagram
        \\class Category {
        \\+String name
        \\+List~Category~ children
        \\+addChild(Category c) void
        \\}
        \\class Product
        \\class Supplier
        \\Category "0..1 parent" --> "0..* children" Category : contains
        \\Category "1" --> "*" Product
        \\Category "1" --> "*" Supplier
        \\
        , .width = 40, .middle = "contains" },
    };
    for (cases) |c| {
        const said = try omissionsAt(a, c.source, c.width);
        try std.testing.expect(std.mem.indexOf(u8, said, "could not be routed") == null);
        const result = try render.render(a, c.source, .{ .max_width = c.width });
        try std.testing.expect(std.mem.indexOf(u8, result.output, c.middle) != null);
    }
}

test "a self relation's loop with no class beside it grows to carry its label on its top run" {
    try expectGrid(
        \\classDiagram
        \\    class Category {
        \\      +String name
        \\      +List~Category~ children
        \\      +addChild(Category c) void
        \\    }
        \\    class Product
        \\    Category "0..1 parent" --> "0..* children" Category : contains
    ,
        \\
        \\               ┌────────contains─────────┐
        \\               │                         │
        \\               │0..* children            │
        \\               ▼                         │
        \\┌────────────────────────────┐           │    ┌─────────┐
        \\│          Category          │           │    │ Product │
        \\├────────────────────────────┤           │    └─────────┘
        \\│ +String name               │           │
        \\│ +List<Category> children   ├───────────┘
        \\├────────────────────────────┤0..1 parent
        \\│ +addChild(Category c) void │
        \\└────────────────────────────┘
    );
}

test "a self relation keeps each multiplicity at the end it was written at" {
    try expectGrid(
        \\classDiagram
        \\    Node "1" <-- "*" Node
    ,
        \\    ┌──────┐
        \\    │      │
        \\    │*     │
        \\┌───┴──┐   │
        \\│ Node │◀──┘
        \\└──────┘ 1
    );
}

test "a horizontal end run too short for an ordinary slot holds its label under the tip" {
    const result = try render.render(kit.arena(),
        \\classDiagram
        \\  direction LR
        \\  Alpha "1" --> "*" Beta
        \\  Beta "1" --> "0..5" Gamma
        \\  Gamma "1..*" --> "1" Delta
    , .{ .max_width = 58 });
    try std.testing.expectEqualStrings(
        \\┌───────┐      ┌──────┐    ┌───────┐         ┌───────┐
        \\│ Alpha ├─────▶│ Beta ├───▶│ Gamma ├────────▶│ Delta │
        \\└───────┘1   * └──────┘1  0..5─────┘1..*   1 └───────┘
    , std.mem.trimEnd(u8, result.output, "\n"));
}

test "two relations between one pair keep their multiplicities clear of each other's line" {
    try expectGrid(
        \\classDiagram
        \\    direction LR
        \\    A "3" --> "4" B
        \\    A "1" <--> "2" B
    ,
        \\┌───┐       ┌───┐
        \\│ A ├──────▶│ B │
        \\│   │3    4 │   │
        \\│   │       │   │
        \\│   │◀─────▶│   │
        \\└───┘ 1   2 └───┘
    );
}

test "an end label keeps clear of a neighbouring relation's corner" {
    try expectGrid(
        \\classDiagram
        \\    direction LR
        \\    Hub "a" --> "*" A
        \\    Hub "b" --> "0..1" B
        \\    Hub --> C
        \\    Hub --> D
    ,
        \\┌─────┐
        \\│ Hub ├────┐
        \\│     │a   │
        \\│     │    │      ┌───┐
        \\│     ├──┐ └─────▶│ A │
        \\│     │b │      * └───┘
        \\│     │  │        ┌───┐
        \\│     ├┐ └───────▶│ B │
        \\└─────┘│     0..1 └───┘
        \\       │          ┌───┐
        \\       ├─────────▶│ C │
        \\       │          └───┘
        \\       │          ┌───┐
        \\       └─────────▶│ D │
        \\                  └───┘
    );
}

test "an end label does not pass its relation's middle label" {
    try expectGrid(
        \\classDiagram
        \\    direction RL
        \\    A "1" <--> "2" B
        \\    A "3" --> "4" B
        \\    B "x" ..> "y" A
        \\    A "self1" --> "self2" A
        \\    C "1" -- "n" D : link
        \\    C ..|> I
        \\    D ..|> I
    ,
        \\┌───┐       ┌───────────────────┐
        \\│ B │◀──────┤         A         │
        \\│   │ 4    3│                   │
        \\│   │       │                   │
        \\│   │◀─────▶│                   │
        \\└─┬─┘ 2   1 └───────┬───────────┘
        \\  ┊x           ▲    │self1   ▲
        \\  └╌╌╌╌╌╌╌╌╌╌╌╌┘    │        │self2
        \\               y    └────────┘
        \\
        \\          ┌╌╌╌╌╌╌╌╌╌╌╌╌╌╌┐
        \\          ┊              ┊
        \\   ┌───┐  ┊        ┌───┐ ┊  ┌───┐
        \\   │ D ├────link───┤ C ├╌╌╌▷│ I │
        \\   │   │n ┊       1└───┘ ┊  │   │
        \\   │   │  ┊              └╌▷│   │
        \\   │   ├╌╌┘                 └───┘
        \\   └───┘
    );
}

test "multiplicities do not turn the declared direction" {
    try expectGrid(
        \\classDiagram
        \\    direction TB
        \\    A "3" --> "4" B
        \\    A "1" <--> "2" B
    ,
        \\┌──────┐
        \\│  A   │
        \\└┬─────┘
        \\ │3   ▲
        \\ │    │1
        \\ │    │
        \\ │    │
        \\ │    │
        \\ │4   │2
        \\ ▼    ▼
        \\┌──────┐
        \\│  B   │
        \\└──────┘
    );
}

test "a fan-in's jog turns past the clearing, so the declared direction and the middle label stay" {
    try expectGrid(
        \\classDiagram
        \\    A .. C
        \\    B --> "many" C : owns many
    ,
        \\┌───┐    ┌───┐
        \\│ A │    │ B │
        \\└─┬─┘    └─┬─┘
        \\  ┊        │
        \\  ┊    owns many
        \\  ┊        │
        \\  ┊    ┌───┘
        \\  └╌╌┐ │
        \\     ┊ │many
        \\     ┊ ▼
        \\ ┌───┴─────┐
        \\ │    C    │
        \\ └─────────┘
    );
}

test "a fanned relation keeps room for the head, its base and the multiplicity" {
    try expectGrid(
        \\classDiagram
        \\    Customer "1" --> "*" Order
        \\    Order "1" *-- "1..*" Line
        \\    Customer <|-- Vip
    ,
        \\    ┌──────────┐
        \\    │ Customer │
        \\    └───┬──────┘
        \\        │1   △
        \\        │    │
        \\    ┌───┘    │
        \\    │        └──┐
        \\    │*          │
        \\    ▼           │
        \\┌───────┐    ┌──┴──┐
        \\│ Order │    │ Vip │
        \\└───────┘    └─────┘
        \\    ◆
        \\    │1
        \\    │
        \\    │
        \\    │
        \\    │
        \\    │1..*
        \\┌───┴──┐
        \\│ Line │
        \\└──────┘
    );
}

test "layout claims a slot for each end label of a relation inside one namespace, and none yet across a boundary" {
    const a = kit.arena();
    std.testing.log_level = .err;
    const source =
        \\classDiagram
        \\    namespace Shop {
        \\        class Customer
        \\        class Order
        \\    }
        \\    Customer "1" --> "*" Order
        \\    Order "*" --> "1" Product
    ;
    const g = try kit.classGraph(source);
    const settled = try select.settle(a, g, 80, .bridge);
    const slots = settled.chosen.cand.sketch.slots;
    try std.testing.expectEqual(@as(usize, 2), slots.len);
    for (slots) |s| try std.testing.expectEqual(@as(u32, 0), s.edge);
}

test "a route that ends at the tip still holds its end label under the tip, unreported" {
    const source =
        \\classDiagram
        \\    K0 <|-- K1
        \\    K1 --* K0
        \\    K1 <--> "e1" K0
        \\    K1 "x" --> K0
    ;
    try std.testing.expectEqualStrings("", try omissions(kit.arena(), source));
}

test "a drawing that leaves an end label out never beats one that draws them all, whatever its direction" {
    const source =
        \\classDiagram
        \\  direction RL
        \\  class K0 {
        \\    +RUN() VOID
        \\    +NAME
        \\    +RUN() VOID
        \\  }
        \\  class K2 {
        \\    +NAME
        \\  }
        \\  K1 <|-- K0
        \\  K0 o-- K1
        \\  K1 .. K0
        \\  K2 "a0..1" *-- "b0..1" K0 : HAS MANY
        \\  K0 *-- "c0..1" K3
        \\  K0 "d" -- "e" K3
    ;
    const out = try omissionsAt(kit.arena(), source, 60);
    try std.testing.expect(std.mem.indexOf(u8, out, "is not drawn") == null);
}

test "at a decorated end the label stands beside the decoration's base, touching the line" {
    const a = kit.arena();
    const source =
        \\classDiagram
        \\    Customer "1" --> "1..*" Order
    ;
    const lines = try kit.Grid.of((try render.render(a, source, .{ .max_width = 80 })).output);
    const head = lines.mark('▼') orelse return error.NoHead;
    try std.testing.expectEqual(@as(u21, '│'), lines.at(head.x, head.y - 1));
    try std.testing.expectEqual(@as(u21, '1'), lines.at(head.x + 1, head.y - 1));
    try std.testing.expectEqual(@as(u21, ' '), lines.at(head.x + 1, head.y));
    try std.testing.expectEqualStrings("", try omissions(a, source));
}

test "every decoration's base is its label's first host: triangle, diamonds and circle alike" {
    const a = kit.arena();
    const ops = [_][]const u8{ "<|--", "*--", "o--", "()--" };
    const marks = [_]u21{ '△', '◆', '◇', '○' };
    for (ops, marks) |op, mark| {
        const source = try std.fmt.allocPrint(a, "classDiagram\n    Customer \"1\" {s} \"*\" Order\n", .{op});
        const lines = try kit.Grid.of((try render.render(a, source, .{ .max_width = 80 })).output);
        const deco = lines.mark(mark) orelse return error.NoDecoration;
        try std.testing.expectEqual(@as(u21, '1'), lines.at(deco.x + 1, deco.y + 1));
        try std.testing.expectEqual(@as(u21, ' '), lines.at(deco.x + 1, deco.y));
        try std.testing.expectEqualStrings("", try omissions(a, source));
    }
}

test "below a horizontal decorated end the label starts under the base, not under the decoration" {
    const a = kit.arena();
    const source =
        \\classDiagram
        \\    direction LR
        \\    Customer "1" *--> "1..*" Order
    ;
    const lines = try kit.Grid.of((try render.render(a, source, .{ .max_width = 80 })).output);
    const diamond = lines.mark('◆') orelse return error.NoDiamond;
    try std.testing.expectEqual(@as(u21, ' '), lines.at(diamond.x, diamond.y + 1));
    try std.testing.expectEqual(@as(u21, '1'), lines.at(diamond.x + 1, diamond.y + 1));
    const head = lines.mark('▶') orelse return error.NoHead;
    try std.testing.expectEqual(@as(u21, ' '), lines.at(head.x, head.y + 1));
    try std.testing.expectEqual(@as(u21, '*'), lines.at(head.x - 1, head.y + 1));
    try std.testing.expectEqualStrings("", try omissions(a, source));
}

test "at an undecorated end the label starts at the first run cell past the port" {
    const a = kit.arena();
    const lines = try kit.Grid.of((try render.render(a, "classDiagram\n    Customer \"1\" --> \"*\" Order", .{ .max_width = 80 })).output);
    const port = lines.mark('┬') orelse return error.NoPort;
    try std.testing.expectEqual(@as(u21, '│'), lines.at(port.x, port.y + 1));
    try std.testing.expectEqual(@as(u21, '1'), lines.at(port.x + 1, port.y + 1));
}

test "a squeezed width never takes an end label: an end the column gaps cannot hold stands under its tip" {
    const a = kit.arena();
    const source = "classDiagram\n  direction LR\n  Alpha \"1\" --> \"*\" Beta\n  Beta \"1\" --> \"0..5\" Gamma\n  Gamma \"1..*\" --> \"1\" Delta\n";
    var under_tip: [2]u32 = .{ 0, 0 };
    for ([_]u32{ 58, 50 }, &under_tip) |w, *n| {
        const g = try kit.classGraph(source);
        const settled = try select.settle(a, g, w, .bridge);
        const s = settled.chosen.cand.sketch;
        try std.testing.expectEqual(.LR, s.direction);
        try std.testing.expectEqual(@as(usize, 6), s.slots.len);
        for (s.slots) |sl| n.* += @intFromBool(sl.place == .border);
        try std.testing.expectEqualStrings("", try omissionsAt(a, source, w));
    }
    try std.testing.expect(under_tip[0] >= 1 and under_tip[1] > under_tip[0]);
}

test "a vertical end run keeps its rows however short the width" {
    const a = kit.arena();
    const source = "classDiagram\n  Alpha \"1\" --> \"0..many\" Beta\n  Alpha \"1\" --> \"0..many\" Gamma\n  Alpha \"1\" --> \"0..many\" Delta\n";
    const g = try kit.classGraph(source);
    const settled = try select.settle(a, g, 30, .bridge);
    const s = settled.chosen.cand.sketch;
    try std.testing.expectEqual(.TD, s.direction);
    try std.testing.expectEqual(@as(usize, 6), s.slots.len);
    for (s.slots) |sl| try std.testing.expect(sl.place == .ordinary and sl.vertical());
}

test "a self relation the width would cut is still drawn" {
    const a = kit.arena();
    const source =
        \\classDiagram
        \\    class Node {
        \\        +String aVeryLongAttributeNameThatIsWideEnough
        \\    }
        \\    Node --> Node : next
        \\    Node --> A
    ;
    const g = try kit.classGraph(source);
    const settled = try select.settle(a, g, 50, .bridge);
    var loops: u32 = 0;
    for (settled.chosen.cand.sketch.edges) |e| loops += @intFromBool(e.from == e.to and e.polyline.len >= 2);
    try std.testing.expectEqual(@as(u32, 1), loops);
}

test "making room keeps a multiplicity whose end run grew too short: a drawing that omits its claim is not taken" {
    const a = kit.arena();
    const source = "classDiagram\n  class K5 {\n    +ID INT\n    +RUN() VOID\n  }\n  K4 --|> K1\n  K0 -- K2 : REFERS TO IT\n  K2 \"a\" .. \"bmany\" K1 : REFERS TO IT\n  K4 ..|> \"c\" K0\n  K4 \"d0..1\" --> \"e\" K0 : X\n  K1 .. K0\n  K5 ..> K1\n";
    const g = try kit.classGraph(source);
    const settled = try select.settle(a, g, 64, .bridge);
    try std.testing.expectEqual(@as(u32, 0), settled.chosen.cand.sketch.slots_omitted);
    try std.testing.expect(std.mem.indexOf(u8, try omissionsAt(a, source, 64), "d0..1") == null);
}
