const std = @import("std");
const kit = @import("../kit_test.zig");
const rows = @import("../rows_test.zig");
const parser = @import("parse.zig");
const graph = @import("graph.zig");

const t = std.testing;
const expectRows = rows.expectRows;
const expectText = rows.expectText;

fn parse(source: []const u8) !parser.Diagram {
    return parser.parse(kit.arena(), source);
}

test "every operator form lexes to its two ends and line; a right o glued to the next name is the name's first letter" {
    defer @import("../kit_test.zig").reset();
    for ([_][2][]const u8{
        .{ "<|--", "open/none/solid/4" },          .{ "--|>", "none/open/solid/4" },
        .{ "<|..", "open/none/dotted/4" },         .{ "..|>", "none/open/dotted/4" },
        .{ "*--", "diamond_filled/none/solid/3" }, .{ "--*", "none/diamond_filled/solid/3" },
        .{ "o--", "diamond_hollow/none/solid/3" }, .{ "--o ", "none/diamond_hollow/solid/3" },
        .{ "-->", "none/filled/solid/3" },         .{ "<--", "filled/none/solid/3" },
        .{ "..>", "none/filled/dotted/3" },        .{ "<..", "filled/none/dotted/3" },
        .{ "--", "none/none/solid/2" },            .{ "..", "none/none/dotted/2" },
        .{ "()--", "circle/none/solid/4" },        .{ "--()", "none/circle/solid/4" },
        .{ "<|--|>", "open/open/solid/6" },        .{ "*--*", "diamond_filled/diamond_filled/solid/4" },
        .{ "<-->", "filled/filled/solid/4" },      .{ "o..o\"", "diamond_hollow/diamond_hollow/dotted/4" },
        .{ "--oB", "none/none/solid/2" },          .{ "-x", "-" },
        .{ "", "-" },
    }) |c| try expectText(c[1], parser.lex(c[0]));
}

test "the one structural end is the source; otherwise the class written first is" {
    defer @import("../kit_test.zig").reset();
    const g = try kit.classGraph("classDiagram\nA <|-- B\nC ..|> D\nE <--o F\nG <-- H\nI *--* J\nK --() L");
    try expectRows("0 1 open none solid; 3 2 open none dotted; 5 4 diamond_hollow filled solid; 6 7 filled none solid; 8 9 diamond_filled diamond_filled solid; 10 11 none circle solid", g.edges, "from to arrow_from arrow_to kind");
}

test "only an unlabelled one-way relation of a sharing kind has a share key; a note's line never shares" {
    defer @import("../kit_test.zig").reset();
    const g = try kit.classGraph("classDiagram\nA <|-- B\nA <|-- C : x\nA <|-- \"*\" D\nA <|.. E\nA <.. F\nA .. G\nA <|--|> H\nA ()-- I\nA -- J\nnote for A \"one\"\nnote for A \"two\"");
    try expectRows("1; -; -; 2; -; -; -; -; 7; -; -", g.edges, "share_key");
    try t.expect(!g.sharing_by_place);
}

test "a class body holds stereotypes, attributes and operations in declared order" {
    defer @import("../kit_test.zig").reset();
    const d = try parse("classDiagram\n%% gliders\nclass Glider {\n<<abstract>>\n~int launches\n+String tail\n#Map~Day,Log~ flights\n-span : Metres\n+stall()* Knots\n" ++
        "+tow(rope) bool\n+polar() List~Pair~int,int~~\n+hangar()$ void\n}\nGlider : +String club$\nGlider : +ballast() Litres");
    try expectRows("Glider [«abstract»] [~int launches,+String tail,#Map<Day,Log> flights,-span : Metres,+String club$] " ++
        "[+stall()* Knots,+tow(rope) bool,+polar() List<Pair<int,int>>,+hangar()$ void,+ballast() Litres]", d.classes.items, "name stereotypes attributes operations");
    try t.expectEqual(0, d.skipped);
}

