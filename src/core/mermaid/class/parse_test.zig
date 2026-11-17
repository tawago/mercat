const std = @import("std");
const parse = @import("parse.zig");
const model = @import("model.zig");

fn expectLines(want: []const []const u8, got: []const []const u8) !void {
    try std.testing.expectEqual(want.len, got.len);
    for (want, got) |w, g| try std.testing.expectEqualStrings(w, g);
}

test "a class body holds stereotypes, attributes and operations in declared order" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const d = try parse.parse(arena.allocator(),
        \\classDiagram
        \\    %% a comment
        \\    class Account {
        \\        <<abstract>>
        \\        +String owner
        \\        -balance : BigDecimal
        \\        #List~Txn~ history
        \\        ~int internalId
        \\        +deposit(amount) bool
        \\        +audit()$ void
        \\        +interest()* BigDecimal
        \\        +rates() List~List~int~~
        \\    }
        \\    Account : +String bankCode$
        \\    Account : +total() Money
    );
    try std.testing.expectEqual(@as(usize, 1), d.classes.items.len);
    const c = d.classes.items[0];
    try std.testing.expectEqualStrings("Account", c.name);
    try expectLines(&.{"«abstract»"}, c.stereotypes.items);
    try expectLines(&.{ "+String owner", "-balance : BigDecimal", "#List<Txn> history", "~int internalId", "+String bankCode$" }, c.attributes.items);
    try expectLines(&.{ "+deposit(amount) bool", "+audit()$ void", "+interest()* BigDecimal", "+rates() List<List<int>>", "+total() Money" }, c.operations.items);
    try std.testing.expectEqual(@as(u32, 0), d.skipped);
}

test "class names: label, backticks, generics, implicit creation in first-mention order" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const d = try parse.parse(arena.allocator(),
        \\classDiagram
        \\    class Checking["Checking account"]
        \\    class `Legacy Account!`
        \\    class Box~T~ {
        \\        -T value
        \\    }
        \\    Ledger ..> Box~T~ : dependency
        \\    Box --> Pair~K,V~
        \\    Account <|-- `Legacy Account!`
        \\    Map~K,List~V~~ --> 顧客
    );
    const ids = [_][]const u8{ "Checking", "Legacy Account!", "Box", "Ledger", "Pair", "Account", "Map", "顧客" };
    const names = [_][]const u8{ "Checking account", "Legacy Account!", "Box<T>", "Ledger", "Pair<K,V>", "Account", "Map<K,List<V>>", "顧客" };
    try std.testing.expectEqual(ids.len, d.classes.items.len);
    for (d.classes.items, ids, names) |c, id, name| {
        try std.testing.expectEqualStrings(id, c.id);
        try std.testing.expectEqualStrings(name, c.name);
    }
    try std.testing.expectEqualStrings("Box", d.relations.items[0].right);
    try std.testing.expectEqualStrings("dependency", d.relations.items[0].label.?);
}

test "relations: glued operators, multiplicities, labels and style suffixes" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const d = try parse.parse(arena.allocator(),
        \\classDiagram
        \\    A<|--B
        \\    Customer "1" --> "*" Order : places
        \\    Car o-- "0..5" Seat
        \\    Txn --* Ledger : reversed composition
        \\    Exporter --() Pdf
        \\    Csv ()-- Exporter
        \\    Report *--* Section
        \\    Hot:::warm --> Cold
        \\    Foo --o Bar
    );
    const r = d.relations.items;
    try std.testing.expectEqual(@as(usize, 9), r.len);
    try std.testing.expectEqual(model.Mark.triangle, r[0].left_mark);
    try std.testing.expectEqualStrings("B", r[0].right);
    try std.testing.expectEqualStrings("1", r[1].left_multiplicity.?);
    try std.testing.expectEqualStrings("*", r[1].right_multiplicity.?);
    try std.testing.expectEqualStrings("places", r[1].label.?);
    try std.testing.expectEqual(model.Mark.diamond_hollow, r[2].left_mark);
    try std.testing.expect(r[2].left_multiplicity == null);
    try std.testing.expectEqualStrings("0..5", r[2].right_multiplicity.?);
    try std.testing.expectEqual(model.Mark.diamond_filled, r[3].right_mark);
    try std.testing.expectEqualStrings("reversed composition", r[3].label.?);
    try std.testing.expectEqual(model.Mark.circle, r[4].right_mark);
    try std.testing.expectEqual(model.Mark.circle, r[5].left_mark);
    try std.testing.expectEqual(model.Mark.diamond_filled, r[6].right_mark);
    try std.testing.expectEqualStrings("Hot", r[7].left);
    try std.testing.expectEqual(model.Mark.diamond_hollow, r[8].right_mark);
    try std.testing.expectEqual(@as(u32, 1), d.styling_ignored);
}

test "enumeration literals are attributes and a stereotype line names its class" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const d = try parse.parse(arena.allocator(),
        \\classDiagram
        \\    class Status {
        \\        <<enumeration>>
        \\        OPEN
        \\        CLOSED
        \\    }
        \\    class Ledger
        \\    <<service>> Ledger
    );
    try expectLines(&.{ "OPEN", "CLOSED" }, d.classes.items[0].attributes.items);
    try expectLines(&.{"«service»"}, d.classes.items[1].stereotypes.items);
}

test "direction, notes, namespaces, styling and unknown lines are recorded" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const d = try parse.parse(arena.allocator(),
        \\classDiagram
        \\    direction RL
        \\    namespace Persistence {
        \\        class SqlStore
        \\        class Migration {
        \\            +up() void
        \\        }
        \\    }
        \\    class Outside
        \\    note "All money in minor units"
        \\    note for Txn "Immutable"
        \\    classDef hot fill:#f96
        \\    cssClass "Pin,Csv" hot
        \\    style Report fill:#bbf
        \\    click Ledger href "https://example.com"
        \\    accTitle: Accounts
        \\    this is not a statement
    );
    try std.testing.expectEqual(model.Direction.RL, d.direction.?);
    try std.testing.expectEqual(@as(usize, 3), d.classes.items.len);
    try std.testing.expectEqualStrings("Persistence", d.classes.items[0].namespace.?);
    try std.testing.expectEqualStrings("Persistence", d.classes.items[1].namespace.?);
    try std.testing.expect(d.classes.items[2].namespace == null);
    try expectLines(&.{"+up() void"}, d.classes.items[1].operations.items);
    try expectLines(&.{"Persistence"}, d.namespaces.items);
    try std.testing.expectEqual(@as(usize, 2), d.notes.items.len);
    try std.testing.expectEqualStrings("Txn", d.notes.items[1].target.?);
    try std.testing.expectEqualStrings("Immutable", d.notes.items[1].text);
    try std.testing.expectEqual(@as(u32, 3), d.styling_ignored);
    try std.testing.expectEqual(@as(u32, 1), d.skipped);
}

test "generic tildes: nested pairs open and close, a leading visibility tilde stays" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectEqualStrings("+map<U>(fn) Box<U>", try parse.generics(a, "+map~U~(fn) Box~U~", true));
    try std.testing.expectEqualStrings("~int id", try parse.generics(a, "~int id", true));
    try std.testing.expectEqualStrings("~List<int> ids", try parse.generics(a, "~List~int~ ids", true));
    try std.testing.expectEqualStrings("List<List<int>>", try parse.generics(a, "List~List~int~~", true));
    try std.testing.expectEqualStrings("a ~ b", try parse.generics(a, "a ~ b", true));
}
