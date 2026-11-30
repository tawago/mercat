const std = @import("std");
const render = @import("render.zig");
const parse = @import("parse.zig");
const graph = @import("graph.zig");
const check = @import("../check.zig");
const candidates = @import("../flowchart/candidates.zig");
const validate = @import("../flowchart/layout/validate.zig");
const sketch = @import("../flowchart/sketch.zig");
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

/// Draws `source` at `width`, checks the grid against `want` and reads it back as faithful; in the
/// chosen layout no port sits on a separator row and no two relations share a port.
fn expectDrawn(source: []const u8, width: u32, want: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    std.testing.log_level = .err;
    const g = try graph.build(a, &try parse.parse(a, source));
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
    const chosen = list[try candidates.choose(a, g, list, .bridge)].sketch;
    try std.testing.expectEqual(@as(u32, 0), validate.portsOnRules(chosen));
    try std.testing.expectEqual(@as(u32, 0), validate.counts(try validate.validate(a, chosen)).path_through_interior);
    var ports: std.ArrayList(sketch.Port) = .empty;
    for (chosen.edges) |e| for ([2]sketch.Port{ e.port_from, e.port_to }) |p| {
        for (ports.items) |q| try std.testing.expect(!(q.node == p.node and q.side == p.side and q.offset == p.offset));
        try ports.append(a, p);
    };
}

test "a namespace draws as a titled boundary its relations cross" {
    try expectDrawn(
        \\classDiagram
        \\    namespace Billing {
        \\        class Invoice
        \\        class Line
        \\    }
        \\    namespace Store {
        \\        class Repo
        \\        class Pool
        \\    }
        \\    Invoice --> Line
        \\    Repo ..> Invoice
        \\    Repo --> Pool
    , 80,
        \\ ┌─ Store ──────┐
        \\ │              │
        \\ │   ┌──────┐   │
        \\ │   │ Repo │   │
        \\ │   └───┬─┬┘   │
        \\ │       │ ┊    │
        \\ │       │ └╌╌┐ │
        \\ │       ▼    ┊ │
        \\ │   ┌──────┐ ┊ │
        \\ │   │ Pool │ ┊ │
        \\ │   └──────┘ ┊ │
        \\ │            ┊ │
        \\ └──────────────┘
        \\              ┊
        \\             ┌┘
        \\┌─ Billing ───────┐
        \\│            ┊    │
        \\│            ▼    │
        \\│   ┌─────────┐   │
        \\│   │ Invoice │   │
        \\│   └────┬────┘   │
        \\│        │        │
        \\│        ▼        │
        \\│    ┌──────┐     │
        \\│    │ Line │     │
        \\│    └──────┘     │
        \\│                 │
        \\└─────────────────┘
    );
}

test "a nested namespace draws inside its parent; an empty one is not drawn" {
    try expectDrawn(
        \\classDiagram
        \\    namespace App {
        \\        class Shell
        \\        namespace Domain {
        \\            class Order
        \\            class Item
        \\        }
        \\    }
        \\    Shell --> Order
        \\    Order *-- Item
        \\    Client ..> Shell
        \\    namespace Empty {
        \\    }
    , 80,
        \\       ┌────────┐
        \\       │ Client │
        \\       └───┬────┘
        \\           ┊
        \\           ┊
        \\┌─ App ─────────────────┐
        \\│          ┊            │
        \\│          ▼            │
        \\│       ┌───────┐       │
        \\│       │ Shell │       │
        \\│       └─────┬─┘       │
        \\│             │         │
        \\│             │         │
        \\│   ┌─ Domain ──────┐   │
        \\│   │         │     │   │
        \\│   │         ▼     │   │
        \\│   │   ┌───────┐   │   │
        \\│   │   │ Order │   │   │
        \\│   │   └───────┘   │   │
        \\│   │       ◆       │   │
        \\│   │       │       │   │
        \\│   │   ┌───┴──┐    │   │
        \\│   │   │ Item │    │   │
        \\│   │   └──────┘    │   │
        \\│   │               │   │
        \\│   └───────────────┘   │
        \\│                       │
        \\└───────────────────────┘
    );
}

