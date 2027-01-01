const std = @import("std");
const kit = @import("../kit_test.zig");
const parse = @import("parse.zig");
const expectRows = @import("../rows_test.zig").expectRows;

const t = std.testing;

fn read(source: []const u8) !parse.Diagram {
    return parse.parse(kit.arena(), source);
}

test "every cardinality mark and word form reads at either end" {
    defer kit.reset();
    const d = try read(
        \\erDiagram
        \\A ||--o{ B : a
        \\A |{--o| B : b
        \\A }|..|o B : c
        \\A one or more to one or zero B : d
        \\A only one optionally to many(0) B : e
        \\A 1 to 0+ B : f
        \\A many(1) .- zero or one B : g
        \\A 1--1+ B : h
        \\A u--}o B : i
    );
    try expectRows(
        "only_one,zero_or_more|solid|a; one_or_more,zero_or_one|solid|b; one_or_more,zero_or_one|dotted|c; one_or_more,zero_or_one|solid|d; " ++
            "only_one,zero_or_more|dotted|e; only_one,zero_or_more|solid|f; one_or_more,zero_or_one|dotted|g; only_one,one_or_more|solid|h; parent,zero_or_more|solid|i",
        try pairs(d),
        "marks | line | label",
    );
    try t.expectEqual(0, d.unread.items.len);
}

const Pair = struct { marks: []const u8, line: []const u8, label: ?[]const u8 };

fn pairs(d: parse.Diagram) ![]const Pair {
    const out = try kit.arena().alloc(Pair, d.relations.items.len);
    for (d.relations.items, out) |r, *p| p.* = .{
        .marks = try std.fmt.allocPrint(kit.arena(), "{t},{t}", .{ r.marks[0], r.marks[1] }),
        .line = @tagName(r.line),
        .label = r.label,
    };
    return out;
}

test "attributes keep type, name, keys and comment, on one line or many" {
    defer kit.reset();
    const d = try read("erDiagram\nCAR {\n  string plate PK, FK \"on the back\"\n  %% aside\n  list~int~ `two words`\n  varchar(20)? make \"maker\"\n}\nBUS { int id PK string depot }\nVAN {}");
    try expectRows("string|plate|PK, FK|on the back; list~int~|two words||; varchar(20)?|make||maker", d.entities.items[0].attributes.items, "type | name | keys | comment");
    try expectRows("int|id|PK; string|depot|", d.entities.items[1].attributes.items, "type | name | keys");
    try expectRows("CAR; BUS; VAN", d.entities.items, "id");
}

test "quoted, dotted, dashed, aliased and wide names are whole" {
    defer kit.reset();
    const d = try read("erDiagram\n\"Night bus\" ||--|| depot.main : \"parks at\"\nLINE-ITEM[\"Order line\"]:::big\n図書 ||--o{ 章:含む");
    try expectRows("Night bus|-; depot.main|-; LINE-ITEM|Order line; 図書|-; 章|-", d.entities.items, "id | alias");
    try expectRows("parks at; 含む", d.relations.items, "label");
}

test "directions, titles, comments and styling are no entities" {
    defer kit.reset();
    const d = try read("%% top\nerDiagram\naccTitle: Fleet\naccDescr {\n two\n lines\n}\ndirection BT\nCAR\nclassDef big fill:#fff\nclass CAR big\nstyle CAR fill:#000");
    try expectRows("CAR", d.entities.items, "id");
    try t.expectEqual(.BT, d.direction.?);
    try t.expectEqual(3, d.styling_ignored);
    try t.expectEqual(0, d.unread.items.len);
}

test "a keyword followed by a relationship or a block names an entity" {
    defer kit.reset();
    const d = try read("erDiagram\nclass ||--o{ style : a\nend {\n int id\n}");
    try expectRows("class; style; end", d.entities.items, "id");
}

test "the innermost subgraph holds an entity, and a relationship to a subgraph is set apart" {
    defer kit.reset();
    const d = try read("erDiagram\nCAR ||--|| KEY : has\nsubgraph Site [The site]\n CAR\n subgraph Shed\n  direction TB\n  CAR ||--o{ TOOL : needs\n end\nend\nSite ||--|| KEY : locks");
    try expectRows("CAR|1; KEY|-; TOOL|1", d.entities.items, "id | group");
    try expectRows("Site|The site|-|-; Shed|Shed|0|TD", d.groups.items, "id | title | parent | direction");
    try t.expectEqualStrings("Site ||--|| KEY : locks", d.to_groups.items[0]);
    try t.expectEqual(2, d.relations.items.len);
}

test "a line that does not read is kept as text and leaves no entity behind" {
    defer kit.reset();
    const d = try read("erDiagram\nCAR ?? BUS\nVAN ||--|| \n  VAN {\n int id\n !! no\n}\nend\nTRAM {\n int id");
    try expectRows("VAN; TRAM", d.entities.items, "id");
    for ([_][]const u8{ "CAR ?? BUS", "VAN ||--||", "!! no", "end" }, d.unread.items) |want, got| try t.expectEqualStrings(want, got);
    try t.expectEqualStrings("TRAM", d.unclosed.?);
}
