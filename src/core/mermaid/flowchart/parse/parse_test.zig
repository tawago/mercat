const std = @import("std");
const kit = @import("../../kit_test.zig");
const rows = @import("../../rows_test.zig");
const sg = @import("../../engine/sem_graph.zig");
const parser = @import("../parse.zig");
const token = @import("token.zig");
const builder = @import("builder.zig");

const t = std.testing;
const expectRows = rows.expectRows;
const Scanner = token.Scanner;

fn parse(src: []const u8) !sg.SemGraph {
    return parser.parse(kit.arena(), src);
}

fn line(text: []const u8) !sg.SemGraph {
    return parse(try std.fmt.allocPrint(kit.arena(), "flowchart TD\n{s}\n", .{text}));
}

fn tokens(src: []const u8) ![]const u8 {
    const a = kit.arena();
    var out: std.ArrayList([]const u8) = .empty;
    var sc: Scanner = .{ .src = src };
    while (true) {
        const tok = sc.next();
        try out.append(a, switch (tok.kind) {
            .eof => return std.mem.join(a, " ", out.items),
            .newline => "newline",
            .link => try std.fmt.allocPrint(a, "link:{s}:{s}", .{ tok.text, try rows.rows(&[_]token.Link{tok.link.?}, "kind from to label") }),
            else => try std.fmt.allocPrint(a, "{s}:{s}", .{ @tagName(tok.kind), tok.text }),
        });
    }
}

fn expectTokens(cases: []const [2][]const u8) !void {
    for (cases) |c| try t.expectEqualStrings(c[1], try tokens(c[0]));
}

test "words, strings, brackets and punctuation; a comment runs to the end of its line; identifier may start with digit" {
    defer @import("../../kit_test.zig").reset();
    try expectTokens(&.{
        .{ "ab_1 \"q r\" [x]\r\n>| %% note", "id:ab_1 string:q r open:[ id:x close:] newline open:> pipe:|" },
        .{ "a %% c ; | x\nb", "id:a newline id:b" },
        .{ "1A 2B_3", "id:1A id:2B_3" },
    });
}

test "a string stops at the closing quote or the end of the line" {
    defer @import("../../kit_test.zig").reset();
    try expectTokens(&.{.{ "\"open\nnext", "string:open newline id:next" }});
}

test "a byte outside the word set is one other token" {
    defer @import("../../kit_test.zig").reset();
    try expectTokens(&.{.{ "\xc3\xa9", "other:\xc3 other:\xa9" }});
}

test "leading '>' lexes as open, not an edge/arrow char" {
    defer @import("../../kit_test.zig").reset();
    try expectTokens(&.{.{ ">Foo]", "open:> id:Foo close:]" }});
}

test "CRLF normalises to a single newline token and a lone CR emits one" {
    defer @import("../../kit_test.zig").reset();
    try expectTokens(&.{ .{ "A\r\nB", "id:A newline id:B" }, .{ "A\rB", "id:A newline id:B" } });
}

test "inline edge label keeps an embedded dash intact; a tight label reads on dotted, solid and thick edges" {
    defer @import("../../kit_test.zig").reset();
    try expectTokens(&.{
        .{ "A -- pre-check --> B\n", "id:A link:-- pre-check -->:solid none filled pre-check id:B newline" },
        .{ "A -.narrates.-> B\n", "id:A link:-.narrates.->:dotted none filled narrates id:B newline" },
        .{ "A -.captured as-we-build.-> B", "id:A link:-.captured as-we-build.->:dotted none filled captured as-we-build id:B" },
        .{ "A --text--> B", "id:A link:--text-->:solid none filled text id:B" },
        .{ "A ==text==> B", "id:A link:==text==>:thick none filled text id:B" },
        .{ "A -.ok.-> B\n", "id:A link:-.ok.->:dotted none filled ok id:B newline" },
        .{ "A -.x.- B\n", "id:A link:-.x.-:dotted none none x id:B newline" },
        .{ "A --B\n", "id:A other:- other:- id:B newline" },
        .{ "A --|text| B\n", "id:A other:- other:- pipe:| id:text pipe:| id:B newline" },
    });
}