test "relations leaving a class with compartments across its boundary keep off the separators and apart" {
    try expectDrawn(
        \\classDiagram
        \\    direction LR
        \\    namespace Core {
        \\        class Account {
        \\            +id int
        \\            +owner String
        \\            +open() void
        \\        }
        \\    }
        \\    Account --> Ledger
        \\    Account ..> Audit
    , 80,
        \\┌─ Core ────────────────┐
        \\│                       │
        \\│   ┌───────────────┐   │
        \\│   │    Account    │   │
        \\│   ├───────────────┤   │
        \\│   │ +id int       │   │    ┌────────┐
        \\│   │ +owner String ├───│───▶│ Ledger │
        \\│   ├───────────────┤   │    └────────┘
        \\│   │ +open() void  ├╌╌╌│╌┐  ┌───────┐
        \\│   └───────────────┘   │ └╌▶│ Audit │
        \\│                       │    └───────┘
        \\└───────────────────────┘
    );
}

test "two relations crossing one boundary from one face take ports of their own beside a diamond" {
    try expectDrawn(
        \\classDiagram
        \\    namespace Shop {
        \\        class Order
        \\        class Item
        \\    }
        \\    Order *-- Item
        \\    Order --> Customer
        \\    Order ..> Invoice
    , 80,
        \\     ┌─ Shop ────────┐
        \\     │               │
        \\     │   ┌───────┐   │
        \\     │   │ Order │   │
        \\     │   └┬─────┬┘   │
        \\     │    │  ◆  ┊    │
        \\     │ ┌──┘  │  └╌┐  │
        \\     │ │     │    ┊  │
        \\     │ │ ┌───┴──┐ ┊  │
        \\     │ │ │ Item │ ┊  │
        \\     │ │ └──────┘ ┊  │
        \\     │ │          ┊  │
        \\     └───────────────┘
        \\       │          ┊
        \\       ▼          ▼
        \\┌──────────┐    ┌─────────┐
        \\│ Customer │    │ Invoice │
        \\└──────────┘    └─────────┘
    );
}

test "a relation crossing into a namespace goes around the classes inside it and keeps its own head" {
    try expectDrawn(
        \\classDiagram
        \\    namespace Core {
        \\        class Order {
        \\            +int id
        \\            +total() Money
        \\        }
        \\        class Line
        \\    }
        \\    namespace Billing {
        \\        class Invoice
        \\        class Payment
        \\    }
        \\    Order *-- Line
        \\    Invoice --> Order
        \\    Payment --> Order
        \\    Payment ..> Invoice
        \\    Order -- Payment
    , 80,
        \\┌─ Core ─────────────────┐
        \\│                        │
        \\│   ┌────────────────┐   │
        \\│   │     Order      │   │
        \\│   ├────────────────┤   │
        \\│   │ +int id        │   │
        \\│   ├────────────────┤   │
        \\│   │ +total() Money │   │
        \\│   └──┬─────────────┘   │
        \\│      │     ◆    ▲ ▲    │
        \\│      │     │    │ │    │
        \\│      │     │    │ │    │
        \\│      │ ┌───┴──┐ │ │    │
        \\│      │ │ Line │ │ │    │
        \\│      │ └──────┘ │ │    │
        \\│      │          │ │    │
        \\└────────────────────────┘
        \\       │          │ │
        \\       │         ┌┘ │
        \\       │         │  │
        \\       │         │  │
        \\       └───────┐ │  │
        \\               │ │  │
        \\    ┌─ Billing ───────┐
        \\    │          │ │  │ │
        \\    │   ┌──────┴─┴┐ │ │
        \\    │   │ Payment │ │ │
        \\    │   └────┬────┘ │ │
        \\    │        ┊      │ │
        \\    │        ┊   ┌──┘ │
        \\    │        ▼   │    │
        \\    │   ┌────────┴┐   │
        \\    │   │ Invoice │   │
        \\    │   └─────────┘   │
        \\    │                 │
        \\    └─────────────────┘
    );
}

