const std = @import("std");
const prim = @import("types.zig");

const displayWidth = prim.displayWidth;
const wrapToWidth = prim.wrapToWidth;

test "prim: wrapToWidth splits on spaces, hard breaks and grapheme boundaries" {
    const a = std.testing.allocator;
    const family = "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}";
    const Row = struct { text: []const u8, cap: u32, want: ?[]const []const u8 = null, first: ?[]const u8 = null };
    const rows = [_]Row{
        .{ .text = "the quick brown fox", .cap = 10, .want = &.{ "the quick", "brown fox" } },
        // Width 0 is the "do not wrap" guard.
        .{ .text = "anything here", .cap = 0, .want = &.{"anything here"} },
        .{ .text = "alpha\nbeta gamma", .cap = 99, .want = &.{ "alpha", "beta gamma" } },
        .{ .text = "one two\nthree four five", .cap = 8, .want = &.{ "one two", "three", "four", "five" } },
        .{ .text = "abcdefghij", .cap = 4, .want = &.{ "abcd", "efgh", "ij" } },
        .{ .text = "hi superlongword", .cap = 6, .first = "hi" },
        .{ .text = "日本語テスト", .cap = 4 },
        .{ .text = "e\u{0301}e\u{0301}e\u{0301}", .cap = 2, .want = &.{ "e\u{0301}e\u{0301}", "e\u{0301}" } },
        // A cluster wider than the cap still advances one glyph per line.
        .{ .text = family ++ family, .cap = 1, .want = &.{ family, family } },
    };
    for (rows) |row| {
        const lines = try wrapToWidth(a, row.text, row.cap);
        defer a.free(lines);
        if (row.want) |want| {
            try std.testing.expectEqual(want.len, lines.len);
            for (want, lines) |w, l| try std.testing.expectEqualStrings(w, l);
        }
        if (row.first) |first| try std.testing.expectEqualStrings(first, lines[0]);
        if (row.cap > 1) for (lines) |l| try std.testing.expect(displayWidth(l) <= row.cap);
    }
}

test "prim: wrapToWidth never exceeds its cap on text the strict measure rejects" {
    const a = std.testing.allocator;
    const inputs = [_][]const u8{
        "e\u{0301}\u{200B}e\u{0301}e\u{0301}",
        "\u{00AD}e\u{0301}e\u{0301}e\u{0301}",
        "e\u{0301}\x01e\u{0301}e\u{0301}",
        "e\u{0301}\xffe\u{0301}e\u{0301} \x80\x80e\u{0301}",
    };
    for (inputs) |text| {
        var cap: u32 = 1;
        while (cap <= 4) : (cap += 1) {
            const lines = try wrapToWidth(a, text, cap);
            defer a.free(lines);
            for (lines) |line| try std.testing.expect(displayWidth(line) <= cap);
        }
    }
    const three = try wrapToWidth(a, "\u{00AD}e\u{0301}e\u{0301}e\u{0301}", 3);
    defer a.free(three);
    try std.testing.expectEqual(@as(usize, 2), three.len);
    try std.testing.expectEqualStrings("\u{00AD}e\u{0301}e\u{0301}", three[0]);
    try std.testing.expectEqualStrings("e\u{0301}", three[1]);
}

test "prim: a diamond end points at nothing" {
    try std.testing.expect(!prim.directional(.diamond_filled));
    try std.testing.expect(!prim.directional(.diamond_hollow));
    try std.testing.expect(!prim.blocks(.diamond_filled, .none));
    try std.testing.expect(prim.blocks(.diamond_hollow, .filled));
}

test "wrapAtSpaces breaks only at spaces and keeps a long word whole" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var lines: std.ArrayListUnmanaged([]const u8) = .empty;
    try prim.wrapAtSpaces(a, &lines, "Big TransactionLedger Of Things", 8);
    const want = [_][]const u8{ "Big", "TransactionLedger", "Of", "Things" };
    try std.testing.expectEqual(want.len, lines.items.len);
    for (want, lines.items) |w, got| try std.testing.expectEqualStrings(w, got);
}

test "line breaks become the label line break; a break marker tolerates blanks and a slash" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const lb = [_]u8{prim.LINE_BREAK};
    for ([_][2][]const u8{
        .{ "a<br>b<BR />c\\nd<br", "a" ++ lb ++ "b" ++ lb ++ "c" ++ lb ++ "d<br" },
        .{ "a<br  />b<br/>c<br\t>d", "a" ++ lb ++ "b" ++ lb ++ "c" ++ lb ++ "d" },
        .{ "plain <b> text", "plain <b> text" },
    }) |c| try std.testing.expectEqualStrings(c[1], try prim.labelBreaks(arena.allocator(), c[0]));
}
