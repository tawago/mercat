const std = @import("std");
const kit = @import("../kit_test.zig");
const prim = @import("prim");
const render = @import("render.zig");
const check = @import("../check.zig");
const candidates = @import("../engine/candidates.zig");
const validate = @import("../engine/layout/validate.zig");
const entry = @import("../engine/render.zig");
const select = @import("../engine/select.zig");
const ink_faults = @import("../engine/raster/ink_faults.zig");
const sg = @import("../engine/sem_graph.zig");
const sketch = @import("../engine/sketch.zig");

const t = std.testing;

fn flat(source: []const u8, width: u32) ![]const u8 {
    std.testing.log_level = .err;
    const result = try render.render(kit.arena(), source, .{ .max_width = width });
    try t.expect(!result.is_fallback);
    const out = try kit.arena().dupe(u8, std.mem.trimEnd(u8, result.output, "\n"));
    std.mem.replaceScalar(u8, out, '\n', '/');
    return out;
}

fn holds(drawn: []const u8, claim: []const u8) !bool {
    if (claim[0] == '=') return std.mem.eql(u8, drawn, claim[1..]);
    if (std.mem.indexOf(u8, claim, "×")) |x| {
        return std.mem.count(u8, drawn, claim[x + 2 ..]) == try std.fmt.parseInt(usize, claim[0..x], 10);
    }
    const grid = try kit.Grid.of(try std.mem.replaceOwned(u8, kit.arena(), drawn, "/", "\n"));
    const part = try kit.Grid.of(try std.mem.replaceOwned(u8, kit.arena(), claim, "/", "\n"));
    for (grid.rows, 0..) |row, y| for (0..row.len) |x| {
        const fits = for (part.rows, 0..) |want, dy| {
            for (want, 0..) |cp, dx| {
                if (grid.at(x + dx, y + dy) != cp) break;
            } else continue;
            break false;
        } else true;
        if (fits) return true;
    };
    return false;
}

fn expectClaims(drawn: []const u8, claims: []const []const u8) !void {
    for (claims) |claim| if (!try holds(drawn, claim)) {
        std.debug.print("claim not met: {s}\nin:\n{s}\n", .{ claim, try std.mem.replaceOwned(u8, kit.arena(), drawn, "/", "\n") });
        return error.ClaimNotMet;
    };
}

fn chosenSketch(source: []const u8, width: u32) !sketch.Sketch {
    const g = try kit.classGraph(source);
    const list = try candidates.list(kit.arena(), g, width);
    return list[try candidates.choose(kit.arena(), g, list, .bridge)].sketch;
}

fn expectDrawn(source: []const u8, width: u32, claims: []const []const u8) !void {
    const drawn = try flat(source, width);
    try expectClaims(drawn, claims);
    const text = try std.mem.replaceOwned(u8, kit.arena(), drawn, "/", "\n");
    try t.expectEqual(check.Verdict.faithful, (try kit.judge(check, try kit.classGraph(source), text)).verdict);
    try t.expectEqual(0, validate.portsOnRules(try chosenSketch(source, width)));
}

fn expectFramed(source: []const u8, width: u32, claims: []const []const u8) !void {
    try expectDrawn(source, width, claims);
    const chosen = try chosenSketch(source, width);
    try t.expectEqual(0, validate.interiorCrossings(chosen));
    var ports: std.ArrayList(sketch.Port) = .empty;
    for (chosen.edges) |e| for ([2]sketch.Port{ e.port_from, e.port_to }) |p| {
        for (ports.items) |q| try t.expect(!q.eql(p));
        try ports.append(kit.arena(), p);
    };
}

fn settle(source: []const u8, width: u32) !select.Settled {
    return select.settle(kit.arena(), try kit.classGraph(source), width, .bridge);
}

fn omitted(s: select.Settled) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(kit.arena());
    try entry.writeOmissions(&out.writer, s.graph, s.chosen.cand.sketch, s.chosen.report.label_plan);
    return out.written();
}

fn meets(s: select.Settled) !u32 {
    const keys = try kit.arena().alloc(?u8, s.graph.edges.len);
    for (s.graph.edges, keys) |e, *k| k.* = e.share_key;
    return ink_faults.meets(kit.arena(), s.chosen.cand.sketch, keys);
}

fn expectClipped(source: []const u8, width: u32) !void {
    try t.expect((try render.render(kit.arena(), source, .{ .max_width = width })).clipped);
}

fn expectChosen(source: []const u8, width: u32, direction: sg.Direction) !void {
    const chosen = try chosenSketch(source, width);
    try t.expectEqual(direction, chosen.direction);
    try t.expect(chosen.bbox.w <= width);
    for (chosen.edges) |e| try t.expect(e.routed());
    try t.expect(!(try render.render(kit.arena(), source, .{ .max_width = width })).clipped);
}

test "a single class shows its stereotype, name, attributes and operations" {
    defer @import("../kit_test.zig").reset();
    try expectDrawn("classDiagram\nclass Account {\n<<entity>>\n+String owner\n-List~Txn~ history\n+deposit(amount) bool\n#audit()$ void\n}", 80, &.{
        "│       «entity»/│        Account/├────────/│ +String owner/│ -List<Txn> history/├────────/│ +deposit(amount) bool/│ #audit()$ void/└────────",
    });
}

test "a class with operations only shows a blank attribute compartment above them" {
    defer @import("../kit_test.zig").reset();
    try expectDrawn("classDiagram\nclass Runner {\n+run() void\n}\nclass Plain", 80, &.{ "│   Runner    │/├─────────────┤/│             │/├─────────────┤/│ +run() void │", "│ Plain │/└───────┘" });
}

test "an inheritance fan meets its parent under one hollow triangle" {
    defer @import("../kit_test.zig").reset();
    try expectDrawn("classDiagram\nShape <|-- Circle\nShape <|-- Square\nShape <|-- Star", 80, &.{ "1×△", "│ Shape │/└───────┘/    △/    │/────┴┬" });
}

test "composition and aggregation draw filled and hollow diamonds at the whole" {
    defer @import("../kit_test.zig").reset();
    try expectDrawn("classDiagram\nCar *-- Engine\nCar o-- Driver", 80, &.{"│ Car │/└─────┘/  ◆ ◇/──┘ └──"});
}

test "dashed association and dependency keep their line and head" {
    defer @import("../kit_test.zig").reset();
    try expectDrawn("classDiagram\nClient ..> Api : calls\nClient .. Log\nApi --> Store", 80, &.{ "  calls/    ┊/    ▼/ ┌─────┐/ │ Api │", "   ┊/┌──┴──┐/│ Log │", "│ Api │/└──┬──┘/   │/   ▼" });
}

test "a two-way relation, a self loop and a label" {
    defer @import("../kit_test.zig").reset();
    try expectDrawn("classDiagram\nParent <--> Child : family\nChild --> Child : next", 80, &.{ "│ Parent │◀─family─▶│ Child │", "     │ ▲/next │ │/     └─┘" });
}

test "a self loop on a top-row class rises above it, clear of a class beside it" {
    defer @import("../kit_test.zig").reset();
    try expectDrawn("classDiagram\nNode --> Node : next\nNode --> B\nA --> B", 60, &.{"    ┌─next─┐/    │      │/    ▼      │/┌──────┐   │┌───┐/│ Node ├───┘│ A │"});
}

test "left-right: a port moves off the separator row at the east midpoint" {
    defer @import("../kit_test.zig").reset();
    try expectDrawn("classDiagram\ndirection LR\nclass Order {\n+total int\n+pay()\n+ship()\n+close()\n}\nOrder --> Invoice", 80, &.{"├────────────┤ ┌─▶│ Invoice │/│ +pay()     ├─┘"});
}

test "bottom-up: the parent stands below its child" {
    defer @import("../kit_test.zig").reset();
    try expectDrawn("classDiagram\ndirection BT\nclass Animal {\n+String name\n+eat() void\n}\nAnimal <|-- Dog", 80, &.{"│ Dog │/└──┬──┘/   │/   ▽/───────/Animal"});
}

