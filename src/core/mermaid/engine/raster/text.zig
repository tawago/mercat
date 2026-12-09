const std = @import("std");
const prim = @import("prim");
const unicode = @import("unicode");
const sketch = @import("../sketch.zig");
const lattice = @import("../lattice.zig");

pub const ELLIPSIS: u21 = 0x2026;

comptime {
    std.debug.assert(cellSpan(ELLIPSIS) == 1);
}

pub fn writeGlyph(lat: *lattice.Lattice, x: u32, y: u32, cp: u21) void {
    const cell = lat.at(x, y);
    const colour = if (cell.occupant == .node_interior) cell.colour else 0;
    cell.* = .{ .occupant = .{ .label_char = cp }, .neighbours = .{}, .colour = colour };
}

pub fn writeSpan(lat: *lattice.Lattice, x: u32, y: u32, cp: u21, span: u32) void {
    writeGlyph(lat, x, y, cp);
    var i: u32 = 1;
    while (i < span) : (i += 1) lat.at(x + i, y).* = .{ .occupant = .label_cont, .neighbours = .{} };
}

pub fn writeRun(lat: *lattice.Lattice, x: u32, y: u32, run: Run) void {
    var cx: u32 = x;
    for (run.cells) |cell| {
        writeSpan(lat, cx, y, cell.value, cell.span);
        cx += cell.span;
    }
}

pub fn cellSpan(cp: u21) u8 {
    return if (prim.codepointWidth(cp) == 2) 2 else 1;
}

pub const LabelCell = struct { value: u21, span: u8 };

pub const Run = struct { cells: []const LabelCell, cell_count: u32, width: u32 };

pub const Typeset = struct { end: u32, wrote: u32 };

pub fn typeset(lat: *lattice.Lattice, table: *GlyphTable, fit: sketch.Fitted, x0: u32, row: u32, node: ?lattice.NodeId) error{OutOfMemory}!Typeset {
    var out: Typeset = .{ .end = x0, .wrote = 0 };
    const run = try table.run(fit.text);
    for (run.cells) |cell| {
        if (out.end + cell.span > lat.width) break;
        put(lat, &out, row, cell, node);
    }
    if (fit.truncated and out.end < lat.width) put(lat, &out, row, .{ .value = ELLIPSIS, .span = 1 }, node);
    return out;
}

fn put(lat: *lattice.Lattice, out: *Typeset, row: u32, cell: LabelCell, node: ?lattice.NodeId) void {
    var inside = true;
    for (0..cell.span) |i| {
        const held = lat.atConst(out.end + @as(u32, @intCast(i)), row).occupant;
        if (node) |id| inside = inside and held == .node_interior and held.node_interior == id;
    }
    if (inside) {
        writeSpan(lat, out.end, row, cell.value, cell.span);
        out.wrote += 1;
    }
    out.end += cell.span;
}

pub const GlyphTable = struct {
    allocator: std.mem.Allocator,
    entries: std.ArrayListUnmanaged(lattice.Glyph) = .empty,
    index_of: std.StringHashMapUnmanaged(u32) = .empty,

    pub fn intern(self: *GlyphTable, bytes: []const u8, width: u8) error{OutOfMemory}!u21 {
        if (self.index_of.get(bytes)) |index| return lattice.glyphRef(index);
        const index = self.entries.items.len;
        if (index >= lattice.MAX_GLYPHS) return error.OutOfMemory;
        const owned = try self.allocator.dupe(u8, bytes);
        try self.entries.append(self.allocator, .{ .bytes = owned, .width = width });
        try self.index_of.put(self.allocator, owned, @intCast(index));
        return lattice.glyphRef(index);
    }

    pub fn run(self: *GlyphTable, text: []const u8) error{OutOfMemory}!Run {
        var cells: std.ArrayListUnmanaged(LabelCell) = .empty;
        var total: u32 = 0;
        var base: usize = 0;
        var cursor = unicode.LegacyCursor.init(text);
        while (true) {
            const cell: LabelCell = if (cursor.next()) |glyph| try self.cellOf(glyph) else blk: {
                const at = base + cursor.index;
                if (at >= text.len) break;
                base = at + 1;
                cursor = unicode.LegacyCursor.init(text[base..]);
                break :blk .{ .value = plain(text[at]), .span = 1 };
            };
            try cells.append(self.allocator, cell);
            total += cell.span;
        }
        return .{ .cells = cells.items, .cell_count = total, .width = prim.displayWidth(text) };
    }

    fn cellOf(self: *GlyphTable, glyph: unicode.Glyph) error{OutOfMemory}!LabelCell {
        const first_len = std.unicode.utf8ByteSequenceLength(glyph.bytes[0]) catch unreachable;
        if (first_len != glyph.bytes.len) return .{ .value = try self.intern(glyph.bytes, @intCast(glyph.width)), .span = @intCast(glyph.width) };
        const cp = std.unicode.utf8Decode(glyph.bytes) catch unreachable;
        return .{ .value = plain(cp), .span = cellSpan(cp) };
    }
};

fn plain(cp: u21) u21 {
    return if (cp == prim.LINE_BREAK) ' ' else cp;
}

test {
    _ = @import("text_test.zig");
}
