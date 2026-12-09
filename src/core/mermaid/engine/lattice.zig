const std = @import("std");
const prim = @import("prim");

pub const BorderRole = enum {
    corner_nw,
    corner_ne,
    corner_se,
    corner_sw,
    edge_n,
    edge_e,
    edge_s,
    edge_w,
    rule,
};

pub const Dir4 = prim.Dir4;

pub const OVERFLOW_MARKER: u21 = '\u{00BB}';

pub const Neighbours = packed struct(u4) {
    n: bool = false,
    e: bool = false,
    s: bool = false,
    w: bool = false,

    pub fn toMask(self: Neighbours) u4 {
        return @bitCast(self);
    }

    pub fn fromMask(m: u4) Neighbours {
        return @bitCast(m);
    }

    pub fn arm(d: Dir4) Neighbours {
        return fromMask(@as(u4, 1) << @intFromEnum(d));
    }

    pub fn line(d: Dir4) Neighbours {
        return arm(d).with(arm(d.reverse()));
    }

    pub fn with(a: Neighbours, b: Neighbours) Neighbours {
        return fromMask(a.toMask() | b.toMask());
    }

    pub fn without(a: Neighbours, b: Neighbours) Neighbours {
        return fromMask(a.toMask() & ~b.toMask());
    }

    pub fn has(a: Neighbours, d: Dir4) bool {
        return a.toMask() & arm(d).toMask() != 0;
    }

    pub fn straight(m: Neighbours) bool {
        return m.toMask() == 0b0101 or m.toMask() == 0b1010;
    }

    pub fn along(m: Neighbours, horizontal: bool) bool {
        return m.toMask() == @as(u4, if (horizontal) 0b1010 else 0b0101);
    }
};

pub const NodeId = prim.NodeId;
pub const EdgeId = prim.EdgeId;
pub const ClusterId = prim.ClusterId;

pub const EdgeKind = prim.EdgeKind;

pub const EdgeRole = prim.EdgeRole;

pub const Shape = prim.Shape;

pub const ArrowKind = prim.ArrowKind;

pub const Cohabit = enum(u2) { alone, crossed, joined };

pub const Occupant = union(enum) {
    empty,
    node_interior: NodeId,
    node_border: struct {
        node: NodeId,
        role: BorderRole,
    },
    cluster_border: struct {
        cluster: ClusterId,
        role: BorderRole,
    },
    edge_segment: struct {
        edge: EdgeId,
        kind: EdgeKind,
        role: EdgeRole = .forward,
        cohabit: Cohabit = .alone,
    },
    arrowhead: struct {
        dir: Dir4,
        edge: EdgeId,
        arrow: ArrowKind = .filled,
    },
    label_char: u21,
    label_cont,
};

pub const Cell = struct {
    occupant: Occupant,
    neighbours: Neighbours,
    stroke_kind: EdgeKind = .solid,
    shape: Shape = .rect,
    colour: u8 = 0,

    pub const empty: Cell = .{
        .occupant = .empty,
        .neighbours = .{},
        .stroke_kind = .solid,
        .shape = .rect,
        .colour = 0,
    };
};

comptime {
    std.debug.assert(@sizeOf(Cell) == 16);
}

pub const Glyph = struct {
    bytes: []const u8,
    width: u8,
};

pub const GLYPH_REF_BASE: u21 = 0x110000;

pub const MAX_GLYPHS: usize = @as(usize, std.math.maxInt(u21)) - GLYPH_REF_BASE + 1;

pub fn isGlyphRef(cp: u21) bool {
    return cp >= GLYPH_REF_BASE;
}

pub fn glyphRef(index: usize) u21 {
    std.debug.assert(index < MAX_GLYPHS);
    return @intCast(GLYPH_REF_BASE + index);
}

pub const Lattice = struct {
    width: u32,
    height: u32,
    cells: []Cell,
    glyphs: []const Glyph = &.{},
    palette: []const prim.Rgb = &.{},
    edge_colours: []const u8 = &.{},

    pub fn at(self: Lattice, x: u32, y: u32) *Cell {
        std.debug.assert(x < self.width);
        std.debug.assert(y < self.height);
        return &self.cells[@as(usize, y) * @as(usize, self.width) + @as(usize, x)];
    }

    pub fn atConst(self: Lattice, x: u32, y: u32) *const Cell {
        return self.at(x, y);
    }

    pub fn cell(self: Lattice, p: prim.Point) ?*Cell {
        if (p.x < 0 or p.y < 0 or p.x >= self.width or p.y >= self.height) return null;
        return self.at(@intCast(p.x), @intCast(p.y));
    }

    pub fn glyphOf(self: Lattice, cp: u21) ?Glyph {
        if (!isGlyphRef(cp)) return null;
        const index: usize = cp - GLYPH_REF_BASE;
        if (index >= self.glyphs.len) return null;
        return self.glyphs[index];
    }

    pub fn colourOf(self: Lattice, colour: u8) ?prim.Rgb {
        if (colour == 0 or colour > self.palette.len) return null;
        return self.palette[colour - 1];
    }
};

test "Neighbours bitmask round-trip across all 16 values" {
    var m: u5 = 0;
    while (m < 16) : (m += 1) {
        const mask: u4 = @intCast(m);
        const n = Neighbours.fromMask(mask);
        try std.testing.expectEqual(mask, n.toMask());

        try std.testing.expectEqual((mask & 0b0001) != 0, n.n);
        try std.testing.expectEqual((mask & 0b0010) != 0, n.e);
        try std.testing.expectEqual((mask & 0b0100) != 0, n.s);
        try std.testing.expectEqual((mask & 0b1000) != 0, n.w);
    }
}

test "glyph references live above the scalar range and resolve through the table" {
    try std.testing.expect(!isGlyphRef('A'));
    try std.testing.expect(!isGlyphRef(0x10FFFF));
    try std.testing.expect(isGlyphRef(glyphRef(0)));
    try std.testing.expect(isGlyphRef(glyphRef(MAX_GLYPHS - 1)));
    try std.testing.expectEqual(@as(u21, 0x110000), glyphRef(0));
    try std.testing.expectEqual(@as(u21, std.math.maxInt(u21)), glyphRef(MAX_GLYPHS - 1));

    var cells: [1]Cell = .{Cell.empty};
    const table = [_]Glyph{ .{ .bytes = "e\u{0301}", .width = 1 }, .{ .bytes = "\u{1F468}\u{200D}\u{1F469}", .width = 2 } };
    const lat = Lattice{ .width = 1, .height = 1, .cells = &cells, .glyphs = &table };
    try std.testing.expectEqualStrings("e\u{0301}", lat.glyphOf(glyphRef(0)).?.bytes);
    try std.testing.expectEqual(@as(u8, 2), lat.glyphOf(glyphRef(1)).?.width);
    try std.testing.expectEqual(@as(?Glyph, null), lat.glyphOf('e'));
    try std.testing.expectEqual(@as(?Glyph, null), lat.glyphOf(glyphRef(2)));
}
