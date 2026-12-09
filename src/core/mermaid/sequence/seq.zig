const types = @import("../types.zig");

pub const NotePosition = types.NotePosition;
pub const FragmentKind = enum { loop, alt, opt, par, critical, @"break" };
pub const Arrow = struct { dashed: bool, head: enum { arrow, line, cross, open } };

pub const PartIx = u32;
pub const StepIx = u32;
pub const TextIx = u32;
pub const FragIx = u32;

pub const Message = struct { from: PartIx, to: PartIx, kind: Arrow, label: TextIx };

pub const Note = struct { position: NotePosition, first: PartIx, last: PartIx, text: TextIx };

pub const Step = union(enum) { message: Message, note: Note };

pub const Bar = struct { part: PartIx, first: StepIx, depth: u8, joined: bool, engage: u32, release: u32 = 0 };

pub const Fragment = struct { kind: FragmentKind, guards: []?TextIx = &.{}, parent: ?FragIx, lo: PartIx, hi: PartIx = 0 };

pub const Item = union(enum) {
    step: StepIx,
    side: struct { frag: FragIx, operand: u32 },
    close: FragIx,
    engage,
    release,
};

pub const Sequence = struct {
    texts: []const []const u8,
    names: []const TextIx,
    steps: []const Step,
    items: []const Item,
    bars: []const Bar,
    frags: []const Fragment,
    direction: ?types.Direction,
};