test "class names: label, backticks, generics, implicit creation in first-mention order" {
    defer @import("../kit_test.zig").reset();
    const d = try parse("classDiagram\nclass Tug[\"Harbour tug\"]\nclass `Tender No.2`\nclass Hold~C~ {\n-C cargo\n}\nCrane ..> Hold~C~ : loads\nHold --> Slot~Row,Tier~\n" ++
        "Fleet <|-- `Tender No.2`\nIndex~K,Set~V~~ --> 港");
    try expectRows("Tug|Harbour tug; Tender No.2|Tender No.2; Hold|Hold<C>; Crane|Crane; Slot|Slot<Row,Tier>; Fleet|Fleet; Index|Index<K,Set<V>>; 港|港", d.classes.items, "id | name");
    try expectRows("Hold loads", d.relations.items[0..1], "right label");
}

test "relations: glued operators, multiplicities, labels and style suffixes" {
    defer @import("../kit_test.zig").reset();
    const d = try parse("classDiagram\nA<|--B\nWarden \"1\" --> \"*\" Trail : walks\nHut o-- \"0..8\" Bunk\nCairn --* Ridge : marks the\nRadio --() Mast\nBeacon ()-- Radio\n" ++
        "Map *--* Sheet\nHot:::warm --> Cold\nFoo --o Bar");
    try expectRows("A - open solid none - B -; Warden 1 none solid filled * Trail walks; Hut - diamond_hollow solid none 0..8 Bunk -; " ++
        "Cairn - none solid diamond_filled - Ridge marks the; Radio - none solid circle - Mast -; Beacon - circle solid none - Radio -; " ++
        "Map - diamond_filled solid diamond_filled - Sheet -; Hot - none solid filled - Cold -; Foo - none solid diamond_hollow - Bar -", d.relations.items, "left left_multiplicity left_mark line right_mark right_multiplicity right label");
    try t.expectEqual(1, d.styling_ignored);
}

test "enumeration literals are attributes and a stereotype line names its class" {
    defer @import("../kit_test.zig").reset();
    const d = try parse("classDiagram\nclass Tide {\n<<enumeration>>\nEBB\nFLOOD\n}\nclass Lock\n<<gate>> Lock");
    try expectRows("Tide [«enumeration»] [EBB,FLOOD]; Lock [«gate»] []", d.classes.items, "id stereotypes attributes");
}

test "direction, notes, namespaces, styling and unknown lines are recorded" {
    defer @import("../kit_test.zig").reset();
    const d = try parse("classDiagram\ndirection RL\nnamespace Rigging {\nclass Halyard\nclass Winch {\n+grind() void\n}\n}\nclass Ashore\nnote \"Lengths in fathoms\"\n" ++
        "note for Anchor \"Galvanised\"\nclassDef worn fill:#c96\ncssClass \"Cleat,Block\" worn\nstyle Sheet fill:#eef\nclick Anchor href \"https://example.org\"\naccTitle: Sail plan\nthis is not a statement");
    try expectText("RL/3/1", .{ d.direction, d.styling_ignored, d.skipped });
    try expectRows("Halyard 0 []; Winch 0 [+grind() void]; Ashore - []", d.classes.items, "id namespace operations");
    try expectRows("Rigging -", d.namespaces.items, "name parent");
    try expectRows("-|Lengths in fathoms; Anchor|Galvanised", d.notes.items, "target | text");
}

test "generic tildes: nested pairs open and close, a leading visibility tilde stays" {
    defer @import("../kit_test.zig").reset();
    for ([_][2][]const u8{
        .{ "+fold~R~(fn) Tree~R~", "+fold<R>(fn) Tree<R>" },
        .{ "~int id", "~int id" },
        .{ "~List~int~ ids", "~List<int> ids" },
        .{ "Set~Set~int~~", "Set<Set<int>>" },
        .{ "a ~ b", "a ~ b" },
    }) |c| try t.expectEqualStrings(c[1], try parser.generics(kit.arena(), c[0], true));
}

