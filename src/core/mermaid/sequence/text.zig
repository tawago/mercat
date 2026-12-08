const std = @import("std");
const prim = @import("prim");
const unicode = @import("unicode");
const Allocator = std.mem.Allocator;
const TextIx = @import("seq.zig").TextIx;

pub const Line = struct {
    bytes: []const u8,
    width: i32,

    pub fn of(bytes: []const u8) Line {
        return .{ .bytes = bytes, .width = @intCast(unicode.displayWidth(bytes)) };
    }
};

pub const Texts = struct {
    arena: Allocator,
    lines: []std.ArrayList(Line),

    pub fn init(arena: Allocator, raw: []const []const u8) !Texts {
        const lines = try arena.alloc(std.ArrayList(Line), raw.len);
        for (raw, lines) |text, *out| {
            out.* = .empty;
            const clean = try arena.dupe(u8, text);
            std.mem.replaceScalar(u8, clean, '\t', ' ');
            var start: usize = 0;
            var i: usize = 0;
            while (i <= clean.len) {
                const tag = if (i == clean.len) 1 else prim.breakAt(clean, i, true) orelse {
                    i += 1;
                    continue;
                };
                const piece = std.mem.trim(u8, clean[start..i], " \r");
                if (piece.len > 0) try out.append(arena, .of(piece));
                i += tag;
                start = i;
            }
        }
        return .{ .arena = arena, .lines = lines };
    }

    pub fn of(self: *const Texts, t: TextIx) []const Line {
        return self.lines[t].items;
    }

    pub fn count(self: *const Texts, t: TextIx) u32 {
        return @intCast(self.of(t).len);
    }

    pub fn widest(self: *const Texts, t: TextIx) i32 {
        var w: i32 = 0;
        for (self.of(t)) |line| w = @max(w, line.width);
        return w;
    }

    pub fn breakAt(self: *const Texts, t: TextIx) ?[2]usize {
        const lines = self.of(t);
        if (lines.len == 0) return null;
        var ix: usize = 0;
        for (lines, 0..) |line, i| {
            if (line.width > lines[ix].width) ix = i;
        }
        var best: ?[2]usize = null;
        var best_dist: u32 = std.math.maxInt(u32);
        for (lines[ix].bytes, 0..) |c, i| {
            if (c != ' ') continue;
            const dist = @abs(2 * Line.of(lines[ix].bytes[0..i]).width - lines[ix].width + 1);
            if (dist >= best_dist) continue;
            best = .{ ix, i };
            best_dist = dist;
        }
        return best;
    }

    pub fn breakOnce(self: *Texts, t: TextIx) !bool {
        const ix, const at = self.breakAt(t) orelse return false;
        const line = self.of(t)[ix].bytes;
        self.lines[t].items[ix] = .of(std.mem.trimEnd(u8, line[0..at], " "));
        try self.lines[t].insert(self.arena, ix + 1, .of(std.mem.trimStart(u8, line[at + 1 ..], " ")));
        return true;
    }
};
