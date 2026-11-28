const std = @import("std");
const prim = @import("prim");
const render = @import("render.zig");
const parse = @import("parse.zig");
const graph = @import("graph.zig");
const relation = @import("relation.zig");
const model = @import("model.zig");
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

/// Draws `source` at 80 columns, checks the grid against `want` and reads it back as declared.
fn expectShared(source: []const u8, want: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    std.testing.log_level = .err;
    const g = try graph.build(a, &try parse.parse(a, source));
    const result = try render.render(a, source, .{ .max_width = 80 });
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
}

/// The rails of the layout chosen at 80 columns, each as the share keys of its taps.
fn railKeys(a: std.mem.Allocator, source: []const u8) ![]const []const ?u8 {
    const g = try graph.build(a, &try parse.parse(a, source));
    const list = try candidates.list(a, g, 80);
    const chosen = list[try candidates.choose(a, g, list, .bridge)];
    const out = try a.alloc([]const ?u8, chosen.sketch.rails.len);
    for (chosen.sketch.rails, out) |rail, *keys| {
        const ks = try a.alloc(?u8, rail.taps.len);
        for (rail.taps, ks) |t, *k| k.* = g.edgeById(t.edge).?.share_key;
        keys.* = ks;
    }
    return out;
}

test "subclasses of one parent share one triangle above a plain stem cell" {
    try expectShared(
        \\classDiagram
        \\    P <|-- A
        \\    P <|-- B
        \\    P <|-- C
    ,
        \\         ┌───┐
        \\         │ P │
        \\         └───┘
        \\           △
        \\           │
        \\  ┌────────┼────────┐
        \\  │        │        │
        \\┌─┴─┐    ┌─┴─┐    ┌─┴─┐
        \\│ A │    │ B │    │ C │
        \\└───┘    └───┘    └───┘
    );
}

test "parts of one whole share one diamond per kind" {
    try expectShared(
        \\classDiagram
        \\    W *-- A
        \\    W *-- B
        \\    W *-- C
        \\    V o-- D
        \\    V o-- E
    ,
        \\         ┌───┐                 ┌───┐
        \\         │ W │                 │ V │
        \\         └───┘                 └───┘
        \\           ◆                     ◇
        \\           │                     │
        \\  ┌────────┼────────┐        ┌───┴────┐
        \\  │        │        │        │        │
        \\┌─┴─┐    ┌─┴─┐    ┌─┴─┐    ┌─┴─┐    ┌─┴─┐
        \\│ A │    │ B │    │ C │    │ D │    │ E │
        \\└───┘    └───┘    └───┘    └───┘    └───┘
    );
}

test "a tree that branches beside its mark keeps a plain cell first, in either sideways direction" {
    try expectShared(
        \\classDiagram
        \\    direction LR
        \\    P <|-- A
        \\    P <|-- B
        \\    P <|-- C
    ,
        \\┌───┐     ┌───┐
        \\│ P │◁─┬──┤ A │
        \\└───┘  │  └───┘
        \\       │  ┌───┐
        \\       ├──┤ B │
        \\       │  └───┘
        \\       │  ┌───┐
        \\       └──┤ C │
        \\          └───┘
    );
    try expectShared(
        \\classDiagram
        \\    direction RL
        \\    P <|-- A
        \\    P <|-- B
        \\    P <|-- C
    ,
        \\┌───┐     ┌───┐
        \\│ A ├──┬─▷│ P │
        \\└───┘  │  └───┘
        \\┌───┐  │
        \\│ B ├──┤
        \\└───┘  │
        \\┌───┐  │
        \\│ C ├──┘
        \\└───┘
    );
}

test "a bottom-up tree points its triangle at the parent below" {
    try expectShared(
        \\classDiagram
        \\    direction BT
        \\    P <|-- A
        \\    P <|-- B
        \\    P <|-- C
    ,
        \\┌───┐    ┌───┐    ┌───┐
        \\│ A │    │ B │    │ C │
        \\└─┬─┘    └─┬─┘    └─┬─┘
        \\  │        │        │
        \\  └────────┼────────┘
        \\           │
        \\           ▽
        \\         ┌───┐
        \\         │ P │
        \\         └───┘
    );
}

test "a class with two parents meets both on one tree, each triangle at its parent" {
    try expectShared(
        \\classDiagram
        \\    P <|-- C
        \\    Q <|-- C
        \\    R <|-- C
    ,
        \\┌───┐    ┌───┐    ┌───┐
        \\│ P │    │ Q │    │ R │
        \\└───┘    └───┘    └───┘
        \\  △        △        △
        \\  │        │        │
        \\  └────────┼────────┘
        \\           │
        \\         ┌─┴─┐
        \\         │ C │
        \\         └───┘
    );
}