test "wide, backticked and generic names" {
    defer @import("../kit_test.zig").reset();
    try expectDrawn("classDiagram\nclass 顧客 {\n+名前 String\n}\n顧客 --> `Order Line`\n`Order Line` --> Box~T~", 80, &.{ "│     顧客     │", "│ +名前 String │", "│ Order Line │", "│ Box<T> │" });
}

test "a class name breaks at its spaces when the width is short" {
    defer @import("../kit_test.zig").reset();
    try expectDrawn("classDiagram\nclass `Order Line Price Adjustment` {\n+x int\n}", 20, &.{
        "=┌──────────────────┐/│ Order Line Price │/│    Adjustment    │/├──────────────────┤/│ +x int           │/├──────────────────┤/│                  │/└──────────────────┘",
    });
}

test "a class with no features keeps a name with no space whole and reports the clip" {
    defer @import("../kit_test.zig").reset();
    const source = "classDiagram\nclass VeryLongClassNameWithoutAnySpaces";
    try expectDrawn(source, 30, &.{"=┌────────────────────────────»/│VeryLongClassNameWithoutAnyS»/└────────────────────────────»"});
    try expectClipped(source, 30);
}

test "a feature wider than the width is clipped and reported, never broken" {
    defer @import("../kit_test.zig").reset();
    const source = "classDiagram\nclass Bean {\n+setTransactionInterceptorChain(Config c) void\n}";
    try expectDrawn(source, 30, &.{"=┌────────────────────────────»/│                     Bean   »/├────────────────────────────»/│                            »/├────────────────────────────»/│+setTransactionInterceptorCh»/└────────────────────────────»"});
    try expectClipped(source, 30);
}

test "two decorated ends keep a run cell between them in every rung" {
    defer @import("../kit_test.zig").reset();
    const a = kit.arena();
    const ends = [_]u21{ '△', '▷', '▽', '◁', '▲', '▶', '▼', '◀', '◆', '◇', '○' };
    for ([_][]const u8{ "A <|--|> B", "A *--* B", "A <--> B", "A o--|> B" }) |rel| for ([_][]const u8{ "", "direction LR\n" }) |dir| {
        const g = try kit.classGraph(try std.fmt.allocPrint(a, "classDiagram\n{s}{s}\n", .{ dir, rel }));
        for (try candidates.list(a, g, 80)) |c| {
            try t.expect(candidates.routes(c));
            const rows = (try kit.Grid.of((try candidates.draw(a, c, .bridge)).text)).rows;
            var count: usize = 0;
            for (rows, 0..) |row, y| for (row, 0..) |cp, x| {
                if (std.mem.indexOfScalar(u21, &ends, cp) == null) continue;
                count += 1;
                if (x + 1 < row.len) try t.expect(std.mem.indexOfScalar(u21, &ends, row[x + 1]) == null);
                if (y + 1 < rows.len and x < rows[y + 1].len) try t.expect(std.mem.indexOfScalar(u21, &ends, rows[y + 1][x]) == null);
            };
            try t.expectEqual(2, count);
        }
    };
}

test "notes draw as rounded boxes; a class's note hangs on a dashed line with no head" {
    defer @import("../kit_test.zig").reset();
    try expectDrawn("classDiagram\nnote \"Totals in cents\"\nInvoice --> Refund\nnote for Invoice \"Issued once<br>never edited\"", 60, &.{
        "╭─────────────────╮/│ Totals in cents │/╰─────────────────╯",
        "        ┊/        ┊/╭───────┴──────╮/│ Issued once  │/│ never edited │/╰──────────────╯",
        "1×▼",
    });
}

test "a long note breaks at more of its spaces before the drawing is clipped" {
    defer @import("../kit_test.zig").reset();
    const note = "This is a very long note text that should wrap somewhere because it is long enough to exceed the width of a terminal of sixty columns";
    try expectDrawn("classDiagram\nAnimal <|-- Duck\nnote for Animal \"" ++ note ++ "\"", 58, &.{
        "│    This is a very long note text that    │/│ should wrap somewhere because it is long │/│ enough to exceed the width of a terminal │/│             of sixty columns             │",
        "0×»",
    });
}

test "an empty class diagram is not drawn" {
    defer @import("../kit_test.zig").reset();
    const result = try render.render(t.allocator, "classDiagram\n", .{});
    try t.expect(result.is_fallback);
    try t.expect(result.fallback_reason == null);
}

test "a direction is kept while its drawing has no illegal ink, even with crossings" {
    defer @import("../kit_test.zig").reset();
    const cases = [_]struct { []const u8, sg.Direction, []const []const u8 }{
        .{ "classDiagram\ndirection TB\nAnimal <|-- Dog\nAnimal <|-- Cat\nPet <|-- Dog\nPet <|-- Cat", .TD, &.{ "4×△", "┌─────│─┘" } },
        .{ "classDiagram\nA --> C\nA --> D\nB --> C\nB --> D", .TD, &.{ "3×▼", " └┬───────┘ │/  │└──────┐ │" } },
        .{ "classDiagram\ndirection RL\nA --> C\nA --> D\nB --> C\nB --> D", .RL, &.{ "2×◀", "│ D │◀──┤└───┘" } },
    };
    for (cases) |c| {
        try expectDrawn(c[0], 120, c[2]);
        try expectChosen(c[0], 120, c[1]);
    }
}

test "breaking a name and dropping the padding combine before any clip" {
    defer @import("../kit_test.zig").reset();
    const source = "classDiagram\nclass Acct[\"Bank account holder record of the bank\"] {\n+String ownerNameOfTheAccount\n}";
    try expectDrawn(source, 32, &.{"=┌─────────────────────────────┐/│ Bank account holder record  │/│         of the bank         │/├─────────────────────────────┤/" ++
        "│+String ownerNameOfTheAccount│/├─────────────────────────────┤/│                             │/└─────────────────────────────┘"});
    try expectChosen(source, 32, .TD);
}

test "the direction switches, then the padding drops, before any name is clipped" {
    defer @import("../kit_test.zig").reset();
    const source = "classDiagram\nShape <|-- Circle\nShape <|-- Square\nShape <|-- Triangle\nShape <|-- Hexagon\nclass Shape {\n<<abstract>>\n+area() double\n}";
    try expectDrawn(source, 32, &.{"=┌──────────────┐/│  «abstract»  │/│    Shape     │/├──────────────┤     ┌──────┐/│              │◁─┬──┤Circle│/├──────────────┤  │  └──────┘/" ++
        "│+area() double│  │/└──────────────┘  │/                  │  ┌──────┐/                  ├──┤Square│/                  │  └──────┘/                  │/                  │/" ++
        "                  │  ┌────────┐/                  ├──┤Triangle│/                  │  └────────┘/                  │/                  │/" ++
        "                  │  ┌───────┐/                  └──┤Hexagon│/                     └───────┘"});
    try expectChosen(source, 32, .LR);
}

test "a self loop the width would cut is still drawn and the clip is reported" {
    defer @import("../kit_test.zig").reset();
    const source = "classDiagram\nclass Node {\n+String aVeryLongAttributeNameThatIsWideEnough\n}\nNode --> Node : next\nNode --> A\nNode --> B\nNode --> C";
    try expectClipped(source, 50);
    try t.expectEqualStrings("/                        ┌───────────next─────────»/                        │                        »/                        ▼                        »/" ++
        "┌──────────────────────────────────────────────┐ »/│                     Node                     │ »/├──────────────────────────────────────────────┤ »/" ++
        "│+String aVeryLongAttributeNameThatIsWideEnough├─»/├──────────────────────────────────────────────┤/│                                              │/" ++
        "└───────────────────────┬──────────────────────┘/                   ┌────┼────┐/                   │    │    │/                   ▼    ▼    ▼/" ++
        "                  ┌─┐  ┌─┐  ┌─┐/                  │A│  │B│  │C│/                  └─┘  └─┘  └─┘", try flat(source, 50));
}

