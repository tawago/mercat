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
    try expectDrawn("classDiagram\nclass Kettle {\n<<appliance>>\n+int litres\n-Map~Hour,Temp~ log\n+boil(target) bool\n#descale()$ void\n}", 80, &.{
        "│     «appliance»/│       Kettle/├────────/│ +int litres/│ -Map<Hour,Temp> log/├────────/│ +boil(target) bool/│ #descale()$ void/└────────",
    });
}

test "a class with operations only shows a blank attribute compartment above them" {
    defer @import("../kit_test.zig").reset();
    try expectDrawn("classDiagram\nclass Runner {\n+run() void\n}\nclass Plain", 80, &.{ "│   Runner    │/├─────────────┤/│             │/├─────────────┤/│ +run() void │", "│ Plain │/└───────┘" });
}

test "an inheritance fan meets its parent under one hollow triangle" {
    defer @import("../kit_test.zig").reset();
    try expectDrawn("classDiagram\nTool <|-- Chisel\nTool <|-- Mallet\nTool <|-- Rasp", 80, &.{ "1×△", "│ Tool │/└──────┘/    △/    │/────┴┬" });
}

test "composition and aggregation draw filled and hollow diamonds at the whole" {
    defer @import("../kit_test.zig").reset();
    try expectDrawn("classDiagram\nTent *-- Pole\nTent o-- Camper", 80, &.{"│ Tent │/└──────┘/   ◆ ◇/───┘ └──"});
}

test "dashed association and dependency keep their line and head" {
    defer @import("../kit_test.zig").reset();
    try expectDrawn("classDiagram\nClient ..> Api : calls\nClient .. Log\nApi --> Store", 80, &.{ "  calls/    ┊/    ▼/ ┌─────┐/ │ Api │", "   ┊/┌──┴──┐/│ Log │", "│ Api │/└──┬──┘/   │/   ▼" });
}

test "a two-way relation, a self loop and a label" {
    defer @import("../kit_test.zig").reset();
    try expectDrawn("classDiagram\nMentor <--> Pupil : lesson\nPupil --> Pupil : next", 80, &.{ "│ Mentor │◀─lesson─▶│ Pupil │", "     │ ▲/next │ │/     └─┘" });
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
    try expectDrawn("classDiagram\ndirection BT\nclass Vessel {\n+int draft\n+moor() void\n}\nVessel <|-- Tug", 80, &.{"│ Tug │/└──┬──┘/   │/   ▽/───────/Vessel"});
}

test "wide, backticked and generic names" {
    defer @import("../kit_test.zig").reset();
    try expectDrawn("classDiagram\nclass 図書 {\n+題名 String\n}\n図書 --> `Shelf Mark`\n`Shelf Mark` --> Heap~K~", 80, &.{ "│     図書     │", "│ +題名 String │", "│ Shelf Mark │", "│ Heap<K> │" });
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
    const source = "classDiagram\nclass Loom {\n+threadWarpThroughEveryHeddle(Yarn y) void\n}";
    try expectDrawn(source, 30, &.{"=┌────────────────────────────»/│                   Loom     »/├────────────────────────────»/│                            »/├────────────────────────────»/│+threadWarpThroughEveryHeddl»/└────────────────────────────»"});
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
    try expectDrawn("classDiagram\nLathe --> Chuck\nChuck --> Jaw\nnote for Chuck \"Remove the key<br>before starting\"\nnote \"Speeds in rpm\"", 60, &.{
        "╭───────────────╮/│ Speeds in rpm │/╰───────────────╯",
        "         ┊/         ┊/╭────────┴────────╮/│ Remove the key  │/│ before starting │/╰─────────────────╯",
        "2×▼",
    });
}