test "a link and an association between two classes across boundaries draw apart" {
    try expectDrawn(
        \\classDiagram
        \\    namespace Left {
        \\        class P {
        \\            +a
        \\            +m()
        \\        }
        \\    }
        \\    namespace Right {
        \\        class Q
        \\        class R
        \\    }
        \\    P --> Q
        \\    P --> R
        \\    Q ..> P
        \\    R -- P
    , 80,
        \\   ┌─ Left ────────┐
        \\   │               │
        \\   │   ┌───────┐   │
        \\   │   │   P   │   │
        \\   │   ├───────┤   │
        \\   │   │ +a    │   │
        \\   │   ├───────┤   │
        \\   │   │ +m()  │   │
        \\   │   └───┬┬─┬┘   │
        \\   │     ▲ ││ │    │
        \\   │     ┊ ││ │    │
        \\   └───────────────┘
        \\         ┊ ││ │
        \\         ┊ │└─│─┐
        \\         ┊ │  │ │
        \\         ┊ │  │ │
        \\         ┊ │  │ │
        \\         ┊ │  │ │
        \\┌─ Right ────────────┐
        \\│        ┊ │  │ │    │
        \\│      ┌╌┘ │  ▼ │    │
        \\│   ┌──┴┐  │ ┌──┴┐   │
        \\│   │ Q │◀─┘ │ R │   │
        \\│   └───┘    └───┘   │
        \\│                    │
        \\└────────────────────┘
    );
}

test "crossings from one class to several classes keep their upright runs apart" {
    try expectDrawn(
        \\classDiagram
        \\    namespace Left {
        \\        class P {
        \\            +a
        \\            +b
        \\            +c
        \\            +m()
        \\            +n()
        \\        }
        \\    }
        \\    namespace Right {
        \\        class Q
        \\        class R
        \\        class S
        \\    }
        \\    P --> Q
        \\    P --> R
        \\    P --> S
        \\    Q ..> P
        \\    R -- P
    , 80,
        \\      ┌─ Left ──────────┐
        \\      │                 │
        \\      │   ┌─────────┐   │
        \\      │   │    P    │   │
        \\      │   ├─────────┤   │
        \\      │   │ +a      │   │
        \\      │   │ +b      │   │
        \\      │   │ +c      │   │
        \\      │   ├─────────┤   │
        \\      │   │ +m()    │   │
        \\      │   │ +n()    │   │
        \\      │   └┬──┬─┬──┬┘   │
        \\      │    │ ▲│ │  │    │
        \\      │    │ ┊│ │  │    │
        \\      └─────────────────┘
        \\           │ ┊│ │  │
        \\           │ ┊│ │  │
        \\           │ ┊│ │  │
        \\           │ ┊│ │  │
        \\           │ ┊│ │  └───┐
        \\           │ ┊│ │      │
        \\┌─ Right ─────────────────────┐
        \\│          │ ┊│ │      │      │
        \\│      ┌╌╌╌│╌┘▼ │      ▼      │
        \\│   ┌──┴┐  │ ┌──┴┐    ┌───┐   │
        \\│   │ Q │◀─┘ │ R │    │ S │   │
        \\│   └───┘    └───┘    └───┘   │
        \\│                             │
        \\└─────────────────────────────┘
    );
}