fn railKeys(source: []const u8) ![]const []const ?u8 {
    const a = kit.arena();
    const g = try kit.classGraph(source);
    const rails = (try chosenSketch(source, 80)).rails;
    const out = try a.alloc([]const ?u8, rails.len);
    for (rails, out) |rail, *keys| {
        const ks = try a.alloc(?u8, rail.taps.len);
        for (rail.taps, ks) |tap, *k| k.* = g.edgeById(tap.edge).?.share_key;
        keys.* = ks;
    }
    return out;
}

test "subclasses of one parent share one triangle above a plain stem cell" {
    defer @import("../kit_test.zig").reset();
    try expectDrawn("classDiagram\nP <|-- A\nP <|-- B\nP <|-- C", 80, &.{ "1×△", "△/│/┼" });
}

test "parts of one whole share one diamond per kind" {
    defer @import("../kit_test.zig").reset();
    try expectDrawn("classDiagram\nW *-- A\nW *-- B\nW *-- C\nV o-- D\nV o-- E", 80, &.{ "1×◆", "1×◇", "◆/│/┼", "◇/│/┴" });
}

test "a tree that branches beside its mark keeps a plain cell first, in either sideways direction" {
    defer @import("../kit_test.zig").reset();
    try expectDrawn("classDiagram\ndirection LR\nP <|-- A\nP <|-- B\nP <|-- C", 80, &.{ "1×◁", "│ P │◁─┬──┤ A │" });
    try expectDrawn("classDiagram\ndirection RL\nP <|-- A\nP <|-- B\nP <|-- C", 80, &.{ "1×▷", "│ A ├──┬─▷│ P │" });
}

test "a bottom-up tree points its triangle at the parent below" {
    defer @import("../kit_test.zig").reset();
    try expectDrawn("classDiagram\ndirection BT\nP <|-- A\nP <|-- B\nP <|-- C", 80, &.{ "1×▽", "┼/│/▽/──/P" });
}

test "a class with two parents meets both on one tree, each triangle at its parent" {
    defer @import("../kit_test.zig").reset();
    try expectDrawn("classDiagram\nP <|-- C\nQ <|-- C\nR <|-- C", 80, &.{"│ P │    │ Q │    │ R │/└───┘    └───┘    └───┘/  △        △        △/  │        │        │/  └────────┼────────┘"});
}

test "associations into one class share one arrowhead" {
    defer @import("../kit_test.zig").reset();
    try expectDrawn("classDiagram\nA --> Z\nB --> Z\nC --> Z", 80, &.{ "1×▼", "└────────┼────────┘/         │/         ▼" });
}

test "a labelled or multiplied relation keeps its own line beside a sibling" {
    defer @import("../kit_test.zig").reset();
    try expectDrawn("classDiagram\nP <|-- A : x\nP <|-- B\nP \"1\" <|-- C", 80, &.{"△ △ △/│ │ │1/x │ │"});
}

test "dependencies and dashed links never share" {
    defer @import("../kit_test.zig").reset();
    try expectDrawn("classDiagram\nA ..> B\nA ..> C\nX .. Y\nX .. Z", 80, &.{ "2×▼", "└┬─┬┘             └┬─┬┘" });
}

test "links share only when every pair the tree joins is itself a link" {
    defer @import("../kit_test.zig").reset();
    try expectDrawn("classDiagram\nA -- B\nA -- C\nP -- Q\nP -- R\nQ -- R", 80, &.{"└┬─┬┘         └─┬─┘/─┘ └───┐        ├──────┐"});
}

test "a rail carries relations of one kind only" {
    defer @import("../kit_test.zig").reset();
    const rails = try railKeys("classDiagram\nI <|.. A\nI <|.. B\nI <|-- C\nI <|-- D\nI *-- E");
    try t.expect(rails.len != 0);
    for (rails) |keys| for (keys) |k| {
        try t.expect(k != null);
        try t.expectEqual(keys[0], k);
    };
}

test "triangles and diamonds are directional ends; circles and crosses are not" {
    defer @import("../kit_test.zig").reset();
    for ([_]prim.ArrowKind{ .open, .filled, .diamond_filled, .diamond_hollow }) |k| try t.expect(prim.directional(k));
    for ([_]prim.ArrowKind{ .none, .circle, .cross }) |k| try t.expect(!prim.directional(k));
}

test "wholes sharing one part keep a plain cell before each diamond" {
    defer @import("../kit_test.zig").reset();
    try expectDrawn("classDiagram\nA *-- E\nB *-- E\nC *-- E", 80, &.{"└───┘    └───┘    └───┘/  ◆        ◆        ◆/  │        │        │/  └────────┼────────┘"});
    try expectDrawn("classDiagram\ndirection LR\nA *-- E\nB *-- E\nC *-- E", 80, &.{ "│ A │◆─┐", "│ B │◆─┼──┤ E │", "│ C │◆─┘" });
    try expectDrawn("classDiagram\ndirection RL\nA *-- E\nB *-- E\nC *-- E", 80, &.{ "│ E ├──┬─◆│ A │", "├─◆│ B │", "└─◆│ C │" });
}

test "each kind at one class forms a tree of its own" {
    defer @import("../kit_test.zig").reset();
    try expectDrawn("classDiagram\nA <|-- B\nA <|-- C\nA *-- D\nA *-- E", 80, &.{" △ ◆/ │ │/─┘ └─"});
    const rails = try railKeys("classDiagram\nA <|-- B\nA <|-- C\nA *-- D\nA *-- E\nA ..|> F\nA ..|> G\nA o-- H\nA o-- I");
    try t.expectEqual(4, rails.len);
    for (rails, 0..) |keys, i| for (rails[i + 1 ..]) |other| try t.expect(keys[0] != other[0]);
}

test "two classes related to each other never hang on one tree" {
    defer @import("../kit_test.zig").reset();
    try expectDrawn("classDiagram\nH o-- B\nH o-- E\nB -- E", 80, &.{ "2×◇", "│ H │/└───┘/ ◇ ◇/ │ └──" });
}

test "a tree stays inside one namespace" {
    defer @import("../kit_test.zig").reset();
    const rails = try railKeys("classDiagram\nA <|-- B\nA <|-- C\nA <|-- D\nnamespace N {\nclass A\nclass B\nclass C\n}");
    try t.expectEqual(1, rails.len);
    try t.expectEqual(2, rails[0].len);
}

test "a namespace draws as a titled boundary its relations cross" {
    defer @import("../kit_test.zig").reset();
    const source = "classDiagram\nnamespace Billing {\nclass Invoice\nclass Line\n}\nnamespace Store {\nclass Repo\nclass Pool\n}\nInvoice --> Line\nRepo ..> Invoice\nRepo --> Pool";
    try expectFramed(source, 80, &.{
        "┌─ Store ──────┐",
        " │            ┊ │/ └──────────────┘/              ┊/             ┌┘/┌─ Billing ───────┐/│            ┊    │/│            ▼    │",
    });
}

test "a nested namespace draws inside its parent; an empty one is not drawn" {
    defer @import("../kit_test.zig").reset();
    const source = "classDiagram\nnamespace App {\nclass Shell\nnamespace Domain {\nclass Order\nclass Item\n}\n}\nShell --> Order\nOrder *-- Item\nClient ..> Shell\n" ++
        "namespace Empty {\n}";
    try expectFramed(source, 80, &.{
        "┌─ App ──",
        "│             │         │/│   ┌─ Domain ──────┐   │/│   │         │     │   │/│   │         ▼     │   │",
        "0×Empty",
    });
}

test "relations leaving a class with compartments across its boundary keep off the separators and apart" {
    defer @import("../kit_test.zig").reset();
    try expectFramed("classDiagram\ndirection LR\nnamespace Core {\nclass Account {\n+id int\n+owner String\n+open() void\n}\n}\nAccount --> Ledger\nAccount ..> Audit", 80, &.{"├───│───▶│ L/┤   │    └──/├╌╌╌│╌┐  ┌──"});
}