test "glued o/x on a complete run is an arrow end whatever follows" {
    defer @import("../../kit_test.zig").reset();
    try expectTokens(&.{
        .{ "A --ok--> B\n", "id:A link:--o:solid none circle - id:k link:-->:solid none filled - id:B newline" },
        .{ "A --x1--> B\n", "id:A link:--x:solid none cross - id:1 link:-->:solid none filled - id:B newline" },
        .{ "A --oops--> B\n", "id:A link:--o:solid none circle - id:ops link:-->:solid none filled - id:B newline" },
        .{ "A ==ok==> B\n", "id:A link:==o:thick none circle - id:k link:==>:thick none filled - id:B newline" },
        .{ "A ----ok----> B\n", "id:A link:----o:solid none circle - id:k link:---->:solid none filled - id:B newline" },
        .{ "A --oB[label] --> C\n", "id:A link:--o:solid none circle - id:B open:[ id:label close:] link:-->:solid none filled - id:C newline" },
        .{ "A--oB-->C\n", "id:A link:--o:solid none circle - id:B link:-->:solid none filled - id:C newline" },
        .{ "A--xB-->C\n", "id:A link:--x:solid none cross - id:B link:-->:solid none filled - id:C newline" },
        .{ "A-.-oB-.->C\n", "id:A link:-.-o:dotted none circle - id:B link:-.->:dotted none filled - id:C newline" },
        .{ "A==oB==>C\n", "id:A link:==o:thick none circle - id:B link:==>:thick none filled - id:C newline" },
        .{ "A --oB --> C\n", "id:A link:--o:solid none circle - id:B link:-->:solid none filled - id:C newline" },
        .{ "A --oB; C --> D\n", "id:A link:--o:solid none circle - id:B semicolon:; id:C link:-->:solid none filled - id:D newline" },
        .{ "A --o|t| B\n", "id:A link:--o:solid none circle - pipe:| id:t pipe:| id:B newline" },
        .{ "A --o B\n", "id:A link:--o:solid none circle - id:B newline" },
        .{ "A --x B\n", "id:A link:--x:solid none cross - id:B newline" },
        .{ "A --oB\n", "id:A link:--o:solid none circle - id:B newline" },
        .{ "A -.-o B\n", "id:A link:-.-o:dotted none circle - id:B newline" },
    });
}

test "leading '<' on an edge requires -/=/~ or the link read bails" {
    defer @import("../../kit_test.zig").reset();
    try expectTokens(&.{ .{ "A <--> B", "id:A link:<-->:solid filled filled - id:B" }, .{ "A <xyz", "id:A other:< id:xyz" } });
}

test "leading o/x is an edge marker only when glued to a connector" {
    defer @import("../../kit_test.zig").reset();
    try expectTokens(&.{
        .{ "order --> next", "id:order link:-->:solid none filled - id:next" },
        .{ "x --> y", "id:x link:-->:solid none filled - id:y" },
        .{ "o --> p", "id:o link:-->:solid none filled - id:p" },
    });
}

test "both ends of a link read from its text; double-ended markers lex as one link; directions classify" {
    defer @import("../../kit_test.zig").reset();
    try expectTokens(&.{
        .{ "-->", "link:-->:solid none filled -" },
        .{ "---", "link:---:solid none none -" },
        .{ "<-->", "link:<-->:solid filled filled -" },
        .{ "<--", "link:<--:solid filled none -" },
        .{ "~~~", "link:~~~:invisible none none -" },
        .{ "-- yes -->", "link:-- yes -->:solid none filled yes" },
        .{ "-. maybe .-", "link:-. maybe .-:dotted none none maybe" },
        .{ "o--o", "link:o--o:solid circle circle -" },
        .{ "x--x", "link:x--x:solid cross cross -" },
        .{ "x==x", "link:x==x:thick cross cross -" },
        .{ "o-.-o", "link:o-.-o:dotted circle circle -" },
        .{ "graph TB", "header:graph dir:TB" },
    });
    for ([_]struct { []const u8, sg.Direction }{ .{ "LR", .LR }, .{ "BT", .BT }, .{ "RL", .RL }, .{ "TB", .TD }, .{ "TD", .TD } }) |c| {
        try t.expectEqual(c[1], (try parse(try std.fmt.allocPrint(kit.arena(), "graph {s}\n", .{c[0]}))).direction);
    }
}