test "a crossing turns clear of a frame title's name and of the ports it passes" {
    try expectDrawn(
        \\classDiagram
        \\    namespace Outer {
        \\        class A {
        \\            +x
        \\            +f()
        \\        }
        \\    }
        \\    namespace Shapes {
        \\        class Shape {
        \\            +area() double
        \\        }
        \\        class Circle {
        \\            +r
        \\        }
        \\        class Square {
        \\            +s
        \\        }
        \\    }
        \\    class Tri {
        \\        +h
        \\    }
        \\    Shape <|-- Circle
        \\    Shape <|-- Square
        \\    Shape <|-- Tri
        \\    A --> Shape : uses
        \\    A --> Circle
        \\    A --> Square
        \\    note for A "the A"
    , 80,
        \\        ┌─ Outer ───────┐
        \\        │               │
        \\        │   ┌───────┐   │
        \\        │   │   A   │   │
        \\        │   ├───────┤   │
        \\        │   │ +x    │   │
        \\        │   ├───────┤   │
        \\        │   │ +f()  │   │
        \\        │   └┬──┬─┬┬┘   │
        \\        │    │  ┊ │└────│─┐
        \\        │ ┌──┘  ┊ │     │ │
        \\        │ │     ┊ └───┐ │ │
        \\        │ │ ╭───┴───╮ │ │ │
        \\        │ │ │ the A │ │ │ │
        \\        │ │ ╰───────╯ │ │ │
        \\        │ │           │ │ │
        \\        └───────────────┘ │
        \\          │           │   │
        \\          │           │   │
        \\┌─ Shapes ─────────────────────┐
        \\│         │           │   │    │
        \\│         │          uses │    │
        \\│    ┌────┘           │   │    │
        \\│    │                ▼   │    │
        \\│    │ ┌────────────────┐ │    │
        \\│    │ │     Shape      │ │    │
        \\│    │ ├────────────────┤ │    │
        \\│    │ │                │ │    │
        \\│    │ ├────────────────┤ │    │
        \\│    │ │ +area() double │ │    │
        \\│    │ └────────────────┘ │    │
        \\│    │         △△         │    │
        \\│    │         ││         │    │
        \\│    │   ┌──────┴──────┐  │    │
        \\│    ▼   │     │       │  ▼    │
        \\│   ┌────┴───┐ │  ┌────┴───┐   │
        \\│   │ Circle │ │  │ Square │   │
        \\│   ├────────┤ │  ├────────┤   │
        \\│   │ +r     │ │  │ +s     │   │
        \\│   ├────────┤ │  ├────────┤   │
        \\│   │        │ │  │        │   │
        \\│   └────────┘ │  └────────┘   │
        \\│              │               │
        \\└──────────────────────────────┘
        \\               │
        \\               │
        \\             ┌─┴───┐
        \\             │ Tri │
        \\             ├─────┤
        \\             │ +h  │
        \\             ├─────┤
        \\             │     │
        \\             └─────┘
    );
}

test "relations between two namespaces keep the declared left-right direction, each on a port of its own" {
    try expectDrawn(
        \\classDiagram
        \\    direction LR
        \\    namespace Left {
        \\        class P {
        \\            +a
        \\            +b
        \\            +c
        \\            +m()
        \\            +n()
        \\        }
        \\    }
        \\    namespace Right {
        \\        class Q
        \\        class R
        \\        class S
        \\    }
        \\    P --> Q
        \\    P --> R
        \\    P --> S
        \\    Q ..> P
        \\    R -- P
    , 80,
        \\┌─ Left ────────┐      ┌─ Right ────┐
        \\│               │      │            │
        \\│   ┌──────┐    │      │    ┌───┐   │
        \\│   │  P   ├────│──────│───▶│ Q │   │
        \\│   ├──────┤    │      │    │   │   │
        \\│   │ +a   │◀╌╌╌│╌╌╌╌╌╌│╌╌╌╌┤   │   │
        \\│   │ +b   │    │      │    └───┘   │
        \\│   │ +c   ├────│──────│─┐  ┌───┐   │
        \\│   ├──────┤    │      │ └─▶│ R │   │
        \\│   │ +m() │    │      │    │   │   │
        \\│   │ +n() ├────│──────│────┤   │   │
        \\│   │      │    │      │    └───┘   │
        \\│   │      │    │      │    ┌───┐   │
        \\│   │      ├────│──────│───▶│ S │   │
        \\│   └──────┘    │      │    └───┘   │
        \\│               │      │            │
        \\└───────────────┘      └────────────┘
    );
}

