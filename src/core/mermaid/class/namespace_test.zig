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
        \\ │   └───┬┬─┘   │
        \\ │       │└╌╌╌┐ │
        \\ │       │    ┊ │
        \\ │       ▼    ┊ │
        \\ │   ┌──────┐ ┊ │
        \\ │   │ Pool │ ┊ │
        \\ │   └──────┘ ┊ │
        \\ │            ┊ │
        \\ └──────────────┘
        \\              ┊
        \\         ┌╌╌╌╌┘
        \\┌─ Billing ───────┐
        \\│        ┊        │
        \\│        ▼        │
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
        \\       └────┬───┘
        \\            ┊
        \\            ┊
        \\┌─ App ─────────────────┐
        \\│           ┊           │
        \\│           ▼           │
        \\│       ┌───────┐       │
        \\│       │ Shell │       │
        \\│       └───┬───┘       │
        \\│           │           │
        \\│           │           │
        \\│   ┌─ Domain ──────┐   │
        \\│   │       │       │   │
        \\│   │       ▼       │   │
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
        \\│   │ +open() void  ├╌╌╌│╌╌┐ ┌───────┐
        \\│   └───────────────┘   │  └▶│ Audit │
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
        \\     │   └──┬─┬──┘   │
        \\     │ ┌────┘◆└╌╌╌╌╌╌│┐
        \\     │ │     │       │┊
        \\     │ │     │       │┊
        \\     │ │ ┌───┴──┐    │┊
        \\     │ │ │ Item │    │┊
        \\     │ │ └──────┘    │┊
        \\     │┌┘             │┊
        \\     └───────────────┘┊
        \\      │              ┌┘
        \\      ▼              ▼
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
        \\│                        │
        \\│   ┌────────────────┐   │
        \\│   │     Order      │   │
        \\│   ├────────────────┤   │
        \\│   │ +int id        │   │
        \\│   ├────────────────┤   │
        \\│   │ +total() Money │   │
        \\│   └──────────┬─────┘   │
        \\│           ▲◆▲└──┐      │
        \\│           │││   │      │
        \\│     ┌─────┘│└─────┐    │
        \\│     │  ┌───┴──┐ │ │    │
        \\│     │  │ Line │ │ │    │
        \\│     │  └──────┘ │ │    │
        \\│     │           │ │    │
        \\└────────────────────────┘
        \\      │           │ │
        \\      │           │ │
        \\      │           │ │
        \\      │       ┌───┘ │
        \\    ┌─ Billing ───────┐
        \\    │ └──────┐│     │ │
        \\    │   ┌────┴┴───┐ │ │
        \\    │   │ Payment │ │ │
        \\    │   └────┬────┘ │ │
        \\    │        ┊      │ │
        \\    │        ┊      │ │
        \\    │        ▼ ┌────┘ │
        \\    │   ┌──────┴──┐   │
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
        \\   ┌─ Left ───────┐
        \\   │              │
        \\   │              │
        \\   │   ┌──────┐   │
        \\   │   │  P   │   │
        \\   │   ├──────┤   │
        \\   │   │ +a   │   │
        \\   │   ├──────┤   │
        \\   │   │ +m() │   │
        \\   │   └──┬─┬┬┘   │
        \\   │  ┌───┘▲││    │
        \\   └──────────────┘
        \\      │┌╌╌╌┘││
        \\      │┊    ││
        \\      │┊    │└─┐
        \\      │┊    └─┐│
        \\┌─ Right ────────────┐
        \\│     │┊      ││     │
        \\│     ▼┊      │▼     │
        \\│   ┌──┴┐    ┌┴──┐   │
        \\│   │ Q │    │ R │   │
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
        \\       ┌─ Left ───────┐
        \\       │              │
        \\       │              │
        \\       │   ┌──────┐   │
        \\       │   │  P   │   │
        \\       │   ├──────┤   │
        \\       │   │ +a   │   │
        \\       │   │ +b   │   │
        \\       │   │ +c   │   │
        \\       │   ├──────┤   │
        \\       │   │ +m() │   │
        \\       │   │ +n() │   │
        \\       │   └─┬─┬┬┬┘   │
        \\       │     │▲│││    │
        \\       └──────────────┘
        \\      ┌──────┘┊│││
        \\      │       ┊│││
        \\      │       ┊│││
        \\      │┌╌╌╌╌╌╌┘││└──────┐
        \\┌─ Right ─────────────────────┐
        \\│     │┊       ││       │     │
        \\│     ▼┊       ▼│       ▼     │
        \\│   ┌──┴┐    ┌──┴┐    ┌───┐   │
        \\│   │ Q │    │ R │    │ S │   │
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
        \\        │   ┌──────┐    │
        \\        │   │  A   │    │
        \\        │   ├──────┤    │
        \\        │   │ +x   │    │
        \\        │   ├──────┤    │
        \\        │   │ +f() │    │
        \\        │   └─┬┬┬┬─┘    │
        \\  ┌─────│─────┘│┊└──────│─┐
        \\  │     │      │┊       │ │
        \\  │     │ ┌────┘┊       │ │
        \\  │     │ │ ╭───┴───╮   │ │
        \\  │     │ │ │ the A │   │ │
        \\  │     │ │ ╰───────╯   │ │
        \\  │     │ │             │ │
        \\  │     └───────────────┘ │
        \\  │       │               │
        \\  │       └─────┐         │
        \\┌─ Shapes ─────────────────────┐
        \\│ │             │         │    │
        \\│ │            uses       │    │
        \\│ │             │         │    │
        \\│ │             ▼         │    │
        \\│ │    ┌────────────────┐ │    │
        \\│ │    │     Shape      │ │    │
        \\│ │    ├────────────────┤ │    │
        \\│ │    │                │ │    │
        \\│ │    ├────────────────┤ │    │
        \\│ │    │ +area() double │ │    │
        \\│ │    └────────────────┘ │    │
        \\│ └───────┐    △△△    ┌───┘    │
        \\│        ┌─────┘│└─────┐       │
        \\│        ││     │     ││       │
        \\│        │▼     │     ▼│       │
        \\│   ┌────┴───┐  │ ┌────┴───┐   │
        \\│   │ Circle │  │ │ Square │   │
        \\│   ├────────┤  │ ├────────┤   │
        \\│   │ +r     │  │ │ +s     │   │
        \\│   ├────────┤  │ ├────────┤   │
        \\│   │        │  │ │        │   │
        \\│   └────────┘  │ └────────┘   │
        \\│               │              │
        \\└──────────────────────────────┘
        \\                │
        \\                │
        \\             ┌──┴──┐
        \\             │ Tri │
        \\             ├─────┤
        \\             │ +h  │
        \\             ├─────┤
        \\             │     │
        \\             └─────┘
    );
}

test "a namespace keeps its inner gap when the declared direction turns" {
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
        \\     ┌─ Left ───────┐
        \\     │              │
        \\     │              │
        \\     │   ┌──────┐   │
        \\     │   │  P   │   │
        \\     │   ├──────┤   │
        \\     │   │ +a   │   │
        \\     │   │ +b   │   │
        \\     │   │ +c   │   │
        \\     │   ├──────┤   │
        \\     │   │ +m() │   │
        \\     │   │ +n() │   │
        \\     │   └─┬─┬┬┬┘   │
        \\     │     │▲│││    │
        \\     └──────────────┘
        \\      ┌────┘┊│││
        \\      │     ┊│││
        \\      │     ┊│││
        \\      │┌╌╌╌╌┘││└────┐
        \\┌─ Right ─────────────────┐
        \\│     │┊     ││     │     │
        \\│     ▼┊     ▼│     ▼     │
        \\│   ┌──┴┐  ┌──┴┐  ┌───┐   │
        \\│   │ Q │  │ R │  │ S │   │
        \\│   └───┘  └───┘  └───┘   │
        \\│                         │
        \\└─────────────────────────┘
    );
}