test "keywords are words that are not followed by more word bytes" {
    defer @import("../../kit_test.zig").reset();
    try expectTokens(&.{
        .{ "end endx subgraph subgraphs class classDef classdef direction", "end:end id:endx subgraph:subgraph id:subgraphs class:class class_def:classDef class_def:classdef direction:direction" },
        .{ "flowchart graph Graph", "header:flowchart header:graph id:Graph" },
    });
}

test "a raw span stops at the end of the line and leaves it" {
    defer @import("../../kit_test.zig").reset();
    var sc: Scanner = .{ .src = "abc\nd]" };
    try t.expectEqualStrings("abc", sc.rawUntil("]", false));
    try t.expectEqual('\n', sc.at(0));
}

test "a raw span with a string terminator skips the terminator; unterminated, it skips past the line end" {
    defer @import("../../kit_test.zig").reset();
    var sc: Scanner = .{ .src = "a]b]]c" };
    try t.expectEqualStrings("a]b", sc.rawUntil("]]", true));
    try t.expectEqualStrings("c", sc.src[sc.pos..]);
    sc = .{ .src = "ab\ncd" };
    try t.expectEqualStrings("ab", sc.rawUntil("))", true));
    try t.expectEqual(4, sc.pos);
}

test "skipping the rest of a line stops at a semicolon, quoted or not, and at a newline" {
    defer @import("../../kit_test.zig").reset();
    var sc: Scanner = .{ .src = "fill:#f \"a;b\"; next\nmore" };
    for ([_]usize{ 10, 13, 19, 24 }) |stop| {
        _ = sc.until("\n;");
        try t.expectEqual(stop, sc.pos);
        sc.skip(1);
    }
}

test "unquote trims blanks and one matching pair of quotes" {
    defer @import("../../kit_test.zig").reset();
    for ([_][2][]const u8{ .{ "  \"a b\" \r", "a b" }, .{ "'a b'", "a b" }, .{ "\"a'", "\"a'" }, .{ "\"", "\"" } }) |c| try t.expectEqualStrings(c[1], token.unquote(c[0]));
}

test "the stroke is found among the other properties, three hex digits expand, blanks, upper case and !important are read; widths, dashes, malformed and named colours give none" {
    defer @import("../../kit_test.zig").reset();
    for ([_][2][]const u8{
        .{ "fill:#fff,stroke:#123456,color:#000", "#123456" },
        .{ "stroke:#abc", "#aabbcc" },
        .{ "stroke-width:2px,stroke-dasharray:5 5", "-" },
        .{ "  stroke : #FF00AB ; ", "#ff00ab" },
        .{ "stroke:#f00 !important,fill:#fff", "#ff0000" },
        .{ "stroke:#f00!important", "#ff0000" },
        .{ "stroke:#12", "-" },
        .{ "stroke:#ggg", "-" },
        .{ "stroke:red", "-" },
        .{ "stroke:", "-" },
        .{ "stroke:#1234567", "-" },
    }) |c| try rows.expectText(c[1], builder.strokeOf(c[0]));
}

test "linkProps drops a leading interpolate curve and nothing else" {
    defer @import("../../kit_test.zig").reset();
    for ([_][2][]const u8{
        .{ " interpolate basis stroke:#f00", " stroke:#f00" },
        .{ " interpolate linear", "" },
        .{ " interpolated:#f00", " interpolated:#f00" },
        .{ " stroke:#f00", " stroke:#f00" },
    }) |c| try t.expectEqualStrings(c[1], builder.linkProps(c[0]));
}

test "empty graph" {
    defer @import("../../kit_test.zig").reset();
    var g = try parser.parse(t.allocator, "flowchart TD\n");
    defer g.deinit(t.allocator);
    try t.expectEqual(.TD, g.direction);
    try t.expectEqual(0, g.nodes.len + g.edges.len);
}

test "single edge implicit nodes" {
    defer @import("../../kit_test.zig").reset();
    const g = try line("A --> B");
    try expectRows("A; B", g.nodes, "raw_id");
    try expectRows("0 1 solid none filled -", g.edges, "from to kind arrow_from arrow_to label");
}