test "dependencies into one class across a frame keep the declared direction and a port each" {
    try expectDrawn(
        \\classDiagram
        \\    direction LR
        \\    namespace Core {
        \\        class Engine
        \\    }
        \\    A ..> Engine
        \\    B ..> Engine
        \\    C ..> Engine
    , 80,
        \\         ┌─ Core ──────────┐
        \\┌───┐    │                 │
        \\│ A ├╌╌┐ │    ┌────────┐   │
        \\└───┘  └╌│╌╌╌▶│ Engine │   │
        \\┌───┐    │    │        │   │
        \\│ B ├╌╌╌╌│╌╌╌▶│        │   │
        \\└───┘    │    │        │   │
        \\┌───┐  ┌╌│╌╌╌▶│        │   │
        \\│ C ├╌╌┘ │    └────────┘   │
        \\└───┘    │                 │
        \\         └─────────────────┘
    );
}

test "labelled relations into one class across a frame each keep their line and their label" {
    try expectDrawn(
        \\classDiagram
        \\    direction LR
        \\    namespace Core {
        \\        class Engine
        \\    }
        \\    A --> Engine : uses
        \\    B --> Engine : owns
        \\    C --> Engine
    , 80,
        \\         ┌─ Core ───────────────┐
        \\┌───┐    │                      │
        \\│ A ├──┐ │         ┌────────┐   │
        \\└───┘  └─│───uses─▶│ Engine │   │
        \\┌───┐    │         │        │   │
        \\│ B ├────│───owns─▶│        │   │
        \\└───┘    │         │        │   │
        \\┌───┐  ┌─│────────▶│        │   │
        \\│ C ├──┘ │         └────────┘   │
        \\└───┘    │                      │
        \\         └──────────────────────┘
    );
}

test "relations out of one class with compartments across a frame take a port each, in the order of their targets" {
    try expectDrawn(
        \\classDiagram
        \\    direction LR
        \\    namespace Core {
        \\        class Engine {
        \\            +rpm int
        \\        }
        \\    }
        \\    Engine --> A
        \\    Engine --> B
        \\    Engine --> C
        \\    Engine --> D
    , 80,
        \\┌─ Core ───────────┐
        \\│                  │
        \\│   ┌──────────┐   │
        \\│   │  Engine  │   │
        \\│   ├──────────┤   │
        \\│   │ +rpm int │   │
        \\│   ├──────────┤   │    ┌───┐
        \\│   │          ├───│───▶│ A │
        \\│   │          │   │    └───┘
        \\│   │          │   │    ┌───┐
        \\│   │          ├───│───▶│ B │
        \\│   │          ├───│─┐  └───┘
        \\│   └─────────┬┘   │ │  ┌───┐
        \\│             │    │ └─▶│ C │
        \\└──────────────────┘    └───┘
        \\              │         ┌───┐
        \\              └────────▶│ D │
        \\                        └───┘
    );
}

test "dependencies from one namespace into another never share a trunk" {
    try expectDrawn(
        \\classDiagram
        \\    direction LR
        \\    namespace Core {
        \\        class P
        \\    }
        \\    namespace Ext {
        \\        class Q
        \\        class R
        \\    }
        \\    P ..> Q
        \\    P ..> R
    , 80,
        \\                 ┌─ Ext ──────┐
        \\┌─ Core ────┐    │            │
        \\│           │    │    ┌───┐   │
        \\│   ┌───┐   │    │ ┌╌▶│ Q │   │
        \\│   │ P ├╌╌╌│╌╌╌╌│╌┘  └───┘   │
        \\│   │   │   │    │    ┌───┐   │
        \\│   │   ├╌╌╌│╌╌╌╌│╌╌╌▶│ R │   │
        \\│   └───┘   │    │    └───┘   │
        \\│           │    │            │
        \\└───────────┘    └────────────┘
    );
}