test "two relations crossing one boundary from one face take ports of their own beside a diamond" {
    defer @import("../kit_test.zig").reset();
    try expectFramed("classDiagram\nnamespace Shop {\nclass Order\nclass Item\n}\nOrder *-- Item\nOrder --> Customer\nOrder ..> Invoice", 80, &.{ "└┬─────┬┘/ │  ◆  ┊/─┘  │  └╌", "│          ┊/────────────/│          ┊/▼          ▼" });
}

test "a relation crossing into a namespace goes around the classes inside it and keeps its own head" {
    defer @import("../kit_test.zig").reset();
    const source = "classDiagram\nnamespace Core {\nclass Order {\n+int id\n+total() Money\n}\nclass Line\n}\nnamespace Billing {\nclass Invoice\nclass Payment\n}\nOrder *-- Line\n" ++
        "Invoice --> Order\nPayment --> Order\nPayment ..> Invoice\nOrder -- Payment";
    try expectFramed(source, 80, &.{
        "└──┬─────────────┘/   │     ◆    ▲ ▲",
        "┌──────┴─┴┐ │/│ Payment │ │/└────┬────┘ │/     ┊      │/     ┊   ┌──┘/     ▼   │/┌────────┴┐",
    });
}

test "a link and an association between two classes across boundaries draw apart" {
    defer @import("../kit_test.zig").reset();
    try expectFramed("classDiagram\nnamespace Left {\nclass P {\n+a\n+m()\n}\n}\nnamespace Right {\nclass Q\nclass R\n}\nP --> Q\nP --> R\nQ ..> P\nR -- P", 80, &.{ "└───┬┬─┬┘/  ▲ ││ │", "   ┌╌┘ │  ▼ │/┌──┴┐  │ ┌──┴┐/│ Q │◀─┘ │ R │" });
}

test "crossings from one class to several classes keep their upright runs apart" {
    defer @import("../kit_test.zig").reset();
    const source = "classDiagram\nnamespace Left {\nclass P {\n+a\n+b\n+c\n+m()\n+n()\n}\n}\nnamespace Right {\nclass Q\nclass R\nclass S\n}\nP --> Q\nP --> R\nP --> S\nQ ..> P\n" ++
        "R -- P";
    try expectFramed(source, 80, &.{
        "└┬──┬─┬──┬┘/ │ ▲│ │  │/ │ ┊│ │  │",
        "       │ ┊│ │      │/   ┌╌╌╌│╌┘▼ │      ▼/┌──┴┐  │ ┌──┴┐    ┌───┐/│ Q │◀─┘ │ R │    │ S │",
    });
}

test "a crossing turns clear of a frame title's name and of the ports it passes" {
    defer @import("../kit_test.zig").reset();
    const source = "classDiagram\nnamespace Outer {\nclass A {\n+x\n+f()\n}\n}\nnamespace Shapes {\nclass Shape {\n+area() double\n}\nclass Circle {\n+r\n}\nclass Square {\n+s\n}\n" ++
        "}\nclass Tri {\n+h\n}\nShape <|-- Circle\nShape <|-- Square\nShape <|-- Tri\nA --> Shape : uses\nA --> Circle\nA --> Square\nnote for A \"the A\"";
    try expectFramed(source, 80, &.{
        "└┬──┬─┬┬┘   │/ │  ┊ │└────│─┐/─┘  ┊ │     │ │/    ┊ └───┐ │ │",
        "          │           │   │/┌─ Shapes ─────────────────────┐/│         │           │   │    │/│         │          uses │    │/│    ┌────┘           │   │    │",
    });
}

test "relations between two namespaces keep the declared left-right direction, each on a port of its own" {
    defer @import("../kit_test.zig").reset();
    const source = "classDiagram\ndirection LR\nnamespace Left {\nclass P {\n+a\n+b\n+c\n+m()\n+n()\n}\n}\nnamespace Right {\nclass Q\nclass R\nclass S\n}\nP --> Q\nP --> R\n" ++
        "P --> S\nQ ..> P\nR -- P";
    try expectFramed(source, 80, &.{
        "├────│──────│───▶/┤    │      │/│◀╌╌╌│╌╌╌╌╌╌│╌╌╌╌/│    │      │/├────│──────│─┐/┤    │      │ └─▶/│    │      │/├────│──────│────/│    │      │/│    │      │/├────│──────│───▶",
    });
}

test "dependencies into one class across a frame keep the declared direction and a port each" {
    defer @import("../kit_test.zig").reset();
    try expectFramed("classDiagram\ndirection LR\nnamespace Core {\nclass Engine\n}\nA ..> Engine\nB ..> Engine\nC ..> Engine", 80, &.{"├╌╌┐ │    ┌/┘  └╌│╌╌╌▶│/┐    │    │/├╌╌╌╌│╌╌╌▶│/┘    │    │/┐  ┌╌│╌╌╌▶│/├╌╌┘ │    └"});
}

test "labelled relations into one class across a frame each keep their line and their label" {
    defer @import("../kit_test.zig").reset();
    try expectFramed("classDiagram\ndirection LR\nnamespace Core {\nclass Engine\n}\nA --> Engine : uses\nB --> Engine : owns\nC --> Engine", 80, &.{"├──┐ │         ┌/┘  └─│───uses─▶│/┐    │         │/├────│───owns─▶│/┘    │         │/┐  ┌─│────────▶│/├──┘ │         └"});
}

test "relations out of one class with compartments across a frame take a port each, in the order of their targets" {
    defer @import("../kit_test.zig").reset();
    try expectFramed("classDiagram\ndirection LR\nnamespace Core {\nclass Engine {\n+rpm int\n}\n}\nEngine --> A\nEngine --> B\nEngine --> C\nEngine --> D", 80, &.{"├───│───▶│/│   │    └─/│   │    ┌─/├───│───▶│/├───│─┐  └─/┘   │ │  ┌─/    │ └─▶│/────┘    └─/         ┌─/────────▶│"});
}

test "dependencies from one namespace into another never share a trunk" {
    defer @import("../kit_test.zig").reset();
    try expectFramed("classDiagram\ndirection LR\nnamespace Core {\nclass P\n}\nnamespace Ext {\nclass Q\nclass R\n}\nP ..> Q\nP ..> R", 80, &.{"┐   │    │ ┌╌▶│/├╌╌╌│╌╌╌╌│╌┘  └─/│   │    │    ┌─/├╌╌╌│╌╌╌╌│╌╌╌▶│"});
}

test "a relation into a namespace goes round the class in its way" {
    defer @import("../kit_test.zig").reset();
    try expectFramed("classDiagram\nnamespace Core {\nclass Engine\nclass Part\n}\nEngine --> Part\nCar --> Part", 80, &.{
        "└────┬┘/     └───┐/         │",
        "┌────────┐ │/│ Engine │ │/└────┬───┘ │/     │     │/     ▼     │/ ┌──────┐  │/ │ Part │◀─┘",
    });
}

test "a relation crossing two frames goes round a class and keeps its head on its own run" {
    defer @import("../kit_test.zig").reset();
    try expectFramed("classDiagram\nnamespace Core {\nclass P\n}\nnamespace Ext {\nclass Q\nclass R\n}\nP --> Q\nP --> R\nQ <|-- R", 80, &.{ "│ P ├─┐/└──┬┘ │/   │  │", "   ▼  │/┌───┐ │/│ Q │ │/└───┘ │/  △   │/  │   │/┌─┴─┐ └┐/│ R │◀─┘" });
}

test "a dependency and an association to one class across frames draw apart" {
    defer @import("../kit_test.zig").reset();
    const source = "classDiagram\ndirection LR\nnamespace Core {\nclass P {\n+a\n+m()\n}\n}\nnamespace Ext {\nclass Q {\n+x\n+y()\n}\nclass R {\n+z\n}\nclass S\n}\nP --> Q\nP --> R\n" ++
        "P --> S\nP ..> R";
    try expectFramed(source, 80, &.{"├───│────│───▶│ R/│   │    │    ├───/├╌╌╌│╌╌╌╌│╌╌╌▶│ +z"});
}

