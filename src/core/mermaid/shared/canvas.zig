const std = @import("std");
const Allocator = std.mem.Allocator;
const unicode = @import("unicode");
const Corners = @import("prim").box.Corners;

pub const Priority = enum(u8) { background = 0, edge = 2, edge_label = 3, node_border = 4, node_text = 5 };
pub const Rect = struct { x: i32, y: i32, width: u32, height: u32 };
const Cell = struct { char: u21 = ' ', priority: Priority = .background };
const continuation: u21 = 0;
const glyph_base: u21 = 0x110000;

pub const Canvas = struct {
    allocator: Allocator,
    cells: []Cell,
    width: u32,
    height: u32,
    glyphs: std.ArrayListUnmanaged([]const u8) = .empty,

    pub fn init(allocator: Allocator, width: u32, height: u32) !Canvas {
        const cells = try allocator.alloc(Cell, @as(usize, width) * height);
        @memset(cells, .{});
        return .{ .allocator = allocator, .cells = cells, .width = width, .height = height };
    }

    fn cell(self: *Canvas, x: i32, y: i32) ?*Cell {
        if (x < 0 or y < 0 or x >= self.width or y >= self.height) return null;
        return &self.cells[@as(usize, @intCast(y)) * self.width + @as(usize, @intCast(x))];
    }

    pub fn setChar(self: *Canvas, x: i32, y: i32, char: u21, priority: Priority) void {
        const c = self.cell(x, y) orelse return;
        const was = c.char;
        const crossing = (was == '─' and char == '│') or (was == '│' and char == '─');
        if (crossing and priority == .edge and c.priority == .edge) return;
        if (@backingInt(priority) < @backingInt(c.priority)) return;
        c.* = .{ .char = char, .priority = priority };
        if (char == continuation) return;
        if (was == continuation) if (self.cell(x - 1, y)) |lead| {
            lead.char = ' ';
        };
        if (self.cell(x + 1, y)) |next| if (next.char == continuation) {
            next.char = ' ';
        };
    }

    pub fn line(self: *Canvas, level: bool, at: i32, from: i32, to: i32, glyphs: [3]u21, priority: Priority) void {
        var i = from;
        while (i < to) : (i += 1) {
            const glyph = glyphs[if (i == to - 1) 2 else if (i == from) 0 else 1];
            if (level) self.setChar(i, at, glyph, priority) else self.setChar(at, i, glyph, priority);
        }
    }

    pub fn drawBox(self: *Canvas, r: Rect, corners: Corners) void {
        const right = r.x + @as(i32, @intCast(r.width)) - 1;
        const bottom = r.y + @as(i32, @intCast(r.height)) - 1;
        for (corners, [_]i32{ r.x, right, right, r.x }, [_]i32{ r.y, r.y, bottom, bottom }) |c, x, y| self.setChar(x, y, c, .node_border);
        for ([_]i32{ r.y, bottom }) |y| self.line(true, y, r.x + 1, right, @splat('─'), .node_border);
        for ([_]i32{ r.x, right }) |x| self.line(false, x, r.y + 1, bottom, @splat('│'), .node_border);
    }

    pub fn drawText(self: *Canvas, x: i32, y: i32, text: []const u8, priority: Priority) void {
        if (scalarTextWidth(text) == null) return;
        var col = x;
        var it = unicode.Iterator.init(text);
        while (it.next() catch unreachable) |grapheme| {
            self.setChar(col, y, singleScalar(grapheme.bytes).?, priority);
            col += @intCast(grapheme.width);
        }
    }

    pub fn drawTextCentered(self: *Canvas, r: Rect, text: []const u8) void {
        const width: i32 = @intCast(scalarTextWidth(text) orelse return);
        self.drawText(r.x + @divFloor(@as(i32, @intCast(r.width)) - width, 2), r.y + @as(i32, @intCast(r.height / 2)), text, .node_text);
    }

    pub fn drawTextSpanning(self: *Canvas, x: i32, y: i32, text: []const u8, priority: Priority) Allocator.Error!void {
        var col = x;
        var it = unicode.Iterator.init(text);
        while (it.next() catch return) |grapheme| {
            const blank = std.mem.eql(u8, grapheme.bytes, "\t");
            const pad: ?[]const u8 = if (unicode.lacksBase(grapheme.bytes)) padFor(grapheme.bytes, grapheme.width) else if (singleScalar(grapheme.bytes) == null) "" else null;
            const lead: u21 = if (blank) ' ' else if (pad) |p| try self.intern(p, grapheme.bytes) else singleScalar(grapheme.bytes).?;
            self.setChar(col, y, lead, priority);
            var rest: i32 = 1;
            while (rest < grapheme.width) : (rest += 1) self.setChar(col + rest, y, if (blank) ' ' else continuation, priority);
            col += @intCast(grapheme.width);
        }
    }

    fn intern(self: *Canvas, base: []const u8, grapheme: []const u8) Allocator.Error!u21 {
        try self.glyphs.append(self.allocator, try std.mem.concat(self.allocator, u8, &.{ base, grapheme }));
        return glyph_base + @as(u21, @intCast(self.glyphs.items.len - 1));
    }

    pub fn toString(self: *Canvas, allocator: Allocator) ![]const u8 {
        var out: std.ArrayList(u8) = .empty;
        errdefer out.deinit(allocator);
        var buf: [4]u8 = undefined;
        for (0..self.height) |y| {
            const row = self.cells[y * self.width ..][0..self.width];
            var used = row.len;
            while (used > 0 and row[used - 1].char == ' ') used -= 1;
            for (row[0..used]) |c| {
                const glyph = if (c.char >= glyph_base) self.glyphs.items[c.char - glyph_base] else buf[0 .. std.unicode.utf8Encode(c.char, &buf) catch 1];
                if (c.char != continuation) try out.appendSlice(allocator, glyph);
            }
            if (y + 1 < self.height or used > 0) try out.append(allocator, '\n');
        }
        return out.toOwnedSlice(allocator);
    }
};