test "statement shapes: nothing read is dropped without a count" {
    defer @import("../kit_test.zig").reset();
    for ([_][2][]const u8{
        .{ "class A {\n +x\n +y }\nA --> B", "2/1/0/0/-/false" },
        .{ "class A {\n+x\nA --> B\nclass C", "1/0/0/0/A/false" },
        .{ "class A { +x } \nclass B {\n}\nB --> A", "2/1/0/0/-/false" },
        .{ "class A --> B", "0/0/1/0/-/false" },
        .{ "class A extra words\nclass B[\"Lbl\"] junk\nclass C~T", "0/0/3/0/-/false" },
        .{ "class A <<x>> junk", "0/0/1/0/-/false" },
        .{ "class A:::hot <<x>> {\n+y\n}", "1/0/0/1/-/false" },
        .{ "page --> link\nlink --> url\nlink : +href", "3/2/0/0/-/false" },
        .{ "style --> theme\nstyle A fill:#f9f\nclassDef hot fill:#f96", "2/1/0/2/-/false" },
        .{ "A --> B\nclick A href \"x\"\ncallback A \"f\"\nlink A \"https://x\"\naccTitle: T", "2/1/0/0/-/false" },
        .{ "accDescr {\n  Owner: the team\n}\nclass Q", "1/0/0/0/-/false" },
        .{ "accDescr { one line }\naccDescr: short\nclass Q", "1/0/0/0/-/false" },
        .{ "accDescr {\n  never closed\nclass Q", "0/0/0/0/-/true" },
        .{ "classDef --> click\ncssClass \"A\" hot\nclick : +x", "2/1/0/1/-/false" },
        .{ "<<interface>> A B", "0/0/1/0/-/false" },
        .{ "namespace N bad\nclass A", "1/0/1/0/-/false" },
    }) |c| {
        errdefer std.debug.print("source:\n{s}\n", .{c[0]});
        const d = try parse(try std.fmt.allocPrint(kit.arena(), "classDiagram\n{s}", .{c[0]}));
        try expectText(c[1], .{ d.classes.items.len, d.relations.items.len, d.skipped, d.styling_ignored, d.unclosed, d.unclosed_descr });
    }
}

test "a one-line namespace keeps its classes and closes" {
    defer @import("../kit_test.zig").reset();
    const d = try parse("classDiagram\nnamespace N { class Z }\nnamespace M { class W { +x } }\nclass Y");
    try expectRows("Z 0 []; W 1 [+x]; Y - []", d.classes.items, "id namespace attributes");
    try t.expectEqual(0, d.skipped);
}

test "namespaces nest, reopen by name, and hold the notes written inside them" {
    defer @import("../kit_test.zig").reset();
    const d = try parse("classDiagram\nnamespace Outer {\nclass A\nnamespace Inner {\nclass B\nnote \"inside\"\n}\n}\nnamespace Outer {\nclass C\n}\nnote \"outside\"");
    try expectRows("Outer -; Inner 0", d.namespaces.items, "name parent");
    try expectRows("A 0; B 1; C 0", d.classes.items, "id namespace");
    try expectRows("inside 1; outside -", d.notes.items, "text namespace");
    try t.expectEqual(0, d.skipped);
}

test "a stereotype is only a whole feature; text after one stays a feature" {
    defer @import("../kit_test.zig").reset();
    const d = try parse("classDiagram\nA : <<x>> trailing\nA : <<y>>\nclass B {\n<<z>> tail\n}");
    try expectRows("A [«y»] [<<x>> trailing]; B [] [<<z>> tail]", d.classes.items, "id stereotypes attributes");
}

test "a glued right end: a star is composition, an o followed by a name byte starts the name and is flagged; after a spaced or labelled line it is not" {
    defer @import("../kit_test.zig").reset();
    try expectRows("diamond_filled B false; none oC true; diamond_hollow D false", (try parse("classDiagram\nA--*B\nA--oC\nA --o D")).relations.items, "right_mark right glued_o");
    try expectRows("order false; oB false; oC false", (try parse("classDiagram\nA -- order\nA -- \"1\" oB\nA-->oC")).relations.items, "right glued_o");
}

test "a direction or note line is read whole: a closing brace ends its namespace, anything else is reported" {
    defer @import("../kit_test.zig").reset();
    const d = try parse("classDiagram\nclass Kept\ndirection LR class Lost\nnamespace N { direction BT }\nnamespace M { note \"within\" }\nnamespace O {\nclass Buoy\nnote for Buoy \"lit\" }\n" ++
        "class Adrift\nnote for Buoy \"moored\" trailing text\nnote\nnote for Buoy\nnote for Buoy {odd} \"x\"");
    try expectText("BT/5", .{ d.direction, d.skipped });
    try expectRows("Kept -; Buoy 2; Adrift -", d.classes.items, "id namespace");
    try expectRows("within; lit", d.notes.items, "text");
}

