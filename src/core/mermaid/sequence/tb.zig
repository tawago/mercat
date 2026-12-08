const std = @import("std");
const Allocator = std.mem.Allocator;
const box = @import("prim").box;
const seq = @import("seq.zig");
const ladder = @import("../shared/ladder.zig");
const text = @import("text.zig");
const tb_rows = @import("tb_rows.zig");
const tb_columns = @import("tb_columns.zig");
const ink_mod = @import("ink.zig");
const Ink = ink_mod.Ink;
const Span = tb_columns.Span;

pub const comfort_margin: u32 = 3;

pub fn render(allocator: Allocator, s: *const seq.Sequence, max_width: u32) !ladder.Fit {
    var text_arena = std.heap.ArenaAllocator.init(allocator);
    defer text_arena.deinit();
    var state_arena = std.heap.ArenaAllocator.init(allocator);
    defer state_arena.deinit();

    var texts = try text.Texts.init(text_arena.allocator(), s.texts);
    var narrowest: u32 = std.math.maxInt(u32);
    var margin = comfort_margin;
    while (true) {
        _ = state_arena.reset(.retain_capacity);
        const arena = state_arena.allocator();
        const rows = try tb_rows.build(arena, s, &texts);
        const layout = try tb_columns.place(arena, s, &texts, &rows, margin);
        if (layout.width <= max_width) return .{ .drawn = try paint(allocator, arena, s, &texts, &rows, &layout) };
        narrowest = @min(narrowest, layout.width);
        if (margin > 1) {
            margin -= 1;
            continue;
        }
        var pick: ?seq.TextIx = null;
        var pick_gap: usize = 0;
        for (layout.owners, layout.gap_width, 0..) |owners, gap_width, g| for (owners.items) |t| {
            if (texts.breakAt(t) == null) continue;
            const old = pick orelse t;
            const wider = if (g != pick_gap) gap_width > layout.gap_width[pick_gap] else texts.widest(t) > texts.widest(old) or (texts.widest(t) == texts.widest(old) and t < old);
            if (pick != null and !wider) continue;
            pick = t;
            pick_gap = g;
        };
        _ = try texts.breakOnce(pick orelse return .{ .too_wide = narrowest });
    }
}