test "all shapes" {
    defer @import("../../kit_test.zig").reset();
    const g = try parse("flowchart LR\nA[rect]\nB(round)\nC((circle))\nD[[sub]]\nE[(cyl)]\nF([stad])\nG{rhom}\nH{{hex}}\nI>asym]\nJ[/par/]\nK[\\paralt\\]\nL[/trap\\]\nM[\\trapalt/]\nS(((Start)))\nN[]\n");
    try expectRows("rect rect; round round; circle circle; sub subroutine; cyl cylinder; stad stadium; rhom rhombus; hex hexagon; asym asymmetric_right; par parallelogram; " ++
        "paralt parallelogram_alt; trap trapezoid; trapalt trapezoid_alt; Start double_circle; N rect", g.nodes, "label shape");
}

test "subgraph with members" {
    defer @import("../../kit_test.zig").reset();
    const g = try line("subgraph S [Title]\n  A --> B\nend");
    try expectRows("S Title [0,1]", g.clusters, "raw_id label members");
    try expectRows("0; 0", g.nodes, "cluster");
}

test "edge labels: pipe, inline, dotted and thick inline, quoted, empty pipe; bare links carry none" {
    defer @import("../../kit_test.zig").reset();
    for ([_][2][]const u8{
        .{ "A -->|yes| B", "solid yes" },
        .{ "A -- Yes --> B", "solid Yes" },
        .{ "A -. retry .-> B", "dotted retry" },
        .{ "A == go ==> B", "thick go" },
        .{ "A -->|\"pass: in range\"| B", "solid pass: in range" },
        .{ "A -->|| B", "solid " },
        .{ "A --- B", "solid -" },
        .{ "A -.-> B", "dotted -" },
        .{ "A ==> B", "thick -" },
    }) |c| {
        const g = try line(c[0]);
        try t.expectEqual(2, g.nodes.len);
        try expectRows(c[1], g.edges, "kind label");
    }
}

test "edge variants" {
    defer @import("../../kit_test.zig").reset();
    try expectRows("solid; solid; dotted; thick; invisible", (try line("A --> B\nB --- C\nC -.-> D\nD ==> E\nE ~~~ F")).edges, "kind");
}

test "double-ended circle/cross edge builds one edge, no phantom node" {
    defer @import("../../kit_test.zig").reset();
    for ([_][2][]const u8{ .{ "A o--o B", "solid circle circle" }, .{ "A x--x B", "solid cross cross" } }) |c| {
        const g = try line(c[0]);
        try t.expectEqual(2, g.nodes.len);
        try expectRows(c[1], g.edges, "kind arrow_from arrow_to");
    }
}

test "a style definition names no node and a class line declares the nodes it lists" {
    defer @import("../../kit_test.zig").reset();
    const g = try line("classDef red fill:#f00,stroke:#000\nA --> B\nclass A,C red");
    try expectRows("A #000000; B -; C #000000", g.nodes, "raw_id outline");
    try t.expectEqual(1, g.edges.len);
    try t.expectEqual(0, g.skipped_lines);
}

test "a class line without a class name declares nothing" {
    defer @import("../../kit_test.zig").reset();
    const g = try line("class A,B\nclass C\nA --> D");
    try expectRows("A; D", g.nodes, "raw_id");
    try t.expectEqual(0, g.skipped_lines);
}

test "a style definition reads to the semicolon and no further" {
    defer @import("../../kit_test.zig").reset();
    const g = try line("classDef red stroke:#f00; A:::red --> B");
    try expectRows("A #ff0000; B -", g.nodes, "raw_id outline");
    try t.expectEqual(1, g.edges.len);
}

test "a class suffix attaches the class and leaves the node's shape and label" {
    defer @import("../../kit_test.zig").reset();
    const g = try line("A:::warn --> B[Bee]:::ok\nclassDef ok stroke:#0f0");
    try expectRows("A A -; B Bee #00ff00", g.nodes, "raw_id label outline");
    try t.expectEqual(1, g.edges.len);
    try t.expectEqual(0, g.skipped_lines);
}