test "a class with any feature shows both feature compartments, an empty one blank" {
    defer @import("../kit_test.zig").reset();
    const g = try kit.classGraph("classDiagram\nclass Full {\n<<interface>>\n+x int\n+run() void\n}\nclass OnlyOps {\n+run() void\n}\nclass OnlyAttrs {\n+x int\n}\nclass Bare");
    try expectRows("«interface»↵Full↵+x int↵+run() void [2,3] rect; OnlyOps↵↵+run() void [1,2] rect; OnlyAttrs↵+x int↵ [1,2] rect; Bare [] rect", g.nodes, "label compartment_starts shape");
    try expectText("TD/false/true/true/true/true/in_order/true/true/0", .{ g.direction, g.sharing_by_place, g.plain_base, g.plain_member_base, g.one_rail_line, g.related_divergent_apart, g.degradation, g.clusters.len });
}

test "relation edges run from the structural end, keep each end's decoration and state their earlier-layer class; a note's line states none" {
    defer @import("../kit_test.zig").reset();
    const g = try kit.classGraph("classDiagram\ndirection LR\nChild --|> Parent : is a\nWhole *-- Part\nUser ..> Service\nCoin --o Purse\nOrder <-- Cart\nPair *--* Twin\nnote for Child \"leaf\"");
    try t.expectEqual(.LR, g.direction);
    try expectRows("1 0 open none solid is a 1 true; 2 3 diamond_filled none solid - 2 true; 4 5 none filled dotted - 4 true; 7 6 diamond_hollow none solid - 7 true; " ++
        "8 9 filled none solid - 8 true; 10 11 diamond_filled diamond_filled solid - 10 true; 0 12 none none dotted - - true", g.edges, "from to arrow_from arrow_to kind label earlier fusion_closed");
}

test "a note is a rounded box joined to its class by a dashed undecorated anchor" {
    defer @import("../kit_test.zig").reset();
    const d = try parse("classDiagram\nLathe --> Chuck\nnote for Chuck \"Remove key<br>first\"\nnote \"Speeds in rpm\"\nnote for Lathe \"Oil daily\\nwipe weekly\"\nnote for Ghost \"lost\"");
    const g = try graph.build(kit.arena(), &d);
    try expectRows("`note0`|Remove key↵first|round|[]; `note1`|Speeds in rpm|round|[]; `note2`|Oil daily↵wipe weekly|round|[]; `note3`|lost|round|[]", g.nodes[2..], "raw_id | label | shape | compartment_starts");
    try expectRows("0 0 1 solid none filled; 1 1 2 dotted none none; 2 0 4 dotted none none", g.edges, "id from to kind arrow_from arrow_to");
    try t.expect(graph.anchorOf(&d, d.notes.items[3]) == null);
}

test "each namespace holding a class or note is a cluster titled by its name; an empty one is not drawn" {
    defer @import("../kit_test.zig").reset();
    const d = try parse("classDiagram\nnamespace Empty {\n}\nnamespace App {\nclass Shell\nnamespace Domain {\nclass Order\n}\n}\nclass Client\nnote for Order \"priced\"");
    try expectText("[-,0,1]", try graph.drawnNamespaces(kit.arena(), &d));
    const g = try graph.build(kit.arena(), &d);
    try expectRows("App - [0] [1]; Domain 0 [1,3] []", g.clusters, "label parent members sub_clusters");
    try expectRows("0; 1; -; 1", g.nodes, "cluster");
}

test "the Graph carries the skipped source lines" {
    defer @import("../kit_test.zig").reset();
    try t.expectEqual(2, (try kit.classGraph("classDiagram\nclass A extra words\nclass B\n<<interface>> A B")).skipped_lines);
}

test "a note takes its place in the naming order where it is written, though the node list holds every class first" {
    defer @import("../kit_test.zig").reset();
    const g = try kit.classGraph("classDiagram\nnote \"first\"\nclass A\nnote for B \"on B\"\nA --> B\nnote \"last\"");
    try expectRows("A 1; B 3; `note0` 0; `note1` 2; `note2` 4", g.nodes, "raw_id named");
}
