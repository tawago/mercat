const std = @import("std");
const Allocator = std.mem.Allocator;
const box = @import("prim").box;
const seq = @import("seq.zig");
const Line = @import("text.zig").Line;
const Canvas = @import("../shared/canvas.zig").Canvas;

pub const Owner = enum(u8) { none, box, lifeline, bar, stroke, label, note, frame };

pub const Cell = struct { glyph: u21 = ' ', owner: Owner = .none };

pub const Error = error{ InkConflict, OffCanvas } || Allocator.Error;

pub const Way = enum(u2) { left, right, up, down };

pub fn stroke(kind: seq.Arrow, way: Way) u21 {
    return ([4]u21{ '─', '┄', '│', '┆' })[(@intFromEnum(way) & 2) + @intFromBool(kind.dashed)];
}

pub fn tip(kind: seq.Arrow, way: Way) u21 {
    return switch (kind.head) {
        .arrow => ([4]u21{ '◄', '►', '▲', '▼' })[@intFromEnum(way)],
        .open => ([4]u21{ '<', '>', '^', 'v' })[@intFromEnum(way)],
        .cross => '×',
        .line => stroke(kind, way),
    };
}

pub fn legal(old: Owner, new: Owner) bool {
    return old == .none or switch (new) {
        .stroke => old == .lifeline,
        .note, .frame => old == .lifeline or old == .bar,
        .bar => old == .bar,
        else => false,
    };
}

pub const Ink = struct {
    arena: Allocator,
    width: u32,
    height: u32,
    cells: []Cell,
    runs: std.ArrayList(struct { x: i32, y: i32, bytes: []const u8 }) = .empty,

    pub fn init(arena: Allocator, width: u32, height: u32) !Ink {
        const cells = try arena.alloc(Cell, @as(usize, width) * height);
        @memset(cells, .{});
        return .{ .arena = arena, .width = width, .height = height, .cells = cells };
    }

    pub fn at(self: *const Ink, x: i32, y: i32) ?*Cell {
        if (x < 0 or y < 0 or x >= self.width or y >= self.height) return null;
        return &self.cells[@as(usize, @intCast(y)) * self.width + @as(usize, @intCast(x))];
    }

    pub fn owner(self: *const Ink, x: i32, y: i32) Owner {
        return if (self.at(x, y)) |cell| cell.owner else .none;
    }

    pub fn clear(self: *const Ink, x: i32, y: i32, who: Owner) void {
        if (self.at(x, y)) |cell| if (cell.owner == who) {
            cell.* = .{};
        };
    }

    pub fn put(self: *Ink, x: i32, y: i32, glyph: u21, who: Owner) Error!void {
        const cell = self.at(x, y) orelse return error.OffCanvas;
        if (!legal(cell.owner, who)) return error.InkConflict;
        cell.* = .{ .glyph = glyph, .owner = who };
    }

    pub fn text(self: *Ink, x: i32, y: i32, line: Line, who: Owner) Error!void {
        var i: i32 = 0;
        while (i < line.width) : (i += 1) try self.put(x + i, y, ' ', who);
        try self.runs.append(self.arena, .{ .x = x, .y = y, .bytes = line.bytes });
    }

    pub fn rect(ink: *Ink, left: i32, top: i32, right: i32, bottom: i32, style: box.Corners, who: Owner) Error!void {
        var x = left;
        while (x <= right) : (x += 1) {
            var y = top;
            while (y <= bottom) : (y += 1) {
                const col: usize = if (x == left) 0 else if (x == right) 1 else 2;
                const row: usize = if (y == top) 0 else if (y == bottom) 1 else 2;
                if (col + row == 4 and who != .note) continue;
                try ink.put(x, y, if (col + row == 4) ' ' else if (row == 2) '│' else if (col == 2) '─' else style[col ^ (3 * row)], who);
            }
        }
    }

    pub fn textBox(ink: *Ink, left: i32, top: i32, right: i32, bottom: i32, style: box.Corners, who: Owner, lines: []const Line) Error!void {
        try ink.rect(left, top, right, bottom, style, who);
        var y = top + 1 + @divFloor(bottom - top - 1 - @as(i32, @intCast(lines.len)), 2);
        for (lines) |line| {
            const x = left + 2 + @divFloor(right - left - 3 - line.width, 2);
            var i: i32 = 0;
            while (who == .note and i < line.width) : (i += 1) ink.clear(x + i, y, who);
            try ink.text(x, y, line, if (who == .note) .note else .label);
            y += 1;
        }
    }

    pub fn toText(ink: *const Ink, allocator: Allocator) ![]const u8 {
        var canvas = try Canvas.init(ink.arena, ink.width, ink.height);
        for (ink.cells, 0..) |cell, i| {
            if (cell.glyph != ' ') canvas.setChar(@intCast(i % ink.width), @intCast(i / ink.width), cell.glyph, .node_border);
        }
        for (ink.runs.items) |run| try canvas.drawTextSpanning(run.x, run.y, run.bytes, .node_text);
        return canvas.toString(allocator);
    }
};