fn paint(allocator: Allocator, arena: Allocator, s: *const seq.Sequence, texts: *const text.Texts, rows: *const tb_rows.Rows, layout: *const tb_columns.Layout) ![]const u8 {
    var ink = try Ink.init(arena, layout.width, @intCast(rows.kinds.len));
    const x = layout.x;
    for (s.names, x) |name, at| {
        const half = tb_columns.halves(texts.widest(name));
        try ink.textBox(at - half[0], 0, at + half[1], @intCast(rows.box_rows - 1), box.rounded, .box, texts.of(name));
    }
    for (x, 0..) |at, p| {
        var r = rows.box_rows;
        while (r < rows.kinds.len) : (r += 1) {
            if (rows.reach[r * rows.parts + p] == 0) try ink.put(at, @intCast(r), '┆', .lifeline);
        }
    }
    for (s.bars, rows.bars) |bar, span| {
        const c = x[bar.part] + bar.depth - 1;
        const top: i32 = @intCast(span[0] + @intFromBool(bar.joined));
        const bottom: i32 = @intCast(span[1]);
        if (bar.joined) {
            ink.at(c - 1, top - 1).?.glyph = '├';
            ink.at(c + 1, top - 1).?.glyph = '┤';
        }
        try ink.rect(c - 1, top, c + 1, bottom, box.square, .bar);
        if (bar.joined and bottom > top) {
            ink.at(c - 1, top).?.glyph = '│';
            ink.at(c, top).?.* = .{};
            ink.at(c + 1, top).?.glyph = '│';
        }
        var r = top + 1;
        while (r < bottom) : (r += 1) ink.clear(c, r, .bar);
    }
    for (s.steps, rows.steps) |step, sr| {
        const msg = if (step == .message) step.message else continue;
        const y: i32 = @intCast(sr.stroke);
        const line = ink_mod.stroke(msg.kind, .right);
        if (msg.from == msg.to) {
            const corner = x[msg.from] + rows.right(msg.from, sr.first, sr.stroke + 1) + 3;
            for ([2][3]u21{ .{ line, line, '┐' }, .{ ink_mod.tip(msg.kind, .left), line, '┘' } }, 0..) |glyphs, dy| {
                for (glyphs, 0..) |glyph, dx| try ink.put(corner - 2 + @as(i32, @intCast(dx)), y + @as(i32, @intCast(dy)), glyph, .stroke);
            }
            continue;
        }
        const lo = @min(msg.from, msg.to);
        const hi = @max(msg.from, msg.to);
        const start = x[lo] + rows.right(lo, sr.stroke, sr.stroke) + 1;
        const end = x[hi] - rows.left(hi, sr.stroke, sr.stroke) - 1;
        var c = start;
        while (c <= end) : (c += 1) {
            if (ink.owner(c, y) == .bar) continue;
            const head = if (msg.to > msg.from) c == end else c == start;
            try ink.put(c, y, if (head) ink_mod.tip(msg.kind, if (msg.to > msg.from) .right else .left) else line, .stroke);
        }
    }
    for (s.steps, rows.steps, layout.label_col, layout.steps) |step, sr, col, span| switch (step) {
        .message => |msg| for (texts.of(msg.label), 0..) |line, k| try ink.text(col, @intCast(sr.first + k), line, .label),
        .note => |note| try ink.textBox(span.left, @intCast(sr.first), span.right, @intCast(sr.stroke), box.square, .note, texts.of(note.text)),
    };
    for (s.frags, rows.frames, layout.frames, layout.guard_col) |frag, fr, fc, cols| {
        var r = fr.sides[0] + 1;
        while (r < fr.bottom) : (r += 1) {
            if (std.mem.indexOfScalar(u32, fr.sides, r) != null) continue;
            try ink.put(fc.left, @intCast(r), '│', .frame);
            try ink.put(fc.right, @intCast(r), '│', .frame);
        }
        for (frag.guards, fr.sides, cols, 0..) |guard, side, col, operand| {
            const y: i32 = @intCast(side);
            const kind = text.Line.of(if (operand == 0) @tagName(frag.kind) else "");
            const lines = if (guard) |g| texts.of(g) else &.{};
            var holes = [2]Span{ .{ .left = fc.left + 3, .right = fc.left + 2 + kind.width }, .{ .left = std.math.maxInt(i32), .right = std.math.minInt(i32) } };
            if (operand > 0) holes[0] = holes[1];
            if (lines.len > 0) holes[1] = .{ .left = col, .right = col + lines[0].width - 1 };
            try rule(&ink, y, fc, if (operand == 0) .{ '┌', '┐', '─' } else .{ '├', '┤', '┄' }, &holes);
            try ink.text(fc.left + 3, y, kind, .frame);
            for (lines, 0..) |line, k| try ink.text(col, y + @as(i32, @intCast(k)), line, if (k == 0) .frame else .label);
        }
        try rule(&ink, @intCast(fr.bottom), fc, .{ '└', '┘', '─' }, &.{});
    }
    return ink.toText(allocator);
}

fn rule(ink: *Ink, y: i32, fc: Span, glyphs: [3]u21, holes: []const Span) ink_mod.Error!void {
    var c = fc.left;
    cells: while (c <= fc.right) : (c += 1) {
        var pad = false;
        for (holes) |hole| {
            if (c >= hole.left and c <= hole.right) continue :cells;
            pad = pad or c == hole.left - 1 or c == hole.right + 1;
        }
        try ink.put(c, y, if (c == fc.left) glyphs[0] else if (c == fc.right) glyphs[1] else if (pad) ' ' else glyphs[2], .frame);
    }
}