fn scalarTextWidth(text: []const u8) ?usize {
    var width: usize = 0;
    var it = unicode.Iterator.init(text);
    while (it.next() catch return null) |grapheme| {
        if ((singleScalar(grapheme.bytes) orelse return null) == '\t') return null;
        width = grapheme.column_end;
    }
    return width;
}

fn padFor(bytes: []const u8, width: usize) []const u8 {
    const len = std.unicode.utf8ByteSequenceLength(bytes[0]) catch return " ";
    const first = std.unicode.utf8Decode(bytes[0..len]) catch return " ";
    return if (width == 2 and !unicode.isEmojiModifier(first)) "\u{3000}" else " ";
}

fn singleScalar(bytes: []const u8) ?u21 {
    if (bytes.len == 0 or (std.unicode.utf8ByteSequenceLength(bytes[0]) catch return null) != bytes.len) return null;
    return std.unicode.utf8Decode(bytes) catch null;
}

const testing = std.testing;
const arena = @import("../kit_test.zig").arena;

fn expectRow(canvas: *Canvas, want: []const u8) !void {
    try testing.expectEqualStrings(want, std.mem.trimEnd(u8, try canvas.toString(arena()), "\n"));
}

test "drawText puts one scalar per cell at its authority width" {
    defer @import("../kit_test.zig").reset();
    for ([_][2][]const u8{ .{ "◁A◆", "◁A◆" }, .{ "A日B", "A日 B" } }) |case| {
        var canvas = try Canvas.init(arena(), 12, 1);
        canvas.drawText(0, 0, case[0], .node_text);
        try expectRow(&canvas, case[1]);
    }
    var centered = try Canvas.init(arena(), 12, 1);
    centered.drawTextCentered(.{ .x = 4, .y = 0, .width = 7, .height = 1 }, "日");
    try expectRow(&centered, "      日");
}

test "drawTextSpanning draws every grapheme whole and keeps the column after it" {
    defer @import("../kit_test.zig").reset();
    const cases = [_]struct { text: []const u8, row: []const u8, x: i32 = 0 }{
        .{ .text = "A日B", .row = "A日B   |" },
        .{ .text = "ab\tc", .row = "ab  c  |" },
        .{ .text = "Cafe\u{0301}!", .row = "Cafe\u{0301}!  |" },
        .{ .text = "\u{304B}\u{3099}!", .row = "\u{304B}\u{3099}!    |" },
        .{ .text = "\u{2764}\u{FE0F}!", .row = "\u{2764}\u{FE0F}!    |" },
        .{ .text = "🇯🇵!", .row = "🇯🇵!    |" },
        .{ .text = "👩‍💻!", .row = "👩‍💻!    |" },
        .{ .text = "\u{0301}x", .row = " \u{0301}x     |" },
        .{ .text = "\u{3099}x", .row = "\u{3000}\u{3099}x    |" },
        .{ .text = "🏽x", .row = "| 🏽x   |", .x = 1 },
    };
    for (cases) |case| {
        var canvas = try Canvas.init(arena(), 8, 1);
        if (case.x > 0) canvas.setChar(0, 0, '|', .edge);
        try canvas.drawTextSpanning(case.x, 0, case.text, .edge_label);
        canvas.setChar(7, 0, '|', .edge);
        try expectRow(&canvas, case.row);
        try testing.expectEqual(@as(usize, 8), try unicode.rawDisplayWidth(case.row));
    }
}

test "overwriting part of a grapheme blanks the rest of it" {
    defer @import("../kit_test.zig").reset();
    for ([_]struct { []const u8, i32, []const u8 }{ .{ "👩‍💻👩‍💻", 0, "| 👩‍💻 #" }, .{ "a日本", 1, "a| 本#" }, .{ "a日本", 2, "a |本#" } }) |case| {
        var canvas = try Canvas.init(arena(), 6, 1);
        try canvas.drawTextSpanning(0, 0, case[0], .edge_label);
        canvas.setChar(case[1], 0, '|', .node_border);
        canvas.setChar(5, 0, '#', .edge);
        try expectRow(&canvas, case[2]);
    }
}

test "drawText declines invalid UTF-8, controls, tabs, and combining or ZWJ graphemes atomically" {
    defer @import("../kit_test.zig").reset();
    var canvas = try Canvas.init(arena(), 24, 1);
    for ([_][]const u8{ "A\x80B", "A\nB", "A\tB", "e\u{0301}X" }, 0..) |text, i| canvas.drawText(@intCast(3 * i), 0, text, .node_text);
    canvas.drawTextCentered(.{ .x = 14, .y = 0, .width = 8, .height = 1 }, "👩‍💻");
    try expectRow(&canvas, "");
}

test "a cell keeps its glyph against a lower priority and takes an equal or higher one" {
    defer @import("../kit_test.zig").reset();
    var canvas = try Canvas.init(arena(), 10, 1);
    for ([_]struct { u21, Priority, []const u8 }{ .{ 'A', .edge, "  A" }, .{ 'B', .edge, "  B" }, .{ 'C', .background, "  B" }, .{ 'D', .node_text, "  D" } }) |step| {
        canvas.setChar(2, 0, step[0], step[1]);
        try expectRow(&canvas, step[2]);
    }
}