test "multiplicities on a relation that leaves a namespace keep a row clear of the frame" {
    defer @import("../kit_test.zig").reset();
    const source = "classDiagram\nnamespace Shop {\nclass Customer\nclass Order\n}\nnamespace Stock {\nclass Product\n}\nCustomer \"1\" --> \"*\" Order\nOrder \"*\" --> \"1\" Product";
    try expectFramed(source, 80, &.{"┬─/│*/│/──/│/│/──/│/│1/▼"});
}

test "multiplicities are drawn when a namespace stands among classes declared before it" {
    defer @import("../kit_test.zig").reset();
    const source = "classDiagram\nclass Z\nclass Y\nnamespace Shop {\nclass Customer\nclass Order\n}\nCustomer \"1\" --> \"*\" Order\nY \"7\" --> \"8\" Z\nOrder \"3\" --> \"4\" Y";
    try expectFramed(source, 80, &.{"  └┬─────/   │3/   │/─────────/   │/┌──┘/│   ┌───┐/└──▶│ Y │/  4 └─┬─┘/      │7/      │/      │/      │/      │8/      ▼"});
}

test "multiplicities at one class on relations across frames each stand under their own line" {
    defer @import("../kit_test.zig").reset();
    try expectFramed("classDiagram\ndirection RL\nnamespace Core {\nclass P\n}\nnamespace Ext {\nclass Q\nclass R\n}\nP \"1\" --> Q\nP \"1\" --> R", 80, &.{"─│───┤ P/ │  1│/ │   │/─│───┤/ │  1│"});
}

test "moving a relation in the source moves nothing in a drawing whose relations cross a namespace" {
    defer @import("../kit_test.zig").reset();
    const head = "classDiagram\nnamespace N {\nclass A\nclass B\n}\n";
    for ([_][]const u8{ "X \"manymanymany\" --> \"n\" Y\nX --> A\nX --> Z\n", "X \"qqqqqqqqqq\" --> \"1\" A\nX --> Z\n" }) |rest| for ([_]u32{ 60, 90, 120 }) |w| {
        const first = try std.mem.concat(kit.arena(), u8, &.{ head, "A <|-- B\n", rest });
        const second = try std.mem.concat(kit.arena(), u8, &.{ head, rest, "A <|-- B\n" });
        try t.expectEqualStrings(try flat(first, w), try flat(second, w));
    };
}

test "a multiplicity stands right of a vertical end run, beside the head's base" {
    defer @import("../kit_test.zig").reset();
    try expectDrawn("classDiagram\nCustomer \"1\" --> \"*\" Order : places", 80, &.{ "└─────┬────┘/      │1", "│*/▼" });
}

test "a multiplicity stands below a horizontal end run" {
    defer @import("../kit_test.zig").reset();
    try expectDrawn("classDiagram\ndirection LR\nCustomer \"1\" --> \"*\" Order : places", 80, &.{"│ Customer ├───places───▶│ Order │/└──────────┘1          * └───────┘"});
}

test "a multiplicity keeps off the diamond and its base and stays on its own relation" {
    defer @import("../kit_test.zig").reset();
    try expectDrawn("classDiagram\nCar *-- \"4\" Wheel\nCar o-- \"0..5\" Seat", 80, &.{"     ◆ ◇/┌────┘ └─────┐/│            │/│4           │0..5"});
}

test "for now a self relation's loop grows as far as its two end labels need" {
    defer @import("../kit_test.zig").reset();
    try expectDrawn("classDiagram\nNode \"1\" --> \"*\" Node : next", 80, &.{"    ┌─next─┐/    │      │/    │*     │/    ▼      │/┌──────┐   │/│ Node ├───┘/└──────┘1"});
    try expectDrawn("classDiagram\ndirection LR\nNode \"1\" --> \"*\" Node", 80, &.{"└┬─────┘/ │1   ▲/ │    │*/ └────┘"});
}

test "a self relation's loop with no class beside it grows to carry its label on its top run" {
    defer @import("../kit_test.zig").reset();
    const source = "classDiagram\nclass Category {\n+String name\n+List~Category~ children\n+addChild(Category c) void\n}\nclass Product\n" ++
        "Category \"0..1 parent\" --> \"0..* children\" Category : contains";
    try expectDrawn(source, 80, &.{
        "┌────────contains─────────┐/│                         │/│0..* children            │/▼                         │",
        "├───────────┘/┤0..1 parent",
    });
}

test "a self relation keeps each multiplicity at the end it was written at" {
    defer @import("../kit_test.zig").reset();
    try expectDrawn("classDiagram\nNode \"1\" <-- \"*\" Node", 80, &.{"    ┌──────┐/    │      │/    │*     │/┌───┴──┐   │/│ Node │◀──┘/└──────┘ 1"});
}

test "a horizontal end run too short for an ordinary slot holds its label under the tip" {
    defer @import("../kit_test.zig").reset();
    try expectClaims(try flat(three_in_a_row, 58), &.{"│ Alpha ├─────▶│ Beta ├───▶│ Gamma ├────────▶│ Delta │/└───────┘1   * └──────┘1  0..5─────┘1..*   1 └───────┘"});
}

test "two relations between one pair keep their multiplicities clear of each other's line" {
    defer @import("../kit_test.zig").reset();
    try expectDrawn("classDiagram\ndirection LR\nA \"3\" --> \"4\" B\nA \"1\" <--> \"2\" B", 80, &.{"│ A ├──────▶│ B │/│   │3    4 │   │/│   │       │   │/│   │◀─────▶│   │/└───┘ 1   2 └───┘"});
}

test "an end label keeps clear of a neighbouring relation's corner" {
    defer @import("../kit_test.zig").reset();
    try expectDrawn("classDiagram\ndirection LR\nHub \"a\" --> \"*\" A\nHub \"b\" --> \"0..1\" B\nHub --> C\nHub --> D", 80, &.{"├────┐/│a   │/│    │      ┌───┐/├──┐ └─────▶│ A │/│b │      * └───┘/│  │        ┌───┐/├┐ └───────▶│ B │/┘│     0..1 └───┘"});
}

test "an end label does not pass its relation's middle label" {
    defer @import("../kit_test.zig").reset();
    const source = "classDiagram\ndirection RL\nA \"1\" <--> \"2\" B\nA \"3\" --> \"4\" B\nB \"x\" ..> \"y\" A\nA \"self1\" --> \"self2\" A\nC \"1\" -- \"n\" D : link\nC ..|> I\n" ++
        "D ..|> I";
    try expectDrawn(source, 80, &.{
        "│ B │◀──────┤/│   │ 4    3│",
        "┬─┘ 2   1 └───────┬───────────┘/┊x           ▲    │self1   ▲/└╌╌╌╌╌╌╌╌╌╌╌╌┘    │        │sel/             y    └────────┘",
        "│ D ├────link───┤ C/│   │n ┊       1└──",
    });
}

test "multiplicities do not turn the declared direction" {
    defer @import("../kit_test.zig").reset();
    try expectDrawn("classDiagram\ndirection TB\nA \"3\" --> \"4\" B\nA \"1\" <--> \"2\" B", 80, &.{"└┬─────┘/ │3   ▲/ │    │1/ │    │/ │    │/ │    │/ │4   │2/ ▼    ▼"});
}

test "a fan-in's jog turns past the clearing, so the declared direction and the middle label stay" {
    defer @import("../kit_test.zig").reset();
    try expectDrawn("classDiagram\nA .. C\nB --> \"many\" C : owns many", 80, &.{"─┬─┘    └─┬─┘/ ┊        │/ ┊    owns many/ ┊        │/ ┊    ┌───┘/ └╌╌┐ │/    ┊ │many/    ┊ ▼/┌───┴─────┐"});
}

test "a fanned relation keeps room for the head, its base and the multiplicity" {
    defer @import("../kit_test.zig").reset();
    try expectDrawn("classDiagram\nCustomer \"1\" --> \"*\" Order\nOrder \"1\" *-- \"1..*\" Line\nCustomer <|-- Vip", 80, &.{ "└───┬──────┘/    │1   △/    │    │/┌───┘    │/│        └──┐/│*          │/▼           │", "◆/│1", "    │1..*/┌───┴──┐" });
}

