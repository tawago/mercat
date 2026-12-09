const prim = @import("prim");

pub const DiagramType = @import("detect.zig").Kind;
pub const Direction = prim.DirectionWord;
pub const NotePosition = enum { left_of, right_of, over };