test "a relation into a namespace goes round the class in its way" {
    try expectDrawn(
        \\classDiagram
        \\    namespace Core {
        \\        class Engine
        \\        class Part
        \\    }
        \\    Engine --> Part
        \\    Car --> Part
    , 80,
        \\      ┌─────┐
        \\      │ Car │
        \\      └────┬┘
        \\           └───┐
        \\               │
        \\┌─ Core ─────────┐
        \\│              │ │
        \\│   ┌────────┐ │ │
        \\│   │ Engine │ │ │
        \\│   └────┬───┘ │ │
        \\│        │     │ │
        \\│        ▼     │ │
        \\│    ┌──────┐  │ │
        \\│    │ Part │◀─┘ │
        \\│    └──────┘    │
        \\│                │
        \\└────────────────┘
    );
}

test "a relation crossing two frames goes round a class and keeps its head on its own run" {
    try expectDrawn(
        \\classDiagram
        \\    namespace Core {
        \\        class P
        \\    }
        \\    namespace Ext {
        \\        class Q
        \\        class R
        \\    }
        \\    P --> Q
        \\    P --> R
        \\    Q <|-- R
    , 80,
        \\┌─ Core ────┐
        \\│           │
        \\│   ┌───┐   │
        \\│   │ P ├─┐ │
        \\│   └──┬┘ │ │
        \\│      │  │ │
        \\└───────────┘
        \\       │  │
        \\       │  │
        \\┌─ Ext ─────┐
        \\│      │  │ │
        \\│      ▼  │ │
        \\│   ┌───┐ │ │
        \\│   │ Q │ │ │
        \\│   └───┘ │ │
        \\│     △   │ │
        \\│     │   │ │
        \\│   ┌─┴─┐ └┐│
        \\│   │ R │◀─┘│
        \\│   └───┘   │
        \\│           │
        \\└───────────┘
    );
}

test "a dependency and an association to one class across frames draw apart" {
    try expectDrawn(
        \\classDiagram
        \\    direction LR
        \\    namespace Core {
        \\        class P {
        \\            +a
        \\            +m()
        \\        }
        \\    }
        \\    namespace Ext {
        \\        class Q {
        \\            +x
        \\            +y()
        \\        }
        \\        class R {
        \\            +z
        \\        }
        \\        class S
        \\    }
        \\    P --> Q
        \\    P --> R
        \\    P --> S
        \\    P ..> R
    , 80,
        \\                    ┌─ Ext ─────────┐
        \\                    │               │
        \\                    │    ┌──────┐   │
        \\┌─ Core ───────┐    │    │  Q   │   │
        \\│              │    │    ├──────┤   │
        \\│   ┌──────┐   │    │    │ +x   │   │
        \\│   │  P   │   │    │    ├──────┤   │
        \\│   ├──────┤   │    │ ┌─▶│ +y() │   │
        \\│   │ +a   ├───│────│─┘  └──────┘   │
        \\│   ├──────┤   │    │    ┌────┐     │
        \\│   │ +m() ├───│────│───▶│ R  │     │
        \\│   │      │   │    │    ├────┤     │
        \\│   │      ├╌╌╌│╌╌╌╌│╌╌╌▶│ +z │     │
        \\│   │      │   │    │    ├────┤     │
        \\│   │      ├───│────│─┐  │    │     │
        \\│   └──────┘   │    │ │  └────┘     │
        \\│              │    │ │  ┌───┐      │
        \\└──────────────┘    │ └─▶│ S │      │
        \\                    │    └───┘      │
        \\                    │               │
        \\                    └───────────────┘
    );
}

test "multiplicities on a relation that leaves a namespace keep a row clear of the frame" {
    try expectDrawn(
        \\classDiagram
        \\    namespace Shop {
        \\        class Customer
        \\        class Order
        \\    }
        \\    namespace Stock {
        \\        class Product
        \\    }
        \\    Customer "1" --> "*" Order
        \\    Order "*" --> "1" Product
    , 80,
        \\┌─ Shop ───────────┐
        \\│                  │
        \\│   ┌──────────┐   │
        \\│   │ Customer │   │
        \\│   └─────┬────┘   │
        \\│         │ 1      │
        \\│         │        │
        \\│         │        │
        \\│         │        │
        \\│         │ *      │
        \\│         │        │
        \\│         ▼        │
        \\│     ┌───────┐    │
        \\│     │ Order │    │
        \\│     └───┬───┘    │
        \\│         │ *      │
        \\│         │        │
        \\└──────────────────┘
        \\          │
        \\          │
        \\ ┌─ Stock ─────────┐
        \\ │        │        │
        \\ │        │ 1      │
        \\ │        │        │
        \\ │        ▼        │
        \\ │   ┌─────────┐   │
        \\ │   │ Product │   │
        \\ │   └─────────┘   │
        \\ │                 │
        \\ └─────────────────┘
    );
}