test "associations into one class share one arrowhead" {
    try expectShared(
        \\classDiagram
        \\    A --> Z
        \\    B --> Z
        \\    C --> Z
    ,
        \\┌───┐    ┌───┐    ┌───┐
        \\│ A │    │ B │    │ C │
        \\└─┬─┘    └─┬─┘    └─┬─┘
        \\  └────────┼────────┘
        \\           │
        \\           ▼
        \\         ┌───┐
        \\         │ Z │
        \\         └───┘
    );
}

test "a labelled or multiplied relation keeps its own line beside a sibling" {
    try expectShared(
        \\classDiagram
        \\    P <|-- A : x
        \\    P <|-- B
        \\    P "1" <|-- C
    ,
        \\┌────────┐
        \\│   P    │
        \\└────────┘
        \\   △ △ △
        \\   │ │ │
        \\   │ │ │ 1
        \\   x │ └───────────────┐
        \\   │ │                 │
        \\   │ └────────┐        │
        \\   │          │        │
        \\   └─┐        │        │
        \\     │        │        │
        \\     │        │        │
        \\     │        │        │
        \\     │        │        │
        \\   ┌─┴─┐    ┌─┴─┐    ┌─┴─┐
        \\   │ A │    │ B │    │ C │
        \\   └───┘    └───┘    └───┘
    );
}

test "dependencies and dashed links never share" {
    try expectShared(
        \\classDiagram
        \\    A ..> B
        \\    A ..> C
        \\    X .. Y
        \\    X .. Z
    ,
        \\    ┌───┐             ┌───┐
        \\    │ A │             │ X │
        \\    └┬─┬┘             └┬─┬┘
        \\  ┌╌╌┘ └╌╌╌┐        ┌╌╌┘ └╌╌╌┐
        \\  ┊        ┊        ┊        ┊
        \\  ▼        ▼        ┊        ┊
        \\┌───┐    ┌───┐    ┌─┴─┐    ┌─┴─┐
        \\│ B │    │ C │    │ Y │    │ Z │
        \\└───┘    └───┘    └───┘    └───┘
    );
}

test "links share only when every pair the tree joins is itself a link" {
    try expectShared(
        \\classDiagram
        \\    A -- B
        \\    A -- C
        \\    P -- Q
        \\    P -- R
        \\    Q -- R
    ,
        \\   ┌───┐               ┌───┐
        \\   │ A │               │ P │
        \\   └┬─┬┘               └─┬─┘
        \\  ┌─┘ └────┐          ┌──┴───┐
        \\  │        │          │      │
        \\  │        │          │      │
        \\┌─┴─┐    ┌─┴─┐      ┌─┴─┐    │
        \\│ B │    │ C │      │ Q │    │
        \\└───┘    └───┘      └───┘    │
        \\                         ┌───┘
        \\                         │
        \\                       ┌─┴─┐
        \\                       │ R │
        \\                       └───┘
    );
}

test "a rail carries relations of one kind only" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    std.testing.log_level = .err;
    const rails = try railKeys(a,
        \\classDiagram
        \\    I <|.. A
        \\    I <|.. B
        \\    I <|-- C
        \\    I <|-- D
        \\    I *-- E
    );
    try std.testing.expect(rails.len != 0);
    for (rails) |keys| for (keys) |k| {
        try std.testing.expect(k != null);
        try std.testing.expectEqual(keys[0], k);
    };
}

test "only an unlabelled one-way relation of a sharing kind has a share key" {
    const r: model.Relation = .{ .left = "A", .right = "B", .left_mark = .triangle, .right_mark = .none, .line = .solid };
    try std.testing.expect(relation.shareKey(r) != null);
    var labelled = r;
    labelled.label = "x";
    try std.testing.expectEqual(@as(?u8, null), relation.shareKey(labelled));
    var multiplied = r;
    multiplied.right_multiplicity = "*";
    try std.testing.expectEqual(@as(?u8, null), relation.shareKey(multiplied));
    var realization = r;
    realization.line = .dashed;
    try std.testing.expect(relation.shareKey(realization) != null);
    try std.testing.expect(relation.shareKey(realization) != relation.shareKey(r));
    var dependency = r;
    dependency.left_mark = .arrow;
    dependency.line = .dashed;
    try std.testing.expectEqual(@as(?u8, null), relation.shareKey(dependency));
    var dashed_link = dependency;
    dashed_link.left_mark = .none;
    try std.testing.expectEqual(@as(?u8, null), relation.shareKey(dashed_link));
    var two_way = r;
    two_way.right_mark = .triangle;
    try std.testing.expectEqual(@as(?u8, null), relation.shareKey(two_way));
    var lollipop = r;
    lollipop.left_mark = .circle;
    try std.testing.expectEqual(@as(?u8, null), relation.shareKey(lollipop));
}

