const std = @import("std");
const kit = @import("../kit_test.zig");
const render = @import("render.zig").render;

const t = std.testing;

fn draw(source: []const u8, width: u32) ![]const u8 {
    t.log_level = .err;
    const result = try render(kit.arena(), source, .{ .max_width = width });
    try t.expect(!result.is_fallback);
    return result.output;
}

fn expectDrawn(want: []const u8, source: []const u8, width: u32) !void {
    try t.expectEqualStrings(want, try draw(source, width));
}

fn expectHolds(drawn: []const u8, parts: []const []const u8) !void {
    for (parts) |part| if (std.mem.indexOf(u8, drawn, part) == null) {
        std.debug.print("missing: {s}\nin:\n{s}\n", .{ part, drawn });
        return error.Missing;
    };
}

test "one relationship takes three rows and no blank ones" {
    defer kit.reset();
    try expectDrawn(
        \\┌───┐          ┌───┐
        \\│ A ├────x─────┤ B │
        \\└───┘||      o{└───┘
    , "erDiagram\n  A ||--o{ B : x\n", 80);
}

test "each relationship of an entity leaves by its own line, round the other boxes" {
    defer kit.reset();
    try expectDrawn(
        \\┌──────────┐
        \\│ CUSTOMER ├───┐
        \\│          │|| │             ┌───────┐                   ┌──────┐
        \\│          │   └───places────┤ ORDER ├──────contains─────┤ LINE │
        \\│          ├╌╌╌┐          o{ └───────┘   ||            |{└──────┘
        \\└──────────┘}| ┊             ┌─────────┐
        \\               └╌╌╌╌uses╌╌╌╌╌┤ ADDRESS │
        \\                           |{└─────────┘
    , "erDiagram\n  CUSTOMER ||--o{ ORDER : places\n  ORDER ||--|{ LINE : contains\n  CUSTOMER }|..|{ ADDRESS : uses\n", 100);
}

test "a diagram too wide for its row turns downward, and only a declared direction is said to have turned" {
    defer kit.reset();
    const source = "erDiagram\n  CUSTOMER ||--o{ ORDER : places\n  ORDER ||--|{ LINE : contains\n";
    const drawn = try draw(source, 20);
    try expectHolds(drawn, &.{ "│ CUSTOMER │\n└─────┬────┘\n      │||", "places", "│o{\n  ┌───┴───┐\n  │ ORDER │", "contains", "│ LINE │" });
    try t.expect(std.mem.indexOfScalar(u8, drawn, '[') == null);
}

test "a drawing wider than the width says beneath it that it is cut" {
    defer kit.reset();
    const drawn = try draw("erDiagram\nAn_entity_name_that_no_row_of_fifty_cells_could_hold ||--o{ B : x", 50);
    try expectHolds(drawn, &.{ "»", "\n\n[the diagram is ", " columns wide and is cut at 50]" });
    var rows = std.mem.splitScalar(u8, drawn, '\n');
    while (rows.next()) |row| try t.expect(@import("prim").displayWidth(row) <= 50);
}

test "attributes line up in columns under the name" {
    defer kit.reset();
    try expectDrawn(
        \\┌──────────────────────────┐
        \\│        Motor car         │
        \\├──────────────────────────┤
        \\│ string    plate PK       │
        \\│ list<int> axles    loads │
        \\└──────────────────────────┘
    , "erDiagram\nCAR[\"Motor car\"] {\n string plate PK\n list~int~ axles \"loads\"\n}", 80);
}

test "wide names and labels take two cells a character" {
    defer kit.reset();
    try expectDrawn(
        \\┌────────┐             ┌──────┐
        \\│ 利用者 ├────作成─────┤ 注文 │
        \\└────────┘||         o{└──────┘
    , "erDiagram\n利用者 ||--o{ 注文 : 作成", 80);
}

test "an entity related to itself has a loop with both marks and its label" {
    defer kit.reset();
    try expectHolds(try draw("erDiagram\nCREW |o--o{ CREW : leads", 80), &.{ "│ CREW ├", "|o", "o{", "leads" });
}

test "a right-to-left drawing mirrors its marks" {
    defer kit.reset();
    try expectHolds(try draw("erDiagram\ndirection RL\nA }|--o{ B : x", 80), &.{ "│ B ├", "└───┘}o", "|{└───┘" });
}

test "a subgraph is a titled frame" {
    defer kit.reset();
    try expectHolds(try draw("erDiagram\nsubgraph Yard [The yard]\nCAR ||--|{ WHEEL : has\nend", 80), &.{ "┌─ The yard ─", "│ CAR ├", "┤ WHEEL │" });
}

test "text that is not drawn is told beneath the drawing" {
    defer kit.reset();
    const drawn = try draw("erDiagram\nsubgraph Yard\nCAR\nend\nsubgraph Bare\nend\nBUS ?? CAR\nYard ||--|| BUS : by", 80);
    try expectHolds(drawn, &.{
        "┘\n\n[not understood, not drawn: BUS ?? CAR]",
        "\n[a relationship to a subgraph is not drawn: Yard ||--|| BUS : by]",
        "\n[subgraph Bare holds no entity and is not drawn]",
    });
}

test "with no entity the source is shown, with a reason if there was text" {
    defer kit.reset();
    t.log_level = .err;
    const bare = try render(t.allocator, "erDiagram\n", .{});
    try t.expect(bare.is_fallback and bare.fallback_reason == null);
    const unread = try render(t.allocator, "erDiagram\n?? ??", .{});
    try t.expect(unread.is_fallback and unread.fallback_reason != null);
}
