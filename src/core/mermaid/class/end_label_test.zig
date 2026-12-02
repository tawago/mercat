const std = @import("std");
const render = @import("render.zig");
const parse = @import("parse.zig");
const graph = @import("graph.zig");
const entry = @import("../flowchart/entry.zig");
const select = @import("../flowchart/select.zig");

fn expectGrid(source: []const u8, want: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const result = try render.render(arena.allocator(), source, .{ .max_width = 80 });
    try std.testing.expect(!result.is_fallback);
    try std.testing.expectEqualStrings(want, std.mem.trimEnd(u8, result.output, "\n"));
}

fn omissions(a: std.mem.Allocator, source: []const u8) ![]const u8 {
    const d = try parse.parse(a, source);
    const g = try graph.build(a, &d);
    const settled = try select.settle(a, g, 80, .bridge);
    var out: std.Io.Writer.Allocating = .init(a);
    try entry.writeOmissions(&out.writer, settled.graph, settled.chosen.cand.sketch, settled.chosen.report.label_plan);
    return out.written();
}

test "a multiplicity stands right of a vertical end run, past the head and its base" {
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
        \\      │
        \\    places
        \\      │
        \\      │*
        \\      │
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
        \\┌──────────┐              ┌───────┐
        \\│ Customer ├────places───▶│ Order │
        \\└──────────┘1          *  └───────┘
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

test "end labels are reported only when omitted" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectEqualStrings("", try omissions(a, "classDiagram\n    Customer \"1\" --> \"*\" Order : places\n"));
    try std.testing.expectEqualStrings(
        "mermaid: end label \"1\" at Node on edge 0 (Node -> Node) has no faithful place and is not drawn\n" ++
            "mermaid: end label \"*\" at Node on edge 0 (Node -> Node) has no faithful place and is not drawn\n",
        try omissions(a, "classDiagram\n    Node \"1\" --> \"*\" Node : next\n"),
    );
}

test "two relations between one pair keep their multiplicities clear of each other's line" {
    try expectGrid(
        \\classDiagram
        \\    direction LR
        \\    A "3" --> "4" B
        \\    A "1" <--> "2" B
    ,
        \\┌───┐         ┌───┐
        \\│ A ├────────▶│ B │
        \\│   │3     4  │   │
        \\│   │         │   │
        \\│   │◀───────▶│   │
        \\└───┘  1   2  └───┘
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
        \\│     │    │       ┌───┐
        \\│     ├──┐ └──────▶│ A │
        \\│     │b │      *  └───┘
        \\│     │  │         ┌───┐
        \\│     ├┐ └────────▶│ B │
        \\└─────┘│     0..1  └───┘
        \\       │           ┌───┐
        \\       ├──────────▶│ C │
        \\       │           └───┘
        \\       │           ┌───┐
        \\       └──────────▶│ D │
        \\                   └───┘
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
        \\                                       ┌────────┐
        \\                                       │        │
        \\                                       │        ▼
        \\┌───┐            ┌───┐         ┌───────┴───────────┐
        \\│ D ├───link───┐ │ B │◀────────┤         A         │
        \\│   │n         │ │   │  4     3│                   │
        \\│   │          │ │   │         │                   │
        \\│   ├╌┐        │ │   │◀───────▶│                   │
        \\└───┘ ┊        │ └─┬─┘  2   1  └───────────────────┘
        \\      ┊        │   ┊x             ▲
        \\      ┊        │   └╌╌╌╌╌╌╌╌╌╌╌╌╌╌┘
        \\      ┊        │
        \\      ┊        │
        \\      ┊        │ ┌───┐         ┌───┐
        \\      ┊        └─┤ C ├╌╌┐   ┌╌▷│ I │
        \\      ┊         1└───┘  ┊   ┊  │   │
        \\      ┊                 └╌╌╌╌╌▷│   │
        \\      ┊                     ┊  └───┘
        \\      ┊                     ┊
        \\      ┊                     ┊
        \\      └╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌┘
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
        \\ │    │
        \\ │    │1
        \\ │    │
        \\ │    │
        \\ │    │
        \\ │4   │2
        \\ │    │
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
        \\  ┊    │
        \\  └╌╌┐ │many
        \\     ┊ │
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
        \\    │        │
        \\    │*       └──┐
        \\    │           │
        \\    ▼           │
        \\┌───────┐    ┌──┴──┐
        \\│ Order │    │ Vip │
        \\└───────┘    └─────┘
        \\    ◆
        \\    │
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
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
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
    const g = try graph.build(a, &try parse.parse(a, source));
    const settled = try select.settle(a, g, 80, .bridge);
    const slots = settled.chosen.cand.sketch.slots;
    try std.testing.expectEqual(@as(usize, 2), slots.len);
    for (slots) |s| try std.testing.expectEqual(@as(u32, 0), s.edge);
}
