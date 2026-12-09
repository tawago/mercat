const std = @import("std");
const Allocator = std.mem.Allocator;
const seq = @import("seq.zig");
const Texts = @import("text.zig").Texts;

pub const Kind = enum(u8) { box = 'B', bare = '.', top = '[', divider = '|', guard_more = 'g', bottom = ']', label = 'l', stroke = 's', self_return = 'r', tail = 't', note = 'n' };

pub const StepRows = struct { first: u32, stroke: u32 };

pub const FrameRows = struct { sides: []u32, bottom: u32 = 0 };

pub const Rows = struct {
    kinds: []const Kind,
    box_rows: u32,
    steps: []const StepRows,
    bars: []const [2]u32,
    frames: []const FrameRows,
    parts: usize,
    reach: []const u8,

    pub fn right(self: *const Rows, p: usize, r0: u32, r1: u32) i32 {
        var m: u8 = 0;
        var r = r0;
        while (r <= r1 and r < self.kinds.len) : (r += 1) m = @max(m, self.reach[r * self.parts + p]);
        return m;
    }

    pub fn left(self: *const Rows, p: usize, r0: u32, r1: u32) i32 {
        return @min(self.right(p, r0, r1), 1);
    }
};

const Here = union(enum) { line: seq.StepIx, under, at: u32, next };

pub fn build(arena: Allocator, s: *const seq.Sequence, texts: *const Texts) !Rows {
    var kinds: std.ArrayList(Kind) = .empty;
    var box_rows: u32 = 3;
    for (s.names) |name| box_rows = @max(box_rows, texts.count(name) + 2);
    try kinds.appendNTimes(arena, .box, box_rows);
    try kinds.append(arena, .bare);

    const steps = try arena.alloc(StepRows, s.steps.len);
    const frames = try arena.alloc(FrameRows, s.frags.len);
    for (s.frags, frames) |f, *fr| fr.* = .{ .sides = try arena.alloc(u32, f.guards.len) };
    const tail_at = try arena.alloc(u32, s.items.len);
    const top_at = try arena.alloc(u32, s.items.len);
    var here: Here = .under;
    for (s.items, 0..) |item, at| switch (item) {
        .engage => {
            const own = switch (here) {
                .line => |step| apart(s, step, at),
                .under => true,
                .at => false,
                .next => if (after(s, at, false)) |next| next == .close or (next == .side and next.side.operand > 0) else false,
            };
            if (own) {
                try kinds.append(arena, .bare);
                here = .{ .at = @intCast(kinds.items.len - 1) };
            }
            top_at[at] = switch (here) {
                .line => |step| steps[step].stroke,
                .at => |row| row,
                else => @intCast(kinds.items.len),
            };
        },
        .release => {
            const spare = here == .at and here.at == kinds.items.len - 1 and kinds.items[here.at] == .bare;
            if (!spare and s.items[at - 1] != .release) try kinds.append(arena, .tail);
            var floor: u32 = 0;
            if (barAt(s, at)) |bar| {
                floor = top_at[bar.engage] + 1;
                for (s.bars) |inner| {
                    if (inner.part != bar.part or inner.depth != bar.depth + 1) continue;
                    if (inner.engage < bar.engage or inner.release > at or overlaps(s, inner)) continue;
                    floor = @max(floor, tail_at[inner.release] + 1);
                }
            }
            while (kinds.items.len - 1 < floor) try kinds.append(arena, .tail);
            tail_at[at] = @intCast(kinds.items.len - 1);
            here = .{ .at = tail_at[at] };
        },
        .step => |ix| {
            const first: u32 = @intCast(kinds.items.len);
            const msg = switch (s.steps[ix]) {
                .message => |msg| msg,
                .note => |note| {
                    try kinds.appendNTimes(arena, .note, @max(texts.count(note.text), 1) + 2);
                    steps[ix] = .{ .first = first, .stroke = @intCast(kinds.items.len - 1) };
                    here = .next;
                    continue;
                },
            };
            try kinds.appendNTimes(arena, .label, texts.count(msg.label));
            steps[ix] = .{ .first = first, .stroke = @intCast(kinds.items.len) };
            try kinds.append(arena, .stroke);
            here = .{ .line = ix };
            if (msg.from != msg.to) continue;
            try kinds.append(arena, .self_return);
            here = .under;
        },
        .side => |side| {
            const last = kinds.items[kinds.items.len - 1];
            if (side.operand == 0 and last != .bare and last != .top and last != .divider and last != .guard_more) try kinds.append(arena, .bare);
            frames[side.frag].sides[side.operand] = @intCast(kinds.items.len);
            try kinds.append(arena, if (side.operand == 0) .top else .divider);
            if (s.frags[side.frag].guards[side.operand]) |guard| try kinds.appendNTimes(arena, .guard_more, texts.count(guard) -| 1);
            here = .next;
        },
        .close => |f| {
            frames[f].bottom = @intCast(kinds.items.len);
            try kinds.append(arena, .bottom);
            here = .next;
        },
    };
    try kinds.append(arena, .bare);

    const n = s.names.len;
    const bars = try arena.alloc([2]u32, s.bars.len);
    const reach = try arena.alloc(u8, kinds.items.len * n);
    @memset(reach, 0);
    for (s.bars, bars) |bar, *rows| {
        rows.* = .{ top_at[bar.engage], tail_at[bar.release] };
        var r = rows[0];
        while (r <= rows[1]) : (r += 1) reach[r * n + bar.part] = @max(reach[r * n + bar.part], bar.depth);
    }
    return .{ .kinds = kinds.items, .box_rows = box_rows, .steps = steps, .bars = bars, .frames = frames, .parts = n, .reach = reach };
}

fn barAt(s: *const seq.Sequence, item: usize) ?seq.Bar {
    for (s.bars) |bar| if (bar.engage == item or bar.release == item) return bar;
    return null;
}

fn after(s: *const seq.Sequence, item: usize, past_release: bool) ?seq.Item {
    for (s.items[item + 1 ..]) |next| if (next != .engage and (next != .release or !past_release)) return next;
    return null;
}

fn apart(s: *const seq.Sequence, step: seq.StepIx, engage: usize) bool {
    if (after(s, engage, true)) |next| if (next == .step and s.steps[next.step] == .note) return true;
    const bar = barAt(s, engage) orelse return false;
    const msg = s.steps[step].message;
    if (@min(msg.from, msg.to) < bar.part and bar.part < @max(msg.from, msg.to)) return true;
    return bar.depth > 1 and !overlaps(s, bar);
}

fn overlaps(s: *const seq.Sequence, inner: seq.Bar) bool {
    for (s.bars) |o| {
        if (o.part != inner.part or o.depth + 1 != inner.depth) continue;
        if (o.engage > inner.engage or o.release < inner.release) continue;
        if (only(s.items[o.engage + 1 .. inner.engage], .engage) and only(s.items[inner.release + 1 .. o.release], .release)) return true;
    }
    return false;
}

fn only(items: []const seq.Item, tag: std.meta.Tag(seq.Item)) bool {
    for (items) |item| if (item != tag) return false;
    return true;
}
