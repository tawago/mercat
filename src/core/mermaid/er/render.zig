const std = @import("std");
const Allocator = std.mem.Allocator;
const prim = @import("prim");
const Scanner = @import("../scan.zig").Scanner;
const canvas_mod = @import("../shared/canvas.zig");
const Fit = @import("../shared/ladder.zig").Fit;

const marks = [2][4][2][]const u8{
    .{ .{ "||", "||" }, .{ "|o", "o|" }, .{ "}|", "}|" }, .{ "}o", "}o" } },
    .{ .{ "||", "||" }, .{ "o|", "|o" }, .{ "|{", "|{" }, .{ "o{", "o{" } },
};

const Relation = struct { from: usize, to: usize, ends: [2][]const u8, label: ?[]const u8 };

fn end(s: *Scanner, side: usize) ?[]const u8 {
    for (marks[side]) |mark| if (s.matchString(mark[0])) return mark[1];
    return null;
}

fn width(name: []const u8) i32 {
    return @max(@as(i32, @intCast(name.len)) + 4, 12);
}

pub fn render(allocator: Allocator, source: []const u8, max_width: u32) !Fit {
    var arena_state = std.heap.ArenaAllocator.init(allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var names: std.StringArrayHashMapUnmanaged(i32) = .empty;
    var relations: std.ArrayList(Relation) = .empty;
    var s = Scanner.init(arena, source);
    s.skipWhitespaceAndComments();
    while (!s.isAtEnd()) {
        s.skipToNextLine();
        s.skipWhitespaceAndComments();
        const from = s.name("-");
        if (from.len == 0) continue;
        s.skipWhitespace();
        const left = end(&s, 0);
        const right = if (left != null and (s.matchString("--") or s.matchString(".."))) end(&s, 1) else null;
        s.skipWhitespace();
        const to = if (right != null) s.name("-") else from;
        if (to.len == 0) continue;
        s.skipWhitespace();
        const a = (try names.getOrPut(arena, from)).index;
        const b = (try names.getOrPut(arena, to)).index;
        if (right != null) try relations.append(arena, .{ .from = a, .to = b, .ends = .{ left.?, right.? }, .label = s.labelAfterColon() });
    }
    if (names.count() == 0) return .{ .drawn = "" };

    var x: i32 = 1;
    for (names.keys(), names.values()) |name, *at| {
        at.* = x;
        x += width(name) + 8;
    }
    if (x > max_width) return .{ .too_wide = @intCast(x) };
    var canvas = try canvas_mod.Canvas.init(arena, @intCast(x), @intCast(8 + 2 * relations.items.len));
    for (names.keys(), names.values()) |name, at| {
        const rect: canvas_mod.Rect = .{ .x = at, .y = 1, .width = @intCast(width(name)), .height = 3 };
        canvas.drawBox(rect, prim.box.square);
        canvas.drawTextCentered(rect, name);
    }
    for (relations.items) |r| {
        const start = names.values()[r.from] + width(names.keys()[r.from]);
        const stop = names.values()[r.to];
        canvas.line(true, 2, @min(start, stop), @max(start, stop) + 1, @splat(canvas_mod.across), .edge);
        canvas.drawText(start + 1, 2, r.ends[0], .edge_label);
        canvas.drawText(stop - 3, 2, r.ends[1], .edge_label);
        const label = r.label orelse continue;
        canvas.drawText(@divFloor(start + stop, 2) - @divFloor(@as(i32, @intCast(label.len)), 2), 3, label, .edge_label);
    }
    return .{ .drawn = try canvas.toString(allocator) };
}

test "entities are boxed in order of first mention, and each relation shows its two ends and its label" {
    const source = "erDiagram\n    CUSTOMER ||--o{ ORDER : places\n    ORDER }|..|{ LINE-ITEM : contains\n    LINE-ITEM |o--o| p\n";
    const fit = try render(std.testing.allocator, source, 200);
    defer std.testing.allocator.free(fit.drawn);
    var rows = std.mem.tokenizeScalar(u8, fit.drawn, '\n');
    _ = rows.next();
    try std.testing.expectEqualStrings(" │ CUSTOMER │─||──o{─│  ORDER   │─}|──|{─│ LINE-ITEM │─o|──|o─│    p     │", rows.next().?);
    try std.testing.expectEqualStrings(" └──────────┘ places └──────────┘contains└───────────┘        └──────────┘", rows.next().?);
}