test "multi-word and quoted label; a quoted label with brackets and operators is opaque" {
    defer @import("../../kit_test.zig").reset();
    try expectRows("Hello world; q t", (try line("A[Hello world] --> B[\"q t\"]")).nodes, "label");
    const g = try line("T[\"Apply Scale[0..100] & Round()\"]\nC{\"if v > 0.5 && v < 9.5\"}");
    try expectRows("Apply Scale[0..100] & Round() rect; if v > 0.5 && v < 9.5 rhombus", g.nodes, "label shape");
}

test "cluster endpoints desugar to representative members" {
    defer @import("../../kit_test.zig").reset();
    const g = try line("subgraph Source\n  A --> B\nend\nsubgraph Target\n  C --> D\nend\nSource --> Target");
    try expectRows("A; B; C; D", g.nodes, "raw_id");
    try expectRows("0 1; 2 3; 1 2", g.edges, "from to");
}

test "ampersand both sides: cross-product with shapes and edge label, numbered source-major" {
    defer @import("../../kit_test.zig").reset();
    const g = try line("A[Start] & B((Hub)) -->|go| C & D{End?}\nlinkStyle 1 stroke:#abc");
    try expectRows("A Start rect; B Hub circle; C C rect; D End? rhombus", g.nodes, "raw_id label shape");
    try expectRows("0 2 go; 0 3 go; 1 2 go; 1 3 go", g.edges, "from to label");
    try rows.expectText("[-,#aabbcc,-,-]", g.edge_colours);
}

test "ampersand chaining: targets become next hop's sources" {
    defer @import("../../kit_test.zig").reset();
    try expectRows("0 1; 0 2; 1 3; 2 3", (try line("A --> B & C --> D")).edges, "from to");
}

test "skippable directives are consumed without effect" {
    defer @import("../../kit_test.zig").reset();
    const g = try line("A --> B\nclick A \"https://example.com/x\" \"Open docs\"\nstyle A fill:#eef\nlinkStyle 0 stroke:#888,stroke-width:2px\ncall callbackFn()\nB --> C");
    try expectRows("A -; B -; C -", g.nodes, "raw_id outline");
    try rows.expectText("[#888888,-]", g.edge_colours);
    try t.expectEqual(0, g.skipped_lines);
}

test "style beats a class, and the last attached class with a stroke wins" {
    defer @import("../../kit_test.zig").reset();
    const g = try line("A --> B --> C\nclass A,B one\nclass B,C two\nclass C plain\nstyle A stroke:#00f\nclassDef one stroke:#100\nclassDef two stroke:#200\nclassDef plain fill:#fff");
    try expectRows("#0000ff; #220000; #220000", g.nodes, "outline");
}

test "classDef default lies under every node's classes, and classDef node over it" {
    defer @import("../../kit_test.zig").reset();
    const under = try line("A --> B:::x --> C:::y\nclassDef default stroke:#111\nclassDef x fill:#fff\nclassDef y stroke:#222");
    try expectRows("#111111; #111111; #222222", under.nodes, "outline");
    const over = try line("A --> B:::y\nclassDef node stroke:#333\nclassDef default stroke:#111\nclassDef y stroke:#222");
    try expectRows("#333333; #222222", over.nodes, "outline");
}

test "a skipped line attaches no class" {
    defer @import("../../kit_test.zig").reset();
    const g = try line("A --> B\nB:::red C:::red\nclassDef red stroke:#f00");
    try t.expectEqual(1, g.skipped_lines);
    try expectRows("-; -", g.nodes, "outline");
}

test "one classDef line defines every class it lists; a redefinition with no stroke keeps the earlier one" {
    defer @import("../../kit_test.zig").reset();
    try expectRows("#112233; #112233", (try line("A:::a --> B:::b\nclassDef a,b stroke:#123")).nodes, "outline");
    const g = try line("classDef red stroke:#f00\nclassDef red fill:#0f0\nclassDef blue stroke:#00f\nclassDef blue stroke:#0f0\nA:::red --> B:::blue");
    try expectRows("#ff0000; #00ff00", g.nodes, "outline");
}

