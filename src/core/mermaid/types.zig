const prim = @import("prim");
const box = prim.box;

pub const DiagramType = @import("detect.zig").Kind;

pub const Direction = prim.DirectionWord;

pub const BoxChars = box.Corners;
pub const unicode_square = box.square;
pub const unicode_rounded = box.rounded;

pub const Arrows = struct {
    pub const right = box.filled_arrow[1];
    pub const down = box.filled_arrow[2];
};

pub const LineChars = struct {
    pub const horizontal = box.light[box.E | box.W];
    pub const vertical = box.light[box.N | box.S];
    pub const corner_ne = box.light[box.N | box.E];
    pub const corner_nw = box.light[box.N | box.W];
    pub const corner_se = box.light[box.S | box.E];
    pub const corner_sw = box.light[box.S | box.W];
    pub const horizontal_thick: u21 = 0x2501;
};

pub const Rect = struct {
    x: i32,
    y: i32,
    width: u32,
    height: u32,
};

pub const NotePosition = enum {
    left_of,
    right_of,
    over,
};