test "triangles and diamonds are directional ends; circles and crosses are not" {
    for ([_]prim.ArrowKind{ .open, .filled, .diamond_filled, .diamond_hollow }) |k| try std.testing.expect(prim.directional(k));
    for ([_]prim.ArrowKind{ .none, .circle, .cross }) |k| try std.testing.expect(!prim.directional(k));
}

test "a note's line never shares" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const g = try graph.build(a, &try parse.parse(a,
        \\classDiagram
        \\    A -- B
        \\    note for A "one"
        \\    note for A "two"
    ));
    try std.testing.expectEqual(prim.InkSharing.keyed, g.ink_sharing);
    try std.testing.expect(g.edges[0].share_key != null);
    for (g.edges[1..]) |e| try std.testing.expectEqual(@as(?u8, null), e.share_key);
}

test "wholes sharing one part keep a plain cell before each diamond" {
    try expectShared(
        \\classDiagram
        \\    A *-- E
        \\    B *-- E
        \\    C *-- E
    ,
        \\┌───┐    ┌───┐    ┌───┐
        \\│ A │    │ B │    │ C │
        \\└───┘    └───┘    └───┘
        \\  ◆        ◆        ◆
        \\  │        │        │
        \\  └────────┼────────┘
        \\           │
        \\         ┌─┴─┐
        \\         │ E │
        \\         └───┘
    );
    try expectShared(
        \\classDiagram
        \\    direction LR
        \\    A *-- E
        \\    B *-- E
        \\    C *-- E
    ,
        \\┌───┐
        \\│ A │◆─┐
        \\└───┘  │
        \\┌───┐  │  ┌───┐
        \\│ B │◆─┼──┤ E │
        \\└───┘  │  └───┘
        \\┌───┐  │
        \\│ C │◆─┘
        \\└───┘
    );
    try expectShared(
        \\classDiagram
        \\    direction RL
        \\    A *-- E
        \\    B *-- E
        \\    C *-- E
    ,
        \\┌───┐     ┌───┐
        \\│ E ├──┬─◆│ A │
        \\└───┘  │  └───┘
        \\       │  ┌───┐
        \\       ├─◆│ B │
        \\       │  └───┘
        \\       │  ┌───┐
        \\       └─◆│ C │
        \\          └───┘
    );
}

test "each kind at one class forms a tree of its own" {
    try expectShared(
        \\classDiagram
        \\    A <|-- B
        \\    A <|-- C
        \\    A *-- D
        \\    A *-- E
    ,
        \\             ┌───┐
        \\             │ A │
        \\             └───┘
        \\              △ ◆
        \\              │ │
        \\  ┌────────┬──┘ └───┬────────┐
        \\  │        │        │        │
        \\┌─┴─┐    ┌─┴─┐    ┌─┴─┐    ┌─┴─┐
        \\│ B │    │ C │    │ D │    │ E │
        \\└───┘    └───┘    └───┘    └───┘
    );
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const rails = try railKeys(arena.allocator(),
        \\classDiagram
        \\    A <|-- B
        \\    A <|-- C
        \\    A *-- D
        \\    A *-- E
        \\    A ..|> F
        \\    A ..|> G
        \\    A o-- H
        \\    A o-- I
    );
    try std.testing.expectEqual(@as(usize, 4), rails.len);
    for (rails, 0..) |keys, i| for (rails[i + 1 ..]) |other| try std.testing.expect(keys[0] != other[0]);
}

test "two classes related to each other never hang on one tree" {
    try expectShared(
        \\classDiagram
        \\    H o-- B
        \\    H o-- E
        \\    B -- E
    ,
        \\┌───┐
        \\│ H │
        \\└───┘
        \\ ◇ ◇
        \\ │ └─────┐
        \\ │       │
        \\ └┐      │
        \\  │      │
        \\  │      │
        \\┌─┴─┐    │
        \\│ B │    │
        \\└─┬─┘ ┌──┘
        \\  └─┐ │
        \\    │ │
        \\   ┌┴─┴┐
        \\   │ E │
        \\   └───┘
    );
}

test "a tree stays inside one namespace" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    std.testing.log_level = .err;
    const rails = try railKeys(arena.allocator(),
        \\classDiagram
        \\    A <|-- B
        \\    A <|-- C
        \\    A <|-- D
        \\    namespace N {
        \\        class A
        \\        class B
        \\        class C
        \\    }
    );
    try std.testing.expectEqual(@as(usize, 1), rails.len);
    try std.testing.expectEqual(@as(usize, 2), rails[0].len);
}