test "style names no node of its own" {
    defer @import("../../kit_test.zig").reset();
    try expectRows("A; B", (try line("A --> B\nstyle Z stroke:#123")).nodes, "raw_id");
}

test "linkStyle colours edges by declaration order, over the default, and reads past an interpolate curve" {
    defer @import("../../kit_test.zig").reset();
    const g = try line("linkStyle 0,2 stroke:#f00\nA --> B --> C\nC --> D\nlinkStyle default stroke:#0f0\nlinkStyle 9 stroke:#00f\nlinkStyle 1 stroke-width:4px");
    try rows.expectText("[#ff0000,#00ff00,#ff0000]", g.edge_colours);
    try rows.expectText("[#ff0000,-]", (try line("A --> B --> C\nlinkStyle 0 interpolate basis stroke:#f00\nlinkStyle default interpolate linear")).edge_colours);
    try t.expectEqual(0, (try line("A --> B\nclassDef x stroke:#fff")).edge_colours.len);
}

test "line recovery: bad non-edge line is dropped, rest renders" {
    defer @import("../../kit_test.zig").reset();
    const g = try line("A --> B\nC[x] D\nE --> F");
    try expectRows("A; B; E; F", g.nodes, "raw_id");
    try expectRows("0 1; 2 3", g.edges, "from to");
    try t.expectEqual(1, g.skipped_lines);
}

test "empty clusters are pruned: a node keeps its first cluster, a parent survives through a kept child, no reference dangles" {
    defer @import("../../kit_test.zig").reset();
    const g = try line("subgraph First\n  L --- M\nend\nsubgraph Second\n  L --- M\nend\nsubgraph Third\nend\nsubgraph Outer\n  subgraph Hollow\n  end\n  subgraph Inner\n    A --> B\n  end\nend");
    try expectRows("First - [0,1] []; Outer - [] [2]; Inner 1 [2,3] []", g.clusters, "raw_id parent members sub_clusters");
    try expectRows("L 0; M 0; A 2; B 2", g.nodes, "raw_id cluster");
    try t.expectEqual(3, g.edges.len);
}

test "cluster id node declarations still create ordinary nodes" {
    defer @import("../../kit_test.zig").reset();
    try expectRows("A A 0; S Standalone -", (try line("subgraph S\n  A\nend\nS[Standalone]")).nodes, "raw_id label cluster");
}

test "a subgraph endpoint is read against the edges of its own line" {
    defer @import("../../kit_test.zig").reset();
    try expectRows("1 0; 0 1", (try line("subgraph S\na\nb\nend\nb --> a --> S")).edges, "from to");
}

test "a skipped line leaves no link behind for a later subgraph endpoint, and drops the nodes and edges it added" {
    defer @import("../../kit_test.zig").reset();
    const g = try line("subgraph S\na\nb\nb[x;style] --> a c\ne\nend\nz --> S");
    try t.expectEqual(1, g.skipped_lines);
    try expectRows("a 0; b 0; e 0; z -", g.nodes, "raw_id cluster");
    try expectRows("3 0", g.edges, "from to");
    try expectRows("[0,1,2]", g.clusters, "members");
}

test "a node that existed before a skipped line keeps the shape the line gave it" {
    defer @import("../../kit_test.zig").reset();
    const g = try line("a\na((kept)) b");
    try t.expectEqual(1, g.skipped_lines);
    try expectRows("a kept circle", g.nodes, "raw_id label shape");
}

test "a subgraph endpoint stands for a member of a subgraph nested in it; a repeated id is the latest subgraph" {
    defer @import("../../kit_test.zig").reset();
    try expectRows("0 1", (try line("subgraph Outer\nsubgraph Inner\nx\nend\nend\nOuter --> y")).edges, "from to");
    try expectRows("1 2", (try line("subgraph S\na\nend\nsubgraph S\nb\nend\nS --> x")).edges, "from to");
}

test "a source stands for the last member with no edge to another member, a target for the first" {
    defer @import("../../kit_test.zig").reset();
    try expectRows("0 1; 1 2; 3 0", (try line("subgraph S\na --> b\nend\nS --> x\ny --> S")).edges, "from to");
    try expectRows("2 3; 4 0", (try line("subgraph S\na\nb\nc\nend\nS --> x\ny --> S")).edges, "from to");
}

