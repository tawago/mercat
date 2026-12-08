const std = @import("std");
const Allocator = std.mem.Allocator;
const unicode = @import("unicode");
const box = @import("prim").box;

pub const Priority = enum(u8) { background = 0, edge = 2, edge_label = 3, node_border = 4, node_text = 5 };

pub const Rect = struct { x: i32, y: i32, width: u32, height: u32 };

pub const across = box.light[box.E | box.W];
pub const upright = box.light[box.N | box.S];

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

    pub fn deinit(self: *Canvas) void {
        for (self.glyphs.items) |glyph| self.allocator.free(glyph);
        self.glyphs.deinit(self.allocator);
        self.allocator.free(self.cells);
    }

    fn cell(self: *Canvas, x: i32, y: i32) ?*Cell {
        if (x < 0 or y < 0 or x >= self.width or y >= self.height) return null;
        return &self.cells[@as(usize, @intCast(y)) * self.width + @as(usize, @intCast(x))];
    }

    pub fn setChar(self: *Canvas, x: i32, y: i32, char: u21, priority: Priority) void {
        const c = self.cell(x, y) orelse return;
        const was = c.char;
        const crossing = (was == across and char == upright) or (was == upright and char == across);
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

    pub fn drawBox(self: *Canvas, r: Rect, corners: box.Corners) void {
        const right = r.x + @as(i32, @intCast(r.width)) - 1;
        const bottom = r.y + @as(i32, @intCast(r.height)) - 1;
        for (corners, [_]i32{ r.x, right, right, r.x }, [_]i32{ r.y, r.y, bottom, bottom }) |c, x, y| self.setChar(x, y, c, .node_border);
        for ([_]i32{ r.y, bottom }) |y| self.line(true, y, r.x + 1, right, @splat(across), .node_border);
        for ([_]i32{ r.x, right }) |x| self.line(false, x, r.y + 1, bottom, @splat(upright), .node_border);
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
            const lead: u21 = if (blank)
                ' '
            else if (unicode.lacksBase(grapheme.bytes))
                try self.intern(padFor(grapheme.bytes, grapheme.width), grapheme.bytes)
            else
                singleScalar(grapheme.bytes) orelse try self.intern("", grapheme.bytes);
            self.setChar(col, y, lead, priority);
            var rest: i32 = 1;
            while (rest < grapheme.width) : (rest += 1) self.setChar(col + rest, y, if (blank) ' ' else continuation, priority);
            col += @intCast(grapheme.width);
        }
    }

    fn intern(self: *Canvas, base: []const u8, grapheme: []const u8) Allocator.Error!u21 {
        const glyph = try std.mem.concat(self.allocator, u8, &.{ base, grapheme });
        errdefer self.allocator.free(glyph);
        try self.glyphs.append(self.allocator, glyph);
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
                if (c.char == continuation) continue;
                try out.appendSlice(allocator, if (c.char >= glyph_base)
                    self.glyphs.items[c.char - glyph_base]
                else
                    buf[0 .. std.unicode.utf8Encode(c.char, &buf) catch 1]);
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
    if (bytes.len == 0) return null;
    const len = std.unicode.utf8ByteSequenceLength(bytes[0]) catch return null;
    if (len != bytes.len) return null;
    return std.unicode.utf8Decode(bytes) catch null;
}

const testing = std.testing;

fn expectRow(canvas: *Canvas, want: []const u8) !void {
    const str = try canvas.toString(testing.allocator);
    defer testing.allocator.free(str);
    try testing.expectEqualStrings(want, std.mem.trimEnd(u8, str, "\n"));
}

test "drawText puts one scalar per cell at its authority width" {
    for ([_][2][]const u8{ .{ "◁A◆", "◁A◆" }, .{ "A日B", "A日 B" } }) |case| {
        var canvas = try Canvas.init(testing.allocator, 12, 1);
        defer canvas.deinit();
        canvas.drawText(0, 0, case[0], .node_text);
        try expectRow(&canvas, case[1]);
    }
    var centered = try Canvas.init(testing.allocator, 12, 1);
    defer centered.deinit();
    centered.drawTextCentered(.{ .x = 4, .y = 0, .width = 7, .height = 1 }, "日");
    try expectRow(&centered, "      日");
}

test "drawTextSpanning draws every grapheme whole and keeps the column after it" {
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
        var canvas = try Canvas.init(testing.allocator, 8, 1);
        defer canvas.deinit();
        if (case.x > 0) canvas.setChar(0, 0, '|', .edge);
        try canvas.drawTextSpanning(case.x, 0, case.text, .edge_label);
        canvas.setChar(7, 0, '|', .edge);
        try expectRow(&canvas, case.row);
        try testing.expectEqual(@as(usize, 8), try unicode.rawDisplayWidth(case.row));
    }
}

test "overwriting part of a grapheme blanks the rest of it" {
    var whole = try Canvas.init(testing.allocator, 6, 1);
    defer whole.deinit();
    try whole.drawTextSpanning(0, 0, "👩‍💻👩‍💻", .edge_label);
    whole.setChar(0, 0, '|', .node_border);
    whole.setChar(5, 0, '#', .edge);
    try expectRow(&whole, "| 👩‍💻 #");
    for ([_][]const u8{ "a| 本#", "a |本#" }, 1..) |want, hit| {
        var canvas = try Canvas.init(testing.allocator, 6, 1);
        defer canvas.deinit();
        try canvas.drawTextSpanning(0, 0, "a日本", .edge_label);
        canvas.setChar(@intCast(hit), 0, '|', .node_border);
        canvas.setChar(5, 0, '#', .edge);
        try expectRow(&canvas, want);
    }
}

test "drawText declines invalid UTF-8, controls, tabs, and combining or ZWJ graphemes atomically" {
    var canvas = try Canvas.init(testing.allocator, 24, 1);
    defer canvas.deinit();
    for ([_][]const u8{ "A\x80B", "A\nB", "A\tB", "e\u{0301}X" }, 0..) |text, i| canvas.drawText(@intCast(3 * i), 0, text, .node_text);
    canvas.drawTextCentered(.{ .x = 14, .y = 0, .width = 8, .height = 1 }, "👩‍💻");
    try expectRow(&canvas, "");
}

test "a cell keeps its glyph against a lower priority and takes an equal or higher one" {
    var canvas = try Canvas.init(testing.allocator, 10, 1);
    defer canvas.deinit();
    for ([_]struct { u21, Priority, []const u8 }{ .{ 'A', .edge, "  A" }, .{ 'B', .edge, "  B" }, .{ 'C', .background, "  B" }, .{ 'D', .node_text, "  D" } }) |step| {
        canvas.setChar(2, 0, step[0], step[1]);
        try expectRow(&canvas, step[2]);
    }
}
