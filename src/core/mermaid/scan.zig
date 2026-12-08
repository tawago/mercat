const std = @import("std");
const Allocator = std.mem.Allocator;
const Direction = @import("types.zig").Direction;

const blank = " \t\r";

fn isIdChar(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_';
}

pub const Scanner = struct {
    allocator: Allocator,
    source: []const u8,
    pos: usize = 0,

    pub fn init(allocator: Allocator, source: []const u8) Scanner {
        return .{ .allocator = allocator, .source = source };
    }

    pub fn parseDirection(self: *Scanner) Direction {
        inline for (comptime std.meta.tags(Direction)) |d| if (self.consumeKeyword(@tagName(d))) return d;
        return .TD;
    }

    pub fn current(self: *Scanner) u8 {
        return if (self.isAtEnd()) 0 else self.source[self.pos];
    }

    pub fn advance(self: *Scanner) void {
        if (!self.isAtEnd()) self.pos += 1;
    }

    pub fn isAtEnd(self: *Scanner) bool {
        return self.pos >= self.source.len;
    }

    pub fn skipWhitespace(self: *Scanner) void {
        self.pos = std.mem.indexOfNonePos(u8, self.source, self.pos, blank) orelse self.source.len;
    }

    pub fn skipWhitespaceAndComments(self: *Scanner) void {
        while (true) : (self.skipToNextLine()) {
            self.skipWhitespace();
            if (self.current() != '\n' and !self.matchString("%%")) return;
        }
    }

    pub fn skipToNextLine(self: *Scanner) void {
        self.pos = if (std.mem.indexOfScalarPos(u8, self.source, self.pos, '\n')) |at| at + 1 else self.source.len;
    }

    pub fn matchChar(self: *Scanner, c: u8) bool {
        return self.matchString(&.{c});
    }

    pub fn matchString(self: *Scanner, s: []const u8) bool {
        if (!std.mem.startsWith(u8, self.source[self.pos..], s)) return false;
        self.pos += s.len;
        return true;
    }

    pub fn consumeKeyword(self: *Scanner, keyword: []const u8) bool {
        return self.peekKeyword(keyword) and self.matchString(keyword);
    }

    pub fn peekKeyword(self: *Scanner, keyword: []const u8) bool {
        const rest = self.source[self.pos..];
        return std.mem.startsWith(u8, rest, keyword) and (rest.len == keyword.len or !isIdChar(rest[keyword.len]));
    }

    pub fn identifier(self: *Scanner) []const u8 {
        return self.name("");
    }

    pub fn name(self: *Scanner, comptime extra: []const u8) []const u8 {
        const start = self.pos;
        while (isIdChar(self.current()) or std.mem.indexOfScalar(u8, extra, self.current()) != null) self.pos += 1;
        return self.source[start..self.pos];
    }

    pub fn textUntil(self: *Scanner, comptime stops: []const u8) []const u8 {
        const start = self.pos;
        self.pos = std.mem.indexOfAnyPos(u8, self.source, start, stops) orelse self.source.len;
        return std.mem.trimEnd(u8, self.source[start..self.pos], blank);
    }

    pub fn restOfLine(self: *Scanner) []const u8 {
        return self.textUntil("\n");
    }

    pub fn labelAfterColon(self: *Scanner) ?[]const u8 {
        if (!self.matchChar(':')) return null;
        self.skipWhitespace();
        return self.restOfLine();
    }
};

test "textUntil trims trailing blanks and leaves the stop unread" {
    var s = Scanner.init(std.testing.allocator, "go on \t\r\nnext");
    try std.testing.expectEqualStrings("go on", s.restOfLine());
    try std.testing.expectEqual(@as(u8, '\n'), s.current());
    var t = Scanner.init(std.testing.allocator, "label {body");
    try std.testing.expectEqualStrings("label", t.textUntil("\n{"));
    try std.testing.expectEqual(@as(u8, '{'), t.current());
}

test "keywords match whole words only" {
    var s = Scanner.init(std.testing.allocator, "endgame end");
    try std.testing.expect(!s.consumeKeyword("end"));
    try std.testing.expect(s.peekKeyword("endgame"));
    s.pos = 8;
    try std.testing.expect(s.consumeKeyword("end"));
    try std.testing.expect(s.isAtEnd());
}
