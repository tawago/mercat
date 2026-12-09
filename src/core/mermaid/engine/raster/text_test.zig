const std = @import("std");
const kit = @import("../../kit_test.zig");
const lattice = @import("../lattice.zig");
const lw = @import("text.zig");
const prim = @import("prim");

const testing = std.testing;

test "prepare: one cell per grapheme head; cell_count follows prim.displayWidth except a tab claims one cell" {
    defer @import("../../kit_test.zig").reset();
    const a = kit.arena();

    const family = "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}";
    const Row = struct { text: []const u8, cells: usize, cell_count: u32, width: ?u32 = null };
    const rows = [_]Row{
        .{ .text = "", .cells = 0, .cell_count = 0 },
        .{ .text = "hello world", .cells = 11, .cell_count = 11 },
        .{ .text = "A日B語C", .cells = 5, .cell_count = 7 },
        .{ .text = "cafe\u{0301}", .cells = 4, .cell_count = 4 },
        .{ .text = "\u{1F680}", .cells = 1, .cell_count = 2 },
        .{ .text = family, .cells = 1, .cell_count = 2 },
        .{ .text = "\u{1F1EF}\u{1F1F5}", .cells = 1, .cell_count = 2 },
        .{ .text = "\u{2764}\u{FE0F}", .cells = 1, .cell_count = 2 },
        .{ .text = "\u{2764}", .cells = 1, .cell_count = 1 },
        .{ .text = "\u{1F44D}\u{1F3FD} OK", .cells = 4, .cell_count = 5 },
        .{ .text = "a\xffb", .cells = 3, .cell_count = 3 },
        .{ .text = "a\tb", .cells = 3, .cell_count = 3, .width = 5 },
        .{ .text = "e\u{0301}" ++ [_]u8{prim.LINE_BREAK} ++ "x", .cells = 3, .cell_count = 3 },
    };
    for (rows) |r| {
        var table: lw.GlyphTable = .{ .allocator = a };
        const run = try table.run(r.text);
        try testing.expectEqual(r.cells, run.cells.len);
        try testing.expectEqual(r.cell_count, run.cell_count);
        try testing.expectEqual(r.width orelse r.cell_count, run.width);
        try testing.expectEqual(r.width orelse r.cell_count, prim.displayWidth(r.text));
    }

    var table: lw.GlyphTable = .{ .allocator = a };
    const run = try table.run("e\u{0301}\u{1F680}e\u{0301} 日");
    try testing.expect(lattice.isGlyphRef(run.cells[0].value));
    try testing.expectEqual(@as(u8, 1), run.cells[0].span);
    try testing.expectEqual(@as(u21, 0x1F680), run.cells[1].value);
    try testing.expectEqual(@as(u8, 2), run.cells[1].span);
    try testing.expectEqual(run.cells[0].value, run.cells[2].value);
    try testing.expectEqual(@as(u21, ' '), run.cells[3].value);
    try testing.expectEqual(@as(u21, '日'), run.cells[4].value);
    try testing.expectEqual(@as(u8, 2), run.cells[4].span);

    const with_sentinel = try table.run("e\u{0301}" ++ [_]u8{prim.LINE_BREAK} ++ "x");
    try testing.expectEqual(run.cells[0].value, with_sentinel.cells[0].value);
    try testing.expectEqual(@as(u21, ' '), with_sentinel.cells[1].value);
    const malformed = try table.run("a\xffe\u{0301}");
    try testing.expectEqual(@as(u21, 0xFF), malformed.cells[1].value);
    try testing.expectEqual(run.cells[0].value, malformed.cells[2].value);

    const glyphs = table.entries.items;
    try testing.expectEqual(@as(usize, 1), glyphs.len);
    try testing.expectEqualStrings("e\u{0301}", glyphs[0].bytes);
    try testing.expectEqual(@as(u8, 1), glyphs[0].width);
}

test "the glyph table owns its bytes" {
    defer @import("../../kit_test.zig").reset();
    const a = kit.arena();

    var scratch = [_]u8{ 'e', 0xCC, 0x81 };
    var table: lw.GlyphTable = .{ .allocator = a };
    const ref = try table.intern(&scratch, 1);
    try testing.expectEqual(ref, try table.intern("e\u{0301}", 1));
    scratch[0] = 'x';
    const glyphs = table.entries.items;
    try testing.expectEqual(@as(usize, 1), glyphs.len);
    try testing.expectEqualStrings("e\u{0301}", glyphs[0].bytes);
    try testing.expectEqual(lattice.glyphRef(0), ref);
}

test "a run write lays every cell out in order, resets each, and claims exactly cell_count cells" {
    defer @import("../../kit_test.zig").reset();
    const dirty: lattice.Cell = .{ .occupant = .{ .edge_segment = .{ .edge = 3, .kind = .thick, .role = .fan_out_rail } }, .neighbours = kit.arms("nesw"), .stroke_kind = .dotted, .shape = .cylinder };
    var buf: [5]lattice.Cell = @splat(dirty);
    var lat: lattice.Lattice = .{ .width = 5, .height = 1, .cells = &buf };
    const cells = [_]lw.LabelCell{ .{ .value = 'a', .span = 1 }, .{ .value = '日', .span = 2 }, .{ .value = lattice.glyphRef(0), .span = 1 } };
    lw.writeRun(&lat, 0, 0, .{ .cells = &cells, .cell_count = 4, .width = 4 });
    const want = [_]lattice.Occupant{ .{ .label_char = 'a' }, .{ .label_char = '日' }, .label_cont, .{ .label_char = lattice.glyphRef(0) } };
    for (want, buf[0..4]) |occupant, got| try testing.expectEqualDeep(lattice.Cell{ .occupant = occupant, .neighbours = .{} }, got);
    try testing.expectEqualDeep(dirty, buf[4]);
}
