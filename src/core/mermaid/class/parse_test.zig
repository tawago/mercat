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
    try std.testing.expectEqual(@as(?usize, 0), d.classes.items[0].namespace);
    try std.testing.expectEqual(@as(?usize, 0), d.classes.items[1].namespace);
    try std.testing.expect(d.classes.items[2].namespace == null);
    try expectLines(&.{"+up() void"}, d.classes.items[1].operations.items);
    try std.testing.expectEqual(@as(usize, 1), d.namespaces.items.len);
    try std.testing.expectEqualStrings("Persistence", d.namespaces.items[0].name);
    try std.testing.expect(d.namespaces.items[0].parent == null);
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

const Counts = struct { classes: usize, relations: usize, skipped: u32, styling: u32 = 0, unclosed: ?[]const u8 = null, unclosed_descr: bool = false };

fn expectCounts(source: []const u8, want: Counts) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const d = try parse.parse(arena.allocator(), source);
    errdefer std.debug.print("source:\n{s}\n", .{source});
    try std.testing.expectEqual(want.classes, d.classes.items.len);
    try std.testing.expectEqual(want.relations, d.relations.items.len);
    try std.testing.expectEqual(want.skipped, d.skipped);
    try std.testing.expectEqual(want.styling, d.styling_ignored);
    if (want.unclosed) |id| try std.testing.expectEqualStrings(id, d.unclosed.?) else try std.testing.expect(d.unclosed == null);
    try std.testing.expectEqual(want.unclosed_descr, d.unclosed_descr);
}

test "statement shapes: nothing read is dropped without a count" {
    const cases = [_]struct { []const u8, Counts }{
        .{ "classDiagram\nclass A {\n +x\n +y }\nA --> B", .{ .classes = 2, .relations = 1, .skipped = 0 } },
        .{ "classDiagram\nclass A {\n+x\nA --> B\nclass C", .{ .classes = 1, .relations = 0, .skipped = 0, .unclosed = "A" } },
        .{ "classDiagram\nclass A { +x } \nclass B {\n}\nB --> A", .{ .classes = 2, .relations = 1, .skipped = 0 } },
        .{ "classDiagram\nclass A --> B", .{ .classes = 0, .relations = 0, .skipped = 1 } },
        .{ "classDiagram\nclass A extra words\nclass B[\"Lbl\"] junk\nclass C~T", .{ .classes = 0, .relations = 0, .skipped = 3 } },
        .{ "classDiagram\nclass A <<x>> junk", .{ .classes = 0, .relations = 0, .skipped = 1 } },
        .{ "classDiagram\nclass A:::hot <<x>> {\n+y\n}", .{ .classes = 1, .relations = 0, .skipped = 0, .styling = 1 } },
        .{ "classDiagram\npage --> link\nlink --> url\nlink : +href", .{ .classes = 3, .relations = 2, .skipped = 0 } },
        .{ "classDiagram\nstyle --> theme\nstyle A fill:#f9f\nclassDef hot fill:#f96", .{ .classes = 2, .relations = 1, .skipped = 0, .styling = 2 } },
        .{ "classDiagram\nA --> B\nclick A href \"x\"\ncallback A \"f\"\nlink A \"https://x\"\naccTitle: T", .{ .classes = 2, .relations = 1, .skipped = 0 } },
        .{ "classDiagram\naccDescr {\n  Owner: the team\n}\nclass Q", .{ .classes = 1, .relations = 0, .skipped = 0 } },
        .{ "classDiagram\naccDescr { one line }\naccDescr: short\nclass Q", .{ .classes = 1, .relations = 0, .skipped = 0 } },
        .{ "classDiagram\naccDescr {\n  never closed\nclass Q", .{ .classes = 0, .relations = 0, .skipped = 0, .unclosed_descr = true } },
        .{ "classDiagram\nclassDef --> click\ncssClass \"A\" hot\nclick : +x", .{ .classes = 2, .relations = 1, .skipped = 0, .styling = 1 } },
        .{ "classDiagram\n<<interface>> A B", .{ .classes = 0, .relations = 0, .skipped = 1 } },
        .{ "classDiagram\nnamespace N bad\nclass A", .{ .classes = 1, .relations = 0, .skipped = 1 } },
    };
    for (cases) |c| try expectCounts(c[0], c[1]);
}