test "an edge that leaves the subgraph does not count as an edge to a member" {
    defer @import("../../kit_test.zig").reset();
    try expectRows("1 0; 0 2; 2 1; 0 3; 4 1", (try line("subgraph S\na\nb\nend\nb --> a\na --> x\nx --> b\nS --> p\nq --> S")).edges, "from to");
}

test "an edge between members of a nested subgraph counts in every enclosing subgraph" {
    defer @import("../../kit_test.zig").reset();
    const g = try line("subgraph outer\nsubgraph left\na\nb\nend\nsubgraph right\nc\nend\nend\na --> b\nb --> c\nouter --> p\nleft --> q\nr --> outer\ns --> right");
    try expectRows("0 1; 1 2; 2 3; 1 4; 5 0; 6 2", g.edges, "from to");
}

test "a subgraph still open counts the members of the subgraphs opened inside it" {
    defer @import("../../kit_test.zig").reset();
    const g = try line("subgraph outer\nsubgraph inner\na\nend\nouter --> p\nsubgraph next\nb\nouter --> q\ninner --> r\nend\nend");
    try expectRows("0 1; 2 3; 0 4", g.edges, "from to");
}

test "a subgraph with no node yet is not an endpoint" {
    defer @import("../../kit_test.zig").reset();
    try t.expectError(error.InvalidNode, line("subgraph S\nend\nS --> a"));
    const g = try line("subgraph S\nend\nS & a\nb --> c");
    try t.expectEqual(1, g.skipped_lines);
    try t.expectEqual(1, g.edges.len);
}

test "parse errors: a bad edge line, a failing line with a link operator, an unterminated subgraph, a bad direction" {
    defer @import("../../kit_test.zig").reset();
    for ([_]struct { []const u8, anyerror }{
        .{ "flowchart TD\nX --> Y\nA --> --> B\n", error.InvalidNode },
        .{ "graph TD\nA --> B C\n", error.UnexpectedToken },
        .{ "graph TD\nsubgraph S\nA --> B\n", error.UnterminatedSubgraph },
        .{ "graph XY\nA --> B\n", error.InvalidDirection },
    }) |c| try t.expectError(c[1], parse(c[0]));
}

test "a stray end outside any subgraph is ignored" {
    defer @import("../../kit_test.zig").reset();
    try t.expectEqual(1, (try line("end\nA --> B")).edges.len);
}

test "a direction line sets the direction of the open subgraph only" {
    defer @import("../../kit_test.zig").reset();
    const g = try line("direction LR\nsubgraph S\ndirection BT\nA --> B\nend");
    try t.expectEqual(.TD, g.direction);
    try expectRows("BT", g.clusters, "direction");
}

test "line breaks in labels become label line breaks" {
    defer @import("../../kit_test.zig").reset();
    const g = try line("A[one<br>two] -->|x<br/>y| B\nsubgraph S [top\\nbottom]\nC\nend");
    try expectRows("one↵two; B; C", g.nodes, "label");
    try expectRows("x↵y", g.edges, "label");
    try expectRows("top↵bottom", g.clusters, "label");
}

test "nesting depth is bounded only by memory" {
    defer @import("../../kit_test.zig").reset();
    const depth = 100_000;
    var src: std.ArrayList(u8) = .empty;
    try src.appendSlice(kit.arena(), "graph TD\n");
    for (0..depth) |_| try src.appendSlice(kit.arena(), "subgraph s\n");
    try src.appendSlice(kit.arena(), "a --> b\n");
    for (0..depth) |_| try src.appendSlice(kit.arena(), "end\n");
    var g = try parser.parse(t.allocator, src.items);
    defer g.deinit(t.allocator);
    try t.expectEqual(depth, g.clusters.len);
    try t.expectEqual(depth - 1, g.nodes[1].cluster);
}

test "each node keeps the place where the source first names it, though a later line names it again" {
    defer @import("../../kit_test.zig").reset();
    try expectRows("b 0; a 1; c 2", (try line("  subgraph S\n    b\n  end\n  a --> b\n  c --> a")).nodes, "raw_id named");
}