test "multiplicities are drawn when a namespace stands among classes declared before it" {
    try expectDrawn(
        \\classDiagram
        \\    class Z
        \\    class Y
        \\    namespace Shop {
        \\        class Customer
        \\        class Order
        \\    }
        \\    Customer "1" --> "*" Order
        \\    Y "7" --> "8" Z
        \\    Order "3" --> "4" Y
    , 80,
        \\┌─ Shop ───────────┐
        \\│                  │
        \\│   ┌──────────┐   │
        \\│   │ Customer │   │
        \\│   └─────┬────┘   │
        \\│         │ 1      │
        \\│         │        │
        \\│         │        │
        \\│         │        │
        \\│         │ *      │
        \\│         │        │
        \\│         ▼        │
        \\│     ┌───────┐    │
        \\│     │ Order │    │
        \\│     └┬──────┘    │
        \\│      │ 3         │
        \\│      │           │
        \\└──────────────────┘
        \\       │
        \\    ┌──┘
        \\    │   ┌───┐
        \\    └──▶│ Y │
        \\     4  └─┬─┘
        \\          │ 7
        \\          │
        \\          │
        \\          │
        \\          │ 8
        \\          │
        \\          ▼
        \\        ┌───┐
        \\        │ Z │
        \\        └───┘
    );
}

test "multiplicities at one class on relations across frames each stand under their own line" {
    try expectDrawn(
        \\classDiagram
        \\    direction RL
        \\    namespace Core {
        \\        class P
        \\    }
        \\    namespace Ext {
        \\        class Q
        \\        class R
        \\    }
        \\    P "1" --> Q
        \\    P "1" --> R
    , 80,
        \\┌─ Ext ──────┐    ┌─ Core ────┐
        \\│            │    │           │
        \\│   ┌───┐    │    │   ┌───┐   │
        \\│   │ Q │◀───│────│───┤ P │   │
        \\│   └───┘    │    │  1│   │   │
        \\│   ┌───┐    │    │   │   │   │
        \\│   │ R │◀───│────│───┤   │   │
        \\│   └───┘    │    │  1│   │   │
        \\│            │    │   └───┘   │
        \\└────────────┘    │           │
        \\                  └───────────┘
    );
}

test "moving a relation in the source moves nothing in a drawing whose relations cross a namespace" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    std.testing.log_level = .err;
    const Pair = struct { first: []const u8, second: []const u8 };
    const pairs = [_]Pair{
        .{
            .first = "classDiagram\nnamespace N {\n  class A\n  class B\n}\nA <|-- B\nX \"manymanymany\" --> \"n\" Y\nX --> A\nX --> Z\n",
            .second = "classDiagram\nnamespace N {\n  class A\n  class B\n}\nX \"manymanymany\" --> \"n\" Y\nX --> A\nX --> Z\nA <|-- B\n",
        },
        .{
            .first = "classDiagram\nnamespace N {\n  class A\n  class B\n}\nA <|-- B\nX \"qqqqqqqqqq\" --> \"1\" A\nX --> Z\n",
            .second = "classDiagram\nnamespace N {\n  class A\n  class B\n}\nX \"qqqqqqqqqq\" --> \"1\" A\nX --> Z\nA <|-- B\n",
        },
    };
    for (pairs) |p| for ([_]u32{ 60, 90, 120 }) |w| {
        const first = try render.render(a, p.first, .{ .max_width = w });
        const second = try render.render(a, p.second, .{ .max_width = w });
        try std.testing.expectEqualStrings(first.output, second.output);
    };
}