const three_in_a_row = "classDiagram\ndirection LR\nAlpha \"1\" --> \"*\" Beta\nBeta \"1\" --> \"0..5\" Gamma\nGamma \"1..*\" --> \"1\" Delta\n";

test "no drawing leaves an end label out" {
    defer @import("../kit_test.zig").reset();
    const cases = [_]struct { []const u8, []const u8, []const u32 }{
        .{ "a plain relation", "classDiagram\nCustomer \"1\" --> \"*\" Order : places\n", &.{80} },
        .{ "a plain self relation", "classDiagram\nNode \"1\" --> \"*\" Node : next\n", &.{80} },
        .{ "a label beside a decoration's base", "classDiagram\nCustomer \"1\" --> \"1..*\" Order", &.{80} },
        .{ "a route that ends at the tip still holds its end label under the tip", "classDiagram\nK0 <|-- K1\nK1 --* K0\nK1 <--> \"e1\" K0\nK1 \"x\" --> K0", &.{80} },
        .{ "a wide multiplicity across the layers gets a run long enough to keep its own half", "classDiagram\ndirection LR\nA \"1\" --> \"0..many\" B\n", &.{ 60, 120 } },
        .{ "the same, right to left", "classDiagram\ndirection RL\nA \"0..many\" --> B\n", &.{ 60, 120 } },
        .{ "the same, a short one", "classDiagram\ndirection LR\nA \"1\" --> \"0..5\" B\n", &.{ 60, 120 } },
        .{ "two lines leaving one class each keep room for their multiplicity there", "classDiagram\nCustomer \"1\" --> \"*\" Order\nCustomer \"1\" --> \"*\" Address\n", &.{ 60, 120 } },
        .{ "lines meeting one class each keep room for their multiplicity at its heads", "classDiagram\nOrder \"*\" --> \"1\" Customer\nAddress \"*\" --> \"1\" Customer\n", &.{ 60, 120 } },
        .{ "a squeezed width never takes an end label", three_in_a_row, &.{ 58, 50 } },
    };
    for (cases) |c| for (c[2]) |w| {
        errdefer std.debug.print("{s}, at width {d}\n", .{ c[0], w });
        try t.expectEqualStrings("", try omitted(try settle(c[1], w)));
    };
}

test "a self relation whose labels' growth the width would cut keeps the loop it is drawn with without them" {
    defer @import("../kit_test.zig").reset();
    const cases = [_]struct { []const u8, u32, []const u8 }{
        .{ "classDiagram\nEmployee \"0..1 manager\" --> \"0..* reports\" Employee : manages\n", 20, "manages" },
        .{ "classDiagram\nNode \"abcdefghijklmnopqrstuvwx\" --> \"ABCDEFGHIJKLMNOPQRSTUVWX\" Node : link\n", 30, "link" },
        .{ "classDiagram\nclass Category {\n+String name\n+List~Category~ children\n+addChild(Category c) void\n}\nclass Product\nclass Supplier\n" ++
            "Category \"0..1 parent\" --> \"0..* children\" Category : contains\nCategory \"1\" --> \"*\" Product\nCategory \"1\" --> \"*\" Supplier\n", 40, "contains" },
    };
    for (cases) |c| {
        try t.expect(std.mem.indexOf(u8, try omitted(try settle(c[0], c[1])), "could not be routed") == null);
        try t.expect(std.mem.indexOf(u8, try flat(c[0], c[1]), c[2]) != null);
    }
}

test "layout claims a slot for each end label of a relation inside one namespace, and none yet across a boundary" {
    defer @import("../kit_test.zig").reset();
    const s = try settle("classDiagram\nnamespace Shop {\nclass Customer\nclass Order\n}\nCustomer \"1\" --> \"*\" Order\nOrder \"*\" --> \"1\" Product", 80);
    try t.expectEqual(2, s.chosen.cand.sketch.slots.len);
    for (s.chosen.cand.sketch.slots) |slot| try t.expectEqual(0, slot.edge);
}

test "a drawing that leaves an end label out never beats one that draws them all, whatever its direction" {
    defer @import("../kit_test.zig").reset();
    const source = "classDiagram\ndirection RL\nclass K0 {\n+RUN() VOID\n+NAME\n+RUN() VOID\n}\nclass K2 {\n+NAME\n}\nK1 <|-- K0\nK0 o-- K1\nK1 .. K0\n" ++
        "K2 \"a0..1\" *-- \"b0..1\" K0 : HAS MANY\nK0 *-- \"c0..1\" K3\nK0 \"d\" -- \"e\" K3";
    try t.expect(std.mem.indexOf(u8, try omitted(try settle(source, 60)), "is not drawn") == null);
}

test "at a decorated end the label stands beside the decoration's base, touching the line; at an undecorated end it starts at the first run cell past the port" {
    defer @import("../kit_test.zig").reset();
    try expectDrawn("classDiagram\nCustomer \"1\" --> \"1..*\" Order", 80, &.{ "│1..*/▼ ", "┬/│1" });
    try expectDrawn("classDiagram\nCustomer \"1\" --> \"*\" Order", 80, &.{"┬/│1"});
}

test "every decoration's base is its label's first host: triangle, diamonds and circle alike" {
    defer @import("../kit_test.zig").reset();
    for ([_][2][]const u8{ .{ "<|--", "△ /│1" }, .{ "*--", "◆ /│1" }, .{ "o--", "◇ /│1" }, .{ "()--", "○ /│1" } }) |c| {
        const source = try std.fmt.allocPrint(kit.arena(), "classDiagram\nCustomer \"1\" {s} \"*\" Order\n", .{c[0]});
        try expectClaims(try flat(source, 80), &.{c[1]});
        try t.expectEqualStrings("", try omitted(try settle(source, 80)));
    }
}

test "below a horizontal decorated end the label starts under the base, not under the decoration" {
    defer @import("../kit_test.zig").reset();
    const source = "classDiagram\ndirection LR\nCustomer \"1\" *--> \"1..*\" Order";
    try expectClaims(try flat(source, 80), &.{ "◆/ 1", "─▶/* " });
    try t.expectEqualStrings("", try omitted(try settle(source, 80)));
}

test "a squeezed width takes the room of the widest multiplicity first, and an end the column gaps cannot hold stands under its tip" {
    defer @import("../kit_test.zig").reset();
    var under_tip: [2]u32 = .{ 0, 0 };
    for ([_]u32{ 58, 50 }, &under_tip) |w, *n| {
        const drawing = (try settle(three_in_a_row, w)).chosen.cand.sketch;
        try t.expectEqual(.LR, drawing.direction);
        try t.expectEqual(6, drawing.slots.len);
        for (drawing.slots) |slot| n.* += @intFromBool(slot.place == .border);
    }
    try t.expect(under_tip[0] == 1 and under_tip[1] > 1);
}

test "a vertical end run keeps its rows however short the width" {
    defer @import("../kit_test.zig").reset();
    const drawing = (try settle("classDiagram\nAlpha \"1\" --> \"0..many\" Beta\nAlpha \"1\" --> \"0..many\" Gamma\nAlpha \"1\" --> \"0..many\" Delta\n", 30)).chosen.cand.sketch;
    try t.expectEqual(.TD, drawing.direction);
    try t.expectEqual(6, drawing.slots.len);
    for (drawing.slots) |slot| try t.expect(slot.place == .ordinary and slot.vertical());
}

test "a self relation the width would cut is still drawn" {
    defer @import("../kit_test.zig").reset();
    const s = try settle("classDiagram\nclass Node {\n+String aVeryLongAttributeNameThatIsWideEnough\n}\nNode --> Node : next\nNode --> A", 50);
    var loops: u32 = 0;
    for (s.chosen.cand.sketch.edges) |e| loops += @intFromBool(e.from == e.to and e.polyline.len >= 2);
    try t.expectEqual(1, loops);
}