test "a one-line namespace keeps its classes and closes" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const d = try parse.parse(arena.allocator(),
        \\classDiagram
        \\    namespace N { class Z }
        \\    namespace M { class W { +x } }
        \\    class Y
    );
    try std.testing.expectEqual(@as(usize, 3), d.classes.items.len);
    try std.testing.expectEqual(@as(?usize, 0), d.classes.items[0].namespace);
    try std.testing.expectEqual(@as(?usize, 1), d.classes.items[1].namespace);
    try expectLines(&.{"+x"}, d.classes.items[1].attributes.items);
    try std.testing.expect(d.classes.items[2].namespace == null);
    try std.testing.expectEqual(@as(u32, 0), d.skipped);
}

test "namespaces nest, reopen by name, and hold the notes written inside them" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const d = try parse.parse(arena.allocator(),
        \\classDiagram
        \\    namespace Outer {
        \\        class A
        \\        namespace Inner {
        \\            class B
        \\            note "inside"
        \\        }
        \\    }
        \\    namespace Outer {
        \\        class C
        \\    }
        \\    note "outside"
    );
    try std.testing.expectEqual(@as(usize, 2), d.namespaces.items.len);
    try std.testing.expectEqualStrings("Inner", d.namespaces.items[1].name);
    try std.testing.expectEqual(@as(?usize, 0), d.namespaces.items[1].parent);
    try std.testing.expectEqual(@as(?usize, 0), d.classes.items[0].namespace);
    try std.testing.expectEqual(@as(?usize, 1), d.classes.items[1].namespace);
    try std.testing.expectEqual(@as(?usize, 0), d.classes.items[2].namespace);
    try std.testing.expectEqual(@as(?usize, 1), d.notes.items[0].namespace);
    try std.testing.expect(d.notes.items[1].namespace == null);
    try std.testing.expectEqual(@as(u32, 0), d.skipped);
}

test "a stereotype is only a whole feature; text after one stays a feature" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const d = try parse.parse(arena.allocator(),
        \\classDiagram
        \\    A : <<x>> trailing
        \\    A : <<y>>
        \\    class B {
        \\        <<z>> tail
        \\    }
    );
    try expectLines(&.{"«y»"}, d.classes.items[0].stereotypes.items);
    try expectLines(&.{"<<x>> trailing"}, d.classes.items[0].attributes.items);
    try std.testing.expectEqual(@as(usize, 0), d.classes.items[1].stereotypes.items.len);
    try expectLines(&.{"<<z>> tail"}, d.classes.items[1].attributes.items);
}

test "a glued right end: a star is composition, an o followed by a name byte starts the name and is flagged" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const d = try parse.parse(arena.allocator(),
        \\classDiagram
        \\    A--*B
        \\    A--oC
        \\    A --o D
    );
    const r = d.relations.items;
    try std.testing.expectEqual(model.Mark.diamond_filled, r[0].right_mark);
    try std.testing.expectEqualStrings("B", r[0].right);
    try std.testing.expectEqual(model.Mark.none, r[1].right_mark);
    try std.testing.expectEqualStrings("oC", r[1].right);
    try std.testing.expect(r[1].glued_o);
    try std.testing.expectEqual(model.Mark.diamond_hollow, r[2].right_mark);
    try std.testing.expect(!r[0].glued_o and !r[2].glued_o);
}

test "an o-name after a spaced or labelled line is not flagged" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const d = try parse.parse(arena.allocator(),
        \\classDiagram
        \\    A -- order
        \\    A -- "1" oB
        \\    A-->oC
    );
    for (d.relations.items) |r| try std.testing.expect(!r.glued_o);
}

test "a direction or note line is read whole: a closing brace ends its namespace, anything else is reported" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const d = try parse.parse(arena.allocator(),
        \\classDiagram
        \\    class Kept
        \\    direction LR class Lost
        \\    namespace N { direction BT }
        \\    namespace M { note "inside" }
        \\    namespace O {
        \\        class A
        \\        note for A "hello" }
        \\    class Outside
        \\    note for A "kept" dropped words
        \\    note
        \\    note for A
        \\    note for A {weird} "x"
    );
    try std.testing.expectEqual(model.Direction.BT, d.direction.?);
    try std.testing.expectEqual(@as(usize, 3), d.classes.items.len);
    try std.testing.expectEqualStrings("Outside", d.classes.items[2].id);
    try std.testing.expect(d.classes.items[2].namespace == null);
    try std.testing.expectEqual(@as(usize, 2), d.notes.items.len);
    try std.testing.expectEqualStrings("inside", d.notes.items[0].text);
    try std.testing.expectEqualStrings("hello", d.notes.items[1].text);
    try std.testing.expectEqual(@as(u32, 5), d.skipped);
}
