const std = @import("std");
const parse = @import("parse.zig");
const graph = @import("graph.zig");
const check = @import("../check.zig");
const candidates = @import("../flowchart/candidates.zig");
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

/// Draws `source` in `direction` at `width` and checks the chosen layout's ink: no decoration's base is
/// crossed or fed from the side, no stroke is lost under a box, and an unclipped grid reads back as declared.
fn expectHonestInk(source: []const u8, direction: sem_graph.Direction, width: u32) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    std.testing.log_level = .err;
    var g = try graph.build(a, &try parse.parse(a, source));
    g.direction = direction;
    const list = try candidates.list(a, g, width);
    const i = try candidates.choose(a, g, list, .bridge);
    const counts = (try candidates.evaluate(a, g, list, i, .bridge)).counts;
    try std.testing.expectEqual(@as(u32, 0), counts.arrow_base);
    try std.testing.expectEqual(@as(u32, 0), counts.crossed_base);
    try std.testing.expectEqual(@as(u32, 0), counts.edge_cells_lost);
    try std.testing.expectEqual(@as(u32, 0), counts.foreign_junction);

    const drawn = try candidates.draw(a, list[i], .bridge);
    if (drawn.true_width > drawn.budget_width) return;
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
    const j = try check.judge(a, .{ .labels = labels, .edges = edges }, drawn.text);
    try std.testing.expectEqual(check.Verdict.faithful, j.verdict);
}

test "diamonds side by side keep their base cells off every crossing" {
    const source =
        \\classDiagram
        \\    Car *-- Engine
        \\    Car *-- Wheel
        \\    Car o-- Driver
        \\    Car o-- Seat
        \\    Wheel *-- Tire
    ;
    for ([_]sem_graph.Direction{ .TD, .BT }) |d| for ([_]u32{ 30, 33, 40, 80 }) |w| try expectHonestInk(source, d, w);
}

test "a run under a crowded parent never crosses a sibling's diamond base" {
    const source =
        \\classDiagram
        \\    Vehicle <|-- Car
        \\    Vehicle <|-- Truck
        \\    Vehicle <|-- Motorcycle
        \\    Vehicle <|-- Bus
        \\    Vehicle <|-- Bicycle
        \\    Vehicle <|-- Scooter
        \\    Car *-- Engine
        \\    Truck *-- Engine
        \\    Bus *-- Engine
        \\    Motorcycle *-- Engine
        \\    Vehicle o-- Owner
    ;
    for ([_]sem_graph.Direction{ .TD, .BT, .LR }) |d| for ([_]u32{ 30, 40, 60, 120 }) |w| try expectHonestInk(source, d, w);
}

test "a relation never runs down another class's border" {
    const source =
        \\classDiagram
        \\    direction TB
        \\    %% a comment line
        \\
        \\    %% class forms: body, bare, label, backtick name, one-line feature, generics
        \\    class Account {
        \\        <<abstract>>
        \\        +String owner
        \\        -balance : BigDecimal
        \\        #List~Txn~ history
        \\        ~int internalId
        \\        +String bankCode$
        \\        +deposit(amount) bool
        \\        +withdraw(BigDecimal amount, String memo) bool
        \\        +total() Money
        \\        +audit()$ void
        \\        +interest()* BigDecimal
        \\        +rates() List~List~int~~
        \\    }
        \\    class Savings
        \\    class Checking["Checking account"]
        \\    class `Legacy Account!`
        \\    Savings : +double rate
        \\    Savings : +accrue() void
        \\    class Box~T~ {
        \\        -T value
        \\        +get() T
        \\    }
        \\
        \\    %% annotations: in body and on their own line
        \\    class Store {
        \\        <<interface>>
        \\        +find(id) Account
        \\    }
        \\    class Status {
        \\        <<enumeration>>
        \\        OPEN
        \\        FROZEN
        \\        CLOSED
        \\    }
        \\    class Ledger
        \\    <<service>> Ledger
        \\
        \\    %% every relation kind, reversed forms, two-way forms, lollipops
        \\    Account <|-- Savings : inheritance
        \\    Account <|-- Checking
        \\    Account <|-- `Legacy Account!`
        \\    Store <|.. SqlStore : realization
        \\    Account *-- Status : composition
        \\    Ledger o-- Account : aggregation
        \\    Ledger --> Store : association
        \\    Ledger ..> Box~T~ : dependency
        \\    Checking -- Card : link
        \\    Card .. Pin : dashed link
        \\    Txn --|> Entry : reversed inheritance
        \\    Txn --* Ledger : reversed composition
        \\    Customer <--> Account : two-way
        \\    Entry <|--|> Journal : two-way inheritance
        \\    Report *--* Section : two-way composition
        \\    Exporter --() Pdf
        \\    Csv ()-- Exporter
        \\
        \\    %% multiplicity on one end, both ends, and a label
        \\    Customer "1" --> "*" Card : holds
        \\    Ledger "1" o-- "0..1" Auditor
        \\    Journal "1..*" --> "n" Txn
        \\
        \\    %% namespace grouping
        \\    namespace Persistence {
        \\        class SqlStore
        \\        class Migration
        \\    }
        \\
        \\    %% notes: diagram-wide and attached, with a line break
        \\    note "All money in minor units"
        \\    note for Txn "Immutable once posted\nreversal is a new Txn"
        \\
        \\    %% styling (a text renderer may ignore or colour these)
        \\    classDef hot fill:#f96,stroke:#333
        \\    class Auditor:::hot
        \\    cssClass "Pin,Csv" hot
        \\    style Report fill:#bbf
        \\
        \\    %% interaction (no meaning in a terminal)
        \\    click Ledger href "https://example.com" "Open ledger docs"
    ;
    for ([_]sem_graph.Direction{ .TD, .BT }) |d| for ([_]u32{ 60, 90, 120 }) |w| try expectHonestInk(source, d, w);
}

test "the trees of a wide hierarchy never meet each other's ink" {
    const source =
        \\classDiagram
        \\    Machine <|-- Van
        \\    Machine <|-- Lorry
        \\    Machine <|-- Locomotive
        \\    Machine <|-- Cab
        \\    Machine <|-- Rowboat
        \\    Machine <|-- Skiboat
        \\    Van *-- Boiler
        \\    Lorry *-- Boiler
        \\    Cab *-- Boiler
        \\    Locomotive *-- Boiler
        \\    Machine o-- Pilot
    ;
    for ([_]sem_graph.Direction{ .TD, .BT, .LR, .RL }) |d| for ([_]u32{ 40, 60, 120 }) |w| try expectHonestInk(source, d, w);
}

test "two realizations of one interface keep apart beside a sideways port" {
    const source =
        \\classDiagram
        \\    class Store~T~ {
        \\        <<interface>>
        \\        +find(id) T
        \\        +save(T item) void
        \\    }
        \\    class UserStore {
        \\        +find(id) User
        \\        +save(User item) void
        \\    }
        \\    class OrderStore
        \\    Store~T~ <|.. UserStore
        \\    Store~T~ <|.. OrderStore
        \\    UserStore ..> Database : uses
        \\    OrderStore ..> Database : uses
    ;
    for ([_]sem_graph.Direction{ .TD, .BT, .LR, .RL }) |d| for ([_]u32{ 40, 60, 120 }) |w| try expectHonestInk(source, d, w);
}