test "a long note breaks at more of its spaces before the drawing is clipped" {
    defer @import("../kit_test.zig").reset();
    const note = "Fire the glaze slowly, hold the peak for an hour, then let every shelf cool overnight before anyone opens the door of the kiln again";
    try expectDrawn("classDiagram\nKiln <|-- Furnace\nnote for Kiln \"" ++ note ++ "\"", 58, &.{
        "│ Fire the glaze slowly, hold the peak for │/│    an hour, then let every shelf cool    │/│  overnight before anyone opens the door  │/│            of the kiln again             │",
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
    const source = "classDiagram\nclass Courier {\n<<interface>>\n+route String\n+deliver() bool\n}\nCourier <|.. Cyclist\nCourier <|.. Rickshaw\nCourier <|.. Drone\nCourier <|.. Barge";
    try expectDrawn(source, 32, &.{"=┌───────────────┐/│  «interface»  │/│    Courier    │/├───────────────┤     ┌───────┐/│+route String  │◁╌┬╌╌┤Cyclist│/├───────────────┤  ┊  └───────┘/" ++
        "│+deliver() bool│  ┊/└───────────────┘  ┊/                   ┊  ┌────────┐/                   ├╌╌┤Rickshaw│/                   ┊  └────────┘/                   ┊/                   ┊/" ++
        "                   ┊  ┌─────┐/                   ├╌╌┤Drone│/                   ┊  └─────┘/                   ┊/                   ┊/" ++
        "                   ┊  ┌─────┐/                   └╌╌┤Barge│/                      └─────┘"});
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
    const source = "classDiagram\nnamespace Galley {\nclass Stove\nclass Kettle\nclass Larder\n}\nnamespace Deck {\nclass Helm\n}\nStove --> Kettle\nStove *-- Larder\nHelm ..> Stove\nHelm --> Compass";
    try expectFramed(source, 80, &.{
        "┌─ Deck ───────┐",
        "┌─│───┤ Helm │   │/│ │   └─────┬┘   │/│ │         ┊    │/│ └──────────────┘/│           └╌╌╌╌╌╌╌┐/▼                   ┊/──┐    ┌─ Galley ────/s │    │            ┊/──┘    │            ▼",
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
    const source = "classDiagram\nnamespace Outer {\nclass A {\n+x\n+f()\n}\n}\nnamespace Plants {\nclass Plant {\n+bloom() month\n}\nclass Orchid {\n+r\n}\nclass Clover {\n+s\n}\n" ++
        "}\nclass Fir {\n+h\n}\nPlant <|-- Orchid\nPlant <|-- Clover\nPlant <|-- Fir\nA --> Plant : uses\nA --> Orchid\nA --> Clover\nnote for A \"the A\"";
    try expectFramed(source, 80, &.{
        "└┬──┬─┬┬┘   │/ │  ┊ │└────│─┐/─┘  ┊ │     │ │/    ┊ └───┐ │ │",
        "          │           │   │/┌─ Plants ─────────────────────┐/│         │           │   │    │/│         │          uses │    │/│    ┌────┘           │   │    │",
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
    try expectFramed("classDiagram\ndirection RL\nnamespace Harbour {\nclass Pier\n}\nTug ..> Pier\nFerry ..> Pier\nYacht ..> Pier\nBarge ..> Pier", 80, &.{"      │ ┌╌╌┤/─┐    │ ┊  └/ │◀╌╌╌│╌┘  ┌/ │◀╌╌╌│╌╌╌╌┤/ │    │    └/ │    │    ┌/ │◀╌╌╌│╌╌╌╌┤/ │    │    └/ │◀╌╌╌│╌┐  ┌/─┘    │ └╌╌┤"});
}

test "labelled relations into one class across a frame each keep their line and their label" {
    defer @import("../kit_test.zig").reset();
    try expectFramed("classDiagram\ndirection LR\nnamespace Studio {\nclass Mixer\n}\nSinger --> Mixer : mic\nGuitar --> Mixer : line in\nDrums --> Mixer : overheads\nKeys --> Mixer", 80, &.{"├──┐ │              ┌──/┘  └─│────mic──────▶│ M/┐    │              │/├────│───line in───▶│/┘    │              │/     │              │/─────│───overheads─▶│/   ┌─│─────────────▶│/   │ │              └──/───┘ │"});
}

test "relations out of one class with compartments across a frame take a port each, in the order of their targets" {
    defer @import("../kit_test.zig").reset();
    try expectFramed("classDiagram\ndirection LR\nnamespace Kitchen {\nclass Chef {\n+station String\n+plate() Dish\n+taste() bool\n}\n}\nChef --> Grill\nChef --> Fryer\nChef ..> Oven\nChef --> Sink\nChef ..> Pass", 80, &.{
        "   ├───│───▶│/   │   │    └─/   │   │    ┌─/   ├───│───▶│/   │   │    └─/   ├╌╌╌│╌┐  ┌─/┬─┬┘   │ └╌▶│/┊ │    │    └─/───────┘    ┌─/┊ └────────▶│/┊           └─/┊           ┌─/└╌╌╌╌╌╌╌╌╌╌▶│",
    });
}

test "dependencies from one namespace into another never share a trunk" {
    defer @import("../kit_test.zig").reset();
    try expectFramed("classDiagram\ndirection LR\nnamespace Desk {\nclass Editor\n}\nnamespace Press {\nclass Plate\nclass Roller\nclass Tray\n}\nEditor ..> Plate\nEditor ..> Roller\nEditor ..> Tray", 80, &.{
        "─┐   │    │ ┌╌▶│/ ├╌╌╌│╌╌╌╌│╌┘  └─/ │   │    │    ┌─/ ├╌╌╌│╌╌╌╌│╌╌╌▶│/ │   │    │    └─/ ├╌╌╌│╌╌╌╌│╌┐  ┌─/─┘   │    │ └╌▶│",
    });
}

test "a relation into a namespace goes round the class in its way" {
    defer @import("../kit_test.zig").reset();
    try expectFramed("classDiagram\nnamespace Hive {\nclass Queen\nclass Worker\nclass Comb\n}\nQueen --> Worker\nWorker *-- Comb\nKeeper ..> Comb", 80, &.{
        "└───────┬┘/        └╌╌┐/           ┊",
        " ┌───────┐ ┊/ │ Queen │ ┊/ └───┬───┘ ┊/     │     ┊/     ▼     ┊/┌────────┐ ┊/│ Worker │ ┊/└────────┘ ┊/     ◆     ┊/     │     ┊/ ┌───┴──┐  ┊/ │ Comb │◀╌┘",
    });
}

test "a relation crossing two frames goes round a class and keeps its head on its own run" {
    defer @import("../kit_test.zig").reset();
    try expectFramed("classDiagram\nnamespace Yard {\nclass Gate\n}\nnamespace Shed {\nclass Rack\nclass Bin\nclass Hook\n}\nGate --> Rack\nRack *-- Bin\nBin *-- Hook\nGate --> Hook", 80, &.{
        "│ Gate │/└───┬─┬┘/    │ │",
        "    │ └──┐/    ▼    │/┌──────┐ │/│ Rack │ │/└──────┘ │/    ◆    │/    │    │/ ┌──┴──┐ │/ │ Bin │ │/ └─────┘ │/    ◆    │/    │    │/┌───┴──┐ └┐/│ Hook │◀─┘",
    });
}

test "a dependency and an association to one class across frames draw apart" {
    defer @import("../kit_test.zig").reset();
    const source = "classDiagram\ndirection LR\nnamespace Lab {\nclass Probe {\n+depth int\n+dip() void\n}\n}\nnamespace Bench {\nclass Meter {\n+volts float\n+zero() void\n}\nclass Scope\n}\n" ++
        "Probe --> Scope\nProbe --> Meter\nProbe ..> Meter";
    try expectFramed(source, 80, &.{"┤   │  ┌─│───▶│ +volts/├───│──┘ │    ├───────/┤   │    │ ┌╌▶│ +zero(/├╌╌╌│╌╌╌╌│╌┘  └───────/│   │    │    ┌───────/├───│────│───▶│ Scope"});
}

test "multiplicities on a relation that leaves a namespace keep a row clear of the frame" {
    defer @import("../kit_test.zig").reset();
    const source = "classDiagram\nnamespace Orchard {\nclass Picker\nclass Sorter\n}\nnamespace Cellar {\nclass Crate\n}\nPicker \"2\" --> \"0..9\" Crate\nSorter \"1\" --> \"3\" Crate";
    try expectFramed(source, 80, &.{"┬┘    └──┬───/│2       │1/│        │/─────────────/│        │/└──┐     │/ar ──────────/   │     │/   │0..9 │3/   ▼     ▼"});
}

test "multiplicities are drawn when a namespace stands among classes declared before it" {
    defer @import("../kit_test.zig").reset();
    const source = "classDiagram\nclass Z\nclass Y\nnamespace Galley {\nclass Cook\nclass Steward\n}\nCook \"2\" --> \"5\" Steward\nY \"7\" --> \"8\" Z\nSteward \"3\" --> \"4\" Y";
    try expectFramed(source, 80, &.{" └┬──────/  │3/  │/─────────/  │/  │/┌─┘ ┌───┐/└──▶│ Y │/  4 └─┬─┘/      │7/      │/      │/      │/      │8/      ▼"});
}

test "multiplicities at one class on relations across frames each stand under their own line" {
    defer @import("../kit_test.zig").reset();
    try expectFramed("classDiagram\ndirection RL\nnamespace Bank {\nclass Teller\n}\nnamespace Vault {\nclass Coin\nclass Note\nclass Bond\n}\nTeller \"2\" --> Coin\nTeller \"5\" --> Note\nTeller \"9\" --> Bond", 80, &.{
        "─│────│───┤ Teller/ │    │  2│/ │    │   │/─│────│───┤/ │    │  5│/ │    │   │/─│────│───┤/ │    │  9│",
    });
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
    try expectDrawn("classDiagram\nGardener \"1\" --> \"*\" Hedge : prunes", 80, &.{ "└─────┬────┘/      │1", "│*/▼" });
}

test "a multiplicity stands below a horizontal end run" {
    defer @import("../kit_test.zig").reset();
    try expectDrawn("classDiagram\ndirection LR\nGardener \"1\" --> \"*\" Hedge : prunes", 80, &.{"│ Gardener ├───prunes───▶│ Hedge │/└──────────┘1          * └───────┘"});
}

test "a multiplicity keeps off the diamond and its base and stays on its own relation" {
    defer @import("../kit_test.zig").reset();
    try expectDrawn("classDiagram\nLoom *-- \"2\" Beam\nLoom o-- \"0..12\" Shuttle", 80, &.{"     ◆ ◇/┌────┘ └─────┐/│            │/│2           │0..12"});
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
    try expectClaims(try flat(three_in_a_row, 58), &.{"│ Draft ├───▶│ Review │◇──────┤ Proof ├╌╌╌╌╌╌╌╌▶│ Print │/└───────┘1  2..4──────┘ *    1└───────┘0..3   * └───────┘"});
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
    try expectDrawn("classDiagram\nPilot \"1\" --> \"*\" Flight\nFlight \"1\" o-- \"2..*\" Leg\nPilot <|-- Captain", 80, &.{
        "   └─┬─────┘/     │1   △/     │    │/┌────┘    │/│         └───┐/│*            │/▼             │",
        "◇/│1",
        "   │2..*/┌──┴──┐",
    });
}

const three_in_a_row = "classDiagram\ndirection LR\nDraft \"1\" --> \"2..4\" Review\nReview \"*\" o-- \"1\" Proof\nProof \"0..3\" ..> \"*\" Print\n";

test "no drawing leaves an end label out" {
    defer @import("../kit_test.zig").reset();
    const cases = [_]struct { []const u8, []const u8, []const u32 }{
        .{ "a plain relation", "classDiagram\nGardener \"1\" --> \"*\" Hedge : prunes\n", &.{80} },
        .{ "a plain self relation", "classDiagram\nNode \"1\" --> \"*\" Node : next\n", &.{80} },
        .{ "a label beside a decoration's base", "classDiagram\nGardener \"1\" --> \"1..*\" Hedge", &.{80} },
        .{ "a route that ends at the tip still holds its end label under the tip", "classDiagram\nK0 <|-- K1\nK1 --* K0\nK1 <--> \"e1\" K0\nK1 \"x\" --> K0", &.{80} },
        .{ "a wide multiplicity across the layers gets a run long enough to keep its own half", "classDiagram\ndirection LR\nA \"1\" --> \"0..some\" B\n", &.{ 60, 120 } },
        .{ "the same, right to left", "classDiagram\ndirection RL\nA \"0..some\" --> B\n", &.{ 60, 120 } },
        .{ "the same, a short one", "classDiagram\ndirection LR\nA \"1\" --> \"0..5\" B\n", &.{ 60, 120 } },
        .{ "two lines leaving one class each keep room for their multiplicity there", "classDiagram\nGardener \"1\" --> \"*\" Hedge\nGardener \"1\" --> \"*\" Orchard\n", &.{ 60, 120 } },
        .{ "lines meeting one class each keep room for their multiplicity at its heads", "classDiagram\nHedge \"*\" --> \"1\" Gardener\nOrchard \"*\" --> \"1\" Gardener\n", &.{ 60, 120 } },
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
    const s = try settle("classDiagram\nnamespace Cellar {\nclass Crate\nclass Cask\n}\nCrate \"6\" --> \"1\" Cask\nCooper \"1\" --> \"4\" Crate", 80);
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
    try expectDrawn("classDiagram\nGardener \"1\" --> \"1..*\" Hedge", 80, &.{ "│1..*/▼ ", "┬/│1" });
    try expectDrawn("classDiagram\nGardener \"1\" --> \"*\" Hedge", 80, &.{"┬/│1"});
}

test "every decoration's base is its label's first host: triangle, diamonds and circle alike" {
    defer @import("../kit_test.zig").reset();
    for ([_][2][]const u8{ .{ "<|--", "△ /│1" }, .{ "*--", "◆ /│1" }, .{ "o--", "◇ /│1" }, .{ "()--", "○ /│1" } }) |c| {
        const source = try std.fmt.allocPrint(kit.arena(), "classDiagram\nGardener \"1\" {s} \"*\" Hedge\n", .{c[0]});
        try expectClaims(try flat(source, 80), &.{c[1]});
        try t.expectEqualStrings("", try omitted(try settle(source, 80)));
    }
}

test "below a horizontal decorated end the label starts under the base, not under the decoration" {
    defer @import("../kit_test.zig").reset();
    const source = "classDiagram\ndirection LR\nGardener \"1\" *--> \"1..*\" Hedge";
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
    const drawing = (try settle("classDiagram\nMast \"1\" --> \"0..some\" Sail\nMast \"1\" --> \"0..some\" Flag\nMast \"1\" --> \"0..some\" Lamp\n", 30)).chosen.cand.sketch;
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
    try expectHonestInk("classDiagram\nBand *-- Drummer\nBand *-- Singer\nBand o-- Roadie\nBand o-- Van\nBand o-- Manager\nSinger *-- Mic\nVan *-- Axle", &.{ .TD, .BT }, &.{ 30, 33, 40, 80 });
}

test "a run under a crowded parent never crosses a sibling's diamond base" {
    defer @import("../kit_test.zig").reset();
    const source = "classDiagram\nInstrument <|-- Violin\nInstrument <|-- Cello\nInstrument <|-- Harp\nInstrument <|-- Oboe\nInstrument <|-- Flute\nViolin *-- String\nCello *-- String\n" ++
        "Harp *-- String\nOboe *-- Reed\nInstrument o-- Player\nInstrument o-- Maker";
    try expectHonestInk(source, &.{ .TD, .BT, .LR }, &.{ 30, 40, 60, 120 });
}

test "a relation never runs down another class's border" {
    defer @import("../kit_test.zig").reset();
    const source = "classDiagram\ndirection TB\n%% an observatory at night\nnote \"Angles in degrees\"\nnamespace Mechanics {\nclass Fork\nclass Gearbox\n}\n" ++
        "class Mount {\n<<interface>>\n+slew(az, alt) void\n}\nclass Telescope {\n<<abstract>>\n+String name\n#aperture : Millimetres\n+String site$\n" ++
        "~List~Mirror~ mirrors\n+point(target) bool\n+expose()* Image\n+park()$ void\n}\nclass Refractor\nRefractor : +double tubeLength\n" ++
        "Refractor : +collimate() void\nclass Reflector[\"Mirror telescope\"]\nclass `Dish No.3`\nclass Camera {\n-int gain\n" ++
        "+shoot(Duration span, Filter through) Image\n+bins() Map~Band,List~int~~\n}\nclass Stack~F~ {\n-F frames\n+merge() F\n}\nclass Band {\n" ++
        "<<enumeration>>\nRADIO\nINFRARED\nVISIBLE\n}\nclass Dome\n<<building>> Dome\nMount <|.. Fork : drives\nTelescope --> Mount : sits on\n" ++
        "Telescope <|-- Refractor : glass\nTelescope <|-- Reflector\nTelescope <|-- `Dish No.3`\nReflector -- Mirror : polished\nMirror .. Coating : recoated\n" ++
        "Dome o-- Telescope : houses\nDome *-- \"2\" Shutter\nDome \"1\" o-- \"0..2\" Technician\nAstronomer <--> Telescope : books\n" ++
        "Astronomer \"1\" --> \"*\" Logbook : keeps\nLogbook *--* Entry\nCamera --|> Sensor : is a\nSensor <|--|> Detector\nFilter --* Camera : slots into\n" ++
        "Camera ..> Stack~F~ : feeds\nCamera \"1..*\" --> \"n\" Band\nCamera --() Usb\nFits ()-- Camera\n" ++
        "note for Camera \"Cooled before use\\nwarm frames are dropped\"\nclassDef dim fill:#223,stroke:#99c\nclass Technician:::dim\n" ++
        "cssClass \"Coating,Fits\" dim\nstyle Logbook fill:#ffd\nclick Dome href \"https://example.org/dome\" \"Dome status\"";
    try expectHonestInk(source, &.{ .TD, .BT }, &.{ 60, 90, 120 });
}

test "the trees of a wide hierarchy never meet each other's ink" {
    defer @import("../kit_test.zig").reset();
    const source = "classDiagram\nGarment <|-- Coat\nGarment <|-- Shirt\nGarment <|-- Trousers\nGarment <|-- Scarf\nGarment <|-- Glove\nCoat *-- Button\nShirt *-- Button\n" ++
        "Trousers *-- Button\nCoat *-- Lining\nTrousers *-- Lining\nGarment o-- Tailor\nTailor o-- Thimble";
    try expectHonestInk(source, &.{ .TD, .BT, .LR, .RL }, &.{ 40, 60, 120 });
}

test "two realizations of one interface keep apart beside a sideways port" {
    defer @import("../kit_test.zig").reset();
    const source = "classDiagram\nclass Codec {\n<<interface>>\n+name String\n+encode(Frame f) Bytes\n}\nclass Opus {\n+bitrate int\n+encode(Frame f) Bytes\n}\nclass Flac\n" ++
        "Codec <|.. Opus\nCodec <|.. Flac\nPlayer --> Codec : picks\nOpus *-- Packet";
    try expectHonestInk(source, &.{ .TD, .BT, .LR, .RL }, &.{ 40, 60, 120 });
}

test "a shared tree never closes a loop of ink" {
    defer @import("../kit_test.zig").reset();
    const source = "classDiagram\nclass Midi {\n+port int\n+chan\n+arm() void\n}\nclass Synth {\n+note() void\n+pitch() void\n}\nclass Delay {\n+beats int\n}\nclass Track {\n+gain int\n+name\n+cut() void\n}\n" ++
        "class Audio {\n+trim() void\n+split() void\n}\nTrack <|-- Rack\nTrack <|-- Audio\nTrack <|-- Synth\nTrack <|-- Midi\nDelay --o Rack\nSynth --o Rack\nMidi --o Rack\nDelay -- Midi";
    try t.expectEqual(0, (try ink_faults.loopEdges(kit.arena(), (try settle(source, 60)).chosen.report.lattice)).len);
}

test "sharing never turns a direction the separate lines keep" {
    defer @import("../kit_test.zig").reset();
    const source = "classDiagram\nclass Recipe {\n+serves int\n}\nclass Sauce {\n+simmer() void\n+strain() void\n}\nMenu o-- Soup\nMenu o-- Roast\nMenu o-- Salad\nMenu o-- Sauce\n" ++
        "Soup ..|> Recipe\nRoast ..|> Recipe\nSalad ..|> Recipe\nSauce ..|> Recipe";
    try t.expectEqual(.TD, (try settle(source, 58)).chosen.cand.sketch.direction);
}

test "links with one more link at their class still share where the closure allows" {
    defer @import("../kit_test.zig").reset();
    try t.expectEqual(1, (try settle("classDiagram\nDesk -- Lamp\nDesk -- Chair\nDesk -- Shelf\nLamp -- Chair\nChair -- Rug\n", 90)).chosen.cand.sketch.rails.len);
}

test "an end label too wide to place keeps the declared direction" {
    defer @import("../kit_test.zig").reset();
    const s = try settle("classDiagram\nA \"1\" --> \"0..twentyfive_chars_long_x\" B\n", 28);
    try t.expectEqual(.TD, s.chosen.cand.sketch.direction);
    try t.expect(std.mem.indexOf(u8, try omitted(s), "0..twentyfive_chars_long_x") != null);
}

test "an end label is never as near another relation's corner as its own line" {
    defer @import("../kit_test.zig").reset();
    const source = "classDiagram\nclass Editor {\n+String desk\n+assign() Story\n}\nclass Photo {\n+int width\n}\nEditor \"1\" --> \"*\" Story : assigns\nStory \"1\" --> \"0..4\" Photo : shows\n" ++
        "Agency \"1\" --> \"*\" Photo : sells\nAgency \"2\" --> \"*\" Story";
    try expectClaims(try flat(source, 120), &.{ "0×* ┌", "0×* ┐" });
}

test "relations crossing a frame never merge their lines, and the frame stays" {
    defer @import("../kit_test.zig").reset();
    for ([_][]const u8{
        "classDiagram\ndirection RL\nnamespace Harbour {\nclass Pier\n}\nTug ..> Pier\nFerry ..> Pier\nYacht ..> Pier\nBarge ..> Pier\n",
        "classDiagram\ndirection LR\nnamespace Desk {\nclass Editor\n}\nnamespace Press {\nclass Plate\nclass Roller\nclass Tray\n}\nEditor ..> Plate\nEditor ..> Roller\nEditor ..> Tray\n",
        "classDiagram\nnamespace Yard {\nclass Gate\n}\nnamespace Shed {\nclass Rack\nclass Bin\nclass Hook\n}\nGate --> Rack\nRack *-- Bin\nBin *-- Hook\nGate --> Hook\n",
        "classDiagram\nnamespace Hive {\nclass Queen\nclass Worker\nclass Comb\n}\nQueen --> Worker\nWorker *-- Comb\nKeeper ..> Comb\n",
        "classDiagram\nnamespace Cellar {\nclass Barrel\nclass Tap\nclass Rack\n}\nVintner *-- Barrel\nBarrel o-- Tap\nRack o-- Barrel\nTaster --> Tap\nVintner ..> Taster\n",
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
    const source = "classDiagram\nBaker \"b1\" --> \"lf\" Loaf : kneads\nLoaf \"l2\" *-- \"cr\" Crust\nGrocer \"g3\" ..> \"tl\" Till";
    const ends = [_][3][]const u8{ .{ "b1", "Baker", "Loaf" }, .{ "lf", "Loaf", "Baker" }, .{ "l2", "Loaf", "Crust" }, .{ "cr", "Crust", "Loaf" }, .{ "g3", "Grocer", "Till" }, .{ "tl", "Till", "Grocer" } };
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
        try t.expectEqual(0, ink_faults.strayHeads((try settle("classDiagram\nTrunk o-- Bough\nTrunk o-- Knot\nBough <|-- Trunk\nBough <|-- Twig\nKnot <|-- Burl\n", w)).chosen.report.lattice));
    }
}

test "an undecorated back edge keeps its own lane beside another back edge" {
    defer @import("../kit_test.zig").reset();
    const source = "classDiagram\ndirection BT\nWell *-- Pump\nPump *-- Tank\nTank -- Well\nTank .. Well\nTank ..> Pump";
    for ([_]u32{ 60, 90, 120 }) |w| try t.expectEqual(0, try meets(try settle(source, w)));
}

test "un-keying a stray inside a drawing with a namespace drops the key of the relation whose ink strayed" {
    defer @import("../kit_test.zig").reset();
    const source = "classDiagram\ndirection LR\nnamespace Yard {\nclass Hull\n}\nSloop --|> Vessel\nSloop --|> Hull\nSloop --|> Yacht\nYacht ..|> Boat\nYacht ..|> Craft";
    const s = try settle(source, 90);
    try t.expect(s.graph.clusters.len == 1);
    var unkeyed: std.ArrayList(u32) = .empty;
    for ((try kit.classGraph(source)).edges, s.graph.edges) |before, after| if (before.share_key != null and after.share_key == null) try unkeyed.append(kit.arena(), after.id);
    try t.expectEqualSlices(u32, &.{2}, unkeyed.items);
    const e = s.graph.edgeById(2).?;
    const ends = [_][]const u8{ s.graph.nodeById(e.from).?.raw_id, s.graph.nodeById(e.to).?.raw_id };
    try t.expect(std.mem.eql(u8, ends[0], "Sloop") and std.mem.eql(u8, ends[1], "Yacht") or std.mem.eql(u8, ends[0], "Yacht") and std.mem.eql(u8, ends[1], "Sloop"));
}