test "making room keeps a multiplicity whose end run grew too short: a drawing that omits its claim is not taken" {
    defer @import("../kit_test.zig").reset();
    const s = try settle("classDiagram\nclass K5 {\n+ID INT\n+RUN() VOID\n}\nK4 --|> K1\nK0 -- K2 : REFERS TO IT\nK2 \"a\" .. \"bmany\" K1 : REFERS TO IT\nK4 ..|> \"c\" K0\n" ++
        "K4 \"d0..1\" --> \"e\" K0 : X\nK1 .. K0\nK5 ..> K1\n", 64);
    try t.expectEqual(0, s.chosen.cand.sketch.slots_omitted);
    try t.expect(std.mem.indexOf(u8, try omitted(s), "d0..1") == null);
}

fn expectHonestInk(source: []const u8, directions: []const sg.Direction, widths: []const u32) !void {
    const a = kit.arena();
    for (directions) |direction| for (widths) |width| {
        kit.reset();
        var g = try kit.classGraph(source);
        g.direction = direction;
        const list = try candidates.list(a, g, width);
        const i = try candidates.choose(a, g, list, .bridge);
        const counts = (try candidates.evaluate(a, g, list, i, .bridge)).counts;
        try t.expectEqual(0, counts.arrow_base + counts.crossed_base + counts.edge_cells_lost + counts.foreign_junction);
        const drawn = try candidates.draw(a, list[i], .bridge);
        if (drawn.true_width <= drawn.budget_width) try t.expectEqual(check.Verdict.faithful, (try kit.judge(check, g, drawn.text)).verdict);
    };
}

test "diamonds side by side keep their base cells off every crossing" {
    defer @import("../kit_test.zig").reset();
    try expectHonestInk("classDiagram\nCar *-- Engine\nCar *-- Wheel\nCar o-- Driver\nCar o-- Seat\nWheel *-- Tire", &.{ .TD, .BT }, &.{ 30, 33, 40, 80 });
}

test "a run under a crowded parent never crosses a sibling's diamond base" {
    defer @import("../kit_test.zig").reset();
    const source = "classDiagram\nVehicle <|-- Car\nVehicle <|-- Truck\nVehicle <|-- Motorcycle\nVehicle <|-- Bus\nVehicle <|-- Bicycle\nVehicle <|-- Scooter\nCar *-- Engine\n" ++
        "Truck *-- Engine\nBus *-- Engine\nMotorcycle *-- Engine\nVehicle o-- Owner";
    try expectHonestInk(source, &.{ .TD, .BT, .LR }, &.{ 30, 40, 60, 120 });
}

test "a relation never runs down another class's border" {
    defer @import("../kit_test.zig").reset();
    const source = "classDiagram\ndirection TB\n%% a comment line\n\n%% class forms: body, bare, label, backtick name, one-line feature, generics\nclass Account {\n<<abstract>>\n" ++
        "+String owner\n-balance : BigDecimal\n#List~Txn~ history\n~int internalId\n+String bankCode$\n+deposit(amount) bool\n" ++
        "+withdraw(BigDecimal amount, String memo) bool\n+total() Money\n+audit()$ void\n+interest()* BigDecimal\n+rates() List~List~int~~\n}\nclass Savings\n" ++
        "class Checking[\"Checking account\"]\nclass `Legacy Account!`\nSavings : +double rate\nSavings : +accrue() void\nclass Box~T~ {\n-T value\n+get() T\n}\n\n" ++
        "%% annotations: in body and on their own line\nclass Store {\n<<interface>>\n+find(id) Account\n}\nclass Status {\n<<enumeration>>\nOPEN\nFROZEN\nCLOSED\n}\n" ++
        "class Ledger\n<<service>> Ledger\n\n%% every relation kind, reversed forms, two-way forms, lollipops\nAccount <|-- Savings : inheritance\nAccount <|-- Checking\n" ++
        "Account <|-- `Legacy Account!`\nStore <|.. SqlStore : realization\nAccount *-- Status : composition\nLedger o-- Account : aggregation\n" ++
        "Ledger --> Store : association\nLedger ..> Box~T~ : dependency\nChecking -- Card : link\nCard .. Pin : dashed link\nTxn --|> Entry : reversed inheritance\n" ++
        "Txn --* Ledger : reversed composition\nCustomer <--> Account : two-way\nEntry <|--|> Journal : two-way inheritance\nReport *--* Section : two-way composition\n" ++
        "Exporter --() Pdf\nCsv ()-- Exporter\n\n%% multiplicity on one end, both ends, and a label\nCustomer \"1\" --> \"*\" Card : holds\n" ++
        "Ledger \"1\" o-- \"0..1\" Auditor\nJournal \"1..*\" --> \"n\" Txn\n\n%% namespace grouping\nnamespace Persistence {\nclass SqlStore\nclass Migration\n}\n\n" ++
        "%% notes: diagram-wide and attached, with a line break\nnote \"All money in minor units\"\nnote for Txn \"Immutable once posted\\nreversal is a new Txn\"\n\n" ++
        "%% styling (a text renderer may ignore or colour these)\nclassDef hot fill:#f96,stroke:#333\nclass Auditor:::hot\ncssClass \"Pin,Csv\" hot\n" ++
        "style Report fill:#bbf\n\n%% interaction (no meaning in a terminal)\nclick Ledger href \"https://example.com\" \"Open ledger docs\"";
    try expectHonestInk(source, &.{ .TD, .BT }, &.{ 60, 90, 120 });
}

test "the trees of a wide hierarchy never meet each other's ink" {
    defer @import("../kit_test.zig").reset();
    const source = "classDiagram\nMachine <|-- Van\nMachine <|-- Lorry\nMachine <|-- Locomotive\nMachine <|-- Cab\nMachine <|-- Rowboat\nMachine <|-- Skiboat\nVan *-- Boiler\n" ++
        "Lorry *-- Boiler\nCab *-- Boiler\nLocomotive *-- Boiler\nMachine o-- Pilot";
    try expectHonestInk(source, &.{ .TD, .BT, .LR, .RL }, &.{ 40, 60, 120 });
}

test "two realizations of one interface keep apart beside a sideways port" {
    defer @import("../kit_test.zig").reset();
    const source = "classDiagram\nclass Store~T~ {\n<<interface>>\n+find(id) T\n+save(T item) void\n}\nclass UserStore {\n+find(id) User\n+save(User item) void\n}\nclass OrderStore\n" ++
        "Store~T~ <|.. UserStore\nStore~T~ <|.. OrderStore\nUserStore ..> Database : uses\nOrderStore ..> Database : uses";
    try expectHonestInk(source, &.{ .TD, .BT, .LR, .RL }, &.{ 40, 60, 120 });
}

test "a shared tree never closes a loop of ink" {
    defer @import("../kit_test.zig").reset();
    const source = "classDiagram\ndirection BT\nclass C0 {\n+run() void\n+run() void\n}\nclass C2 {\n+id int\n+name\n+id int\n}\nclass C4 {\n+run() void\n}\nC1 ..|> C3\nC1 ..|> C6\n" ++
        "C1 ..|> C2\nC1 ..|> C0\nC2 --|> C5\nC2 --|> C7\nC2 \"1\" --|> \"*\" C6\nC2 --|> C4";
    try t.expectEqual(0, (try ink_faults.loopEdges(kit.arena(), (try settle(source, 60)).chosen.report.lattice)).len);
}

test "sharing never turns a direction the separate lines keep" {
    defer @import("../kit_test.zig").reset();
    const source = "classDiagram\nclass C1 {\n+name\n+run() void\n}\nclass C5 {\n+id int\n}\nclass C8 {\n+run() void\n}\nC0 <|-- C1\nC0 <|-- C6\nC0 <|-- C3\nC0 <|-- C7\nC7 --* C4\n" ++
        "C7 --* C8\nC7 --* C6\nC7 --* C2\nC2 -- C7";
    try t.expectEqual(.TD, (try settle(source, 58)).chosen.cand.sketch.direction);
}

