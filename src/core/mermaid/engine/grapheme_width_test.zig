const std = @import("std");
const kit = @import("../kit_test.zig");
const entry = @import("../flowchart/entry.zig");

const testing = std.testing;
const Swap = [2][]const u8;

fn swapped(text: []const u8, swaps: []const Swap) ![]const u8 {
    var out = text;
    for (swaps) |s| out = try std.mem.replaceOwned(u8, kit.arena(), out, s[0], s[1]);
    return out;
}

fn expectDrawnLikeAscii(source: []const u8, swaps: []const Swap) !void {
    const plain = try entry.render(kit.arena(), source, .{ .max_width = 90 });
    const rich = try entry.render(kit.arena(), try swapped(source, swaps), .{ .max_width = 90 });
    try testing.expect(!plain.is_fallback and !rich.is_fallback);
    try testing.expectEqualStrings(try swapped(plain.output, swaps), rich.output);
}

test "emoji in node and edge labels take two cells everywhere: boxes close on one column and a return rail runs straight through its own label, exactly as with two ASCII letters" {
    defer @import("../kit_test.zig").reset();
    const emoji = [_]Swap{ .{ "QQ", "🚀" }, .{ "WW", "✅" }, .{ "ZZ", "🔥" } };
    try expectDrawnLikeAscii("flowchart TD\n    A[QQ Launch] --> B[WW Done]\n    A --> C[ZZ Hot]\n    C --> B\n", &emoji);
    try expectDrawnLikeAscii("flowchart TD\n    A[Start] -->|QQ go| B[Next]\n    B -->|WW ok| C[Done]\n    C -->|ZZ| A\n", &emoji);
}

test "a decomposed accent boxes exactly as wide as the precomposed one; ZWJ, flag, variation-selector and skin-tone labels box as two cells and survive verbatim" {
    defer @import("../kit_test.zig").reset();
    try expectDrawnLikeAscii("flowchart TD\n    A[caf1] --> B[caf2]\n    A --> C[na3ve]\n    C --> D[na4ve]\n", &.{ .{ "1", "é" }, .{ "2", "e\u{0301}" }, .{ "3", "ï" }, .{ "4", "i\u{0308}" } });
    for ([_][]const u8{ "👨‍👩‍👧", "🇯🇵", "❤️", "👍🏽" }) |glyph| {
        try expectDrawnLikeAscii("flowchart TD\n    A[QQ Team] --> B[End]\n", &.{.{ "QQ", glyph }});
    }
}

test "an all-ASCII diagram paints byte-for-byte: label padding, arrow gap and tee glyphs" {
    defer @import("../kit_test.zig").reset();
    const drawn = try entry.render(kit.arena(), "flowchart TD\n    A[Start] --> B[End]\n", .{ .max_width = 90 });
    try testing.expectEqualStrings(
        "┌───────┐    ┌─────┐\n" ++
            "│ Start ├───▶│ End │\n" ++
            "└───────┘    └─────┘\n",
        drawn.output,
    );
}