test "links with one more link at their class still share where the closure allows" {
    defer @import("../kit_test.zig").reset();
    try t.expectEqual(1, (try settle("classDiagram\nA -- B\nA -- C\nB -- C\nA -- D\n", 90)).chosen.cand.sketch.rails.len);
}

test "an end label too wide to place keeps the declared direction" {
    defer @import("../kit_test.zig").reset();
    const s = try settle("classDiagram\nA \"1\" --> \"0..twentyfive_chars_long_x\" B\n", 28);
    try t.expectEqual(.TD, s.chosen.cand.sketch.direction);
    try t.expect(std.mem.indexOf(u8, try omitted(s), "0..twentyfive_chars_long_x") != null);
}

test "an end label is never as near another relation's corner as its own line" {
    defer @import("../kit_test.zig").reset();
    const source = "classDiagram\nclass Customer {\n+String name\n+orders() List\n}\nclass Order {\n+int id\n}\nclass Address\nCustomer \"1\" --> \"0..*\" Order : places\n" ++
        "Customer \"1\" --> \"1..2\" Address : lives at\nOrder \"*\" --> \"1\" Address";
    try expectClaims(try flat(source, 120), &.{ "0×* ┌", "0×* ┐" });
}

test "relations crossing a frame never merge their lines, and the frame stays" {
    defer @import("../kit_test.zig").reset();
    for ([_][]const u8{
        "classDiagram\ndirection LR\nnamespace Core {\nclass Engine\n}\nA ..> Engine\nB ..> Engine\nC ..> Engine\n",
        "classDiagram\ndirection LR\nnamespace Core {\nclass P\n}\nnamespace Ext {\nclass Q\nclass R\n}\nP ..> Q\nP ..> R\n",
        "classDiagram\nnamespace Core {\nclass P\n}\nnamespace Ext {\nclass Q\nclass R\n}\nP --> Q\nP --> R\nQ <|-- R\n",
        "classDiagram\nnamespace Core {\nclass Engine\nclass Part\n}\nEngine --> Part\nCar --> Part\n",
        "classDiagram\nnamespace Core {\nclass Engine\nclass Part\n}\nCar *-- Engine\nCar *-- Wheel\nEngine o-- Part\nWheel --> Part\nCar --> Part\n",
    }) |source| for ([_]u32{ 60, 120 }) |w| {
        const s = try settle(source, w);
        try t.expectEqual(0, try meets(s) + s.chosen.report.edge_cells_lost + s.chosen.report.crossings.foreign_junction_violation);
        try t.expect(s.chosen.cand.sketch.clusters.len != 0);
        try t.expectEqual(s.graph.direction, s.chosen.cand.sketch.direction);
    };
}

test "a drawing reads back as relations written out by hand" {
    defer @import("../kit_test.zig").reset();
    const source = "classDiagram\nAnimal <|-- Duck\nAnimal <|-- Fish\nPond o-- Duck\nDuck ..> Fish\nFish *-- Fin";
    const R = struct { []const u8, check.End, []const u8, check.End, check.Stroke };
    const written = [_]R{ .{ "Animal", .open, "Duck", .none, .solid }, .{ "Animal", .open, "Fish", .none, .solid }, .{ "Pond", .diamond_hollow, "Duck", .none, .solid }, .{ "Duck", .none, "Fish", .filled, .dotted }, .{ "Fish", .diamond_filled, "Fin", .none, .solid } };
    var relations: [written.len]check.Relation = undefined;
    for (written, &relations) |w, *r| r.* = .{ .a = .{ .label = w[0] }, .end_a = w[1], .b = .{ .label = w[2] }, .end_b = w[3], .stroke = w[4] };
    for ([_]u32{ 60, 120 }) |w| {
        const text = try std.mem.replaceOwned(u8, kit.arena(), try flat(source, w), "/", "\n");
        const judged = try check.judge(kit.arena(), .{ .labels = &.{ "Animal", "Duck", "Fish", "Pond", "Fin" }, .edges = &relations }, text);
        try t.expectEqual(check.Verdict.faithful, judged.verdict);
    }
}

test "each multiplicity is drawn beside its own end or reported with that end" {
    defer @import("../kit_test.zig").reset();
    const a = kit.arena();
    const source = "classDiagram\nCustomer \"c1\" --> \"cs\" Card : holds\nLedger \"l1\" o-- \"a01\" Auditor\nJournal \"jm\" --> \"tn\" Txn";
    const ends = [_][3][]const u8{ .{ "c1", "Customer", "Card" }, .{ "cs", "Card", "Customer" }, .{ "l1", "Ledger", "Auditor" }, .{ "a01", "Auditor", "Ledger" }, .{ "jm", "Journal", "Txn" }, .{ "tn", "Txn", "Journal" } };
    for ([_]u32{ 60, 120 }) |w| {
        const reported = try omitted(try settle(source, w));
        const grid = try flat(source, w);
        for (ends) |e| {
            try t.expect(std.mem.indexOf(u8, reported, try std.fmt.allocPrint(a, "\"{s}\" at {s}", .{ e[0], e[1] })) == null);
            const row: i64 = @intCast(rowOf(grid, try std.fmt.allocPrint(a, "{s} ", .{e[0]})) orelse return error.LabelNotDrawn);
            const own: i64 = @intCast(rowOf(grid, e[1]).?);
            const other: i64 = @intCast(rowOf(grid, e[2]).?);
            try t.expect(@abs(row - own) < @abs(row - other));
        }
    }
}

fn rowOf(grid: []const u8, needle: []const u8) ?usize {
    var lines = std.mem.splitScalar(u8, grid, '/');
    var row: usize = 0;
    while (lines.next()) |line| : (row += 1) {
        const padded = std.fmt.allocPrint(kit.arena(), " {s} ", .{line}) catch return null;
        if (std.mem.indexOf(u8, padded, needle) != null) return row;
    }
    return null;
}

test "a decorated back edge into a side port keeps a straight cell before it turns" {
    defer @import("../kit_test.zig").reset();
    for ([_]u32{ 60, 90, 120 }) |w| {
        try t.expectEqual(0, ink_faults.strayHeads((try settle("classDiagram\nA <|-- B\nA <|-- C\nB <|.. A\nB <|.. D\nB <|.. E\n", w)).chosen.report.lattice));
    }
}

test "an undecorated back edge keeps its own lane beside another back edge" {
    defer @import("../kit_test.zig").reset();
    const source = "classDiagram\ndirection BT\nA o-- B : uses\nC .. A\nA *-- C\nA --|> C\nB --> A\nA .. B\nH -- C\nA --> G";
    for ([_]u32{ 60, 90, 120 }) |w| try t.expectEqual(0, try meets(try settle(source, w)));
}

test "un-keying a stray inside a drawing with a namespace drops the key of the relation whose ink strayed" {
    defer @import("../kit_test.zig").reset();
    const source = "classDiagram\ndirection LR\nnamespace N {\nclass C3\nclass C6\n}\nC1 ..|> C3\nC1 ..|> C6\nC1 ..|> C2\nC1 ..|> C0\nC2 --|> C5\nC2 --|> C7\nC2 \"1\" --|> \"*\" C6\n" ++
        "C2 --|> C4";
    const s = try settle(source, 90);
    try t.expect(s.graph.clusters.len == 1);
    var unkeyed: std.ArrayList(u32) = .empty;
    for ((try kit.classGraph(source)).edges, s.graph.edges) |before, after| if (before.share_key != null and after.share_key == null) try unkeyed.append(kit.arena(), after.id);
    try t.expectEqualSlices(u32, &.{2}, unkeyed.items);
    const e = s.graph.edgeById(2).?;
    const ends = [_][]const u8{ s.graph.nodeById(e.from).?.raw_id, s.graph.nodeById(e.to).?.raw_id };
    try t.expect(std.mem.eql(u8, ends[0], "C1") and std.mem.eql(u8, ends[1], "C2") or std.mem.eql(u8, ends[0], "C2") and std.mem.eql(u8, ends[1], "C1"));
}
