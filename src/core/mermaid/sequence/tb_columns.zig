const std = @import("std");
const Allocator = std.mem.Allocator;
const seq = @import("seq.zig");
const Texts = @import("text.zig").Texts;
const tb_rows = @import("tb_rows.zig");

pub const box_gap: i32 = 2;
const max_rounds = 256;

pub const Span = struct { left: i32, right: i32 };

pub const Layout = struct {
    x: []i32,
    label_gap: []usize,
    label_col: []i32,
    steps: []Span,
    guard_col: [][]i32,
    frames: []Span,
    width: u32 = 0,
    gap_width: []i32,
    owners: []std.ArrayList(seq.TextIx),
};

pub fn halves(inner: i32) [2]i32 {
    return .{ @divFloor(inner + 4, 2), inner + 3 - @divFloor(inner + 4, 2) };
}

pub fn place(arena: Allocator, s: *const seq.Sequence, texts: *const Texts, rows: *const tb_rows.Rows, margin: u32) !Layout {
    const n = s.names.len;
    var b = Builder{ .arena = arena, .s = s, .texts = texts, .rows = rows, .m = @intCast(margin), .dem = try arena.alloc(i32, n + 1), .out = .{
        .x = try arena.alloc(i32, n),
        .label_gap = try arena.alloc(usize, s.steps.len),
        .label_col = try arena.alloc(i32, s.steps.len),
        .steps = try arena.alloc(Span, s.steps.len),
        .guard_col = try arena.alloc([]i32, s.frags.len),
        .frames = try arena.alloc(Span, s.frags.len),
        .gap_width = try arena.alloc(i32, n + 1),
        .owners = try arena.alloc(std.ArrayList(seq.TextIx), n + 1),
    } };
    @memset(b.dem, 0);
    @memset(b.out.label_gap, 0);
    for (b.out.owners) |*o| o.* = .empty;
    for (s.frags, b.out.guard_col) |f, *cols| cols.* = try arena.alloc(i32, f.guards.len);

    for (s.names, 0..) |name, p| {
        b.need(p, halves(texts.widest(name))[0] + if (p == 0) 0 else halves(texts.widest(s.names[p - 1]))[1] + 1 + box_gap);
        try b.own(p, name);
        try b.own(p + 1, name);
    }
    var floating: std.ArrayList(usize) = .empty;
    for (s.steps, rows.steps, 0..) |step, sr, ix| switch (step) {
        .message => |msg| {
            const lo = @min(msg.from, msg.to);
            const hi = @max(msg.from, msg.to);
            b.out.label_gap[ix] = if (lo == hi) lo + 1 else hi;
            if (lo == hi) {
                try b.own(lo + 1, msg.label);
                if (lo + 1 < n) b.room(lo + 1, sr.first, sr.stroke + 1, @max(3, b.m + texts.widest(msg.label)) + b.m);
            } else if (texts.count(msg.label) > 0 and hi - lo > 1) {
                try floating.append(arena, ix);
            } else if (texts.count(msg.label) > 0) {
                try b.own(hi, msg.label);
                b.labelRoom(ix, hi);
            }
        },
        .note => |note| {
            const d = b.noteSpan(note, sr);
            var g = note.first + @intFromBool(note.position == .right_of);
            while (g <= note.last + @intFromBool(note.position != .left_of)) : (g += 1) try b.own(g, note.text);
            if (note.position != .right_of) b.need(note.first, -d[0] + if (note.first == 0) 0 else rows.right(note.first - 1, sr.first, sr.stroke) + 2);
            if (note.position != .left_of and note.last + 1 < n) b.need(note.last + 1, d[1] + 2 + rows.left(note.last + 1, sr.first, sr.stroke));
        },
    };
    for (s.frags, rows.frames) |f, fr| for (f.guards, fr.sides) |guard, top| {
        const g = guard orelse continue;
        try b.own(f.lo + 1, g);
        if (f.lo + 1 < n) b.room(f.lo + 1, top, top + texts.count(g) - 1, texts.widest(g) + 2 * b.m);
    };

    b.fixed = try arena.dupe(i32, b.dem);
    for (floating.items) |ix| b.out.label_gap[ix] = b.preferred(ix);
    var round: usize = 0;
    while (true) : (round += 1) {
        if (round == max_rounds) return error.ColumnsDoNotSettle;
        b.settle(floating.items);
        const grew = b.spanNotes();
        b.columns();
        if (!b.frames() and !grew) break;
    }
    for (floating.items) |ix| try b.own(b.out.label_gap[ix], s.steps[ix].message.label);

    var right: i32 = 0;
    for (b.out.x, s.names) |x, name| right = @max(right, x + halves(texts.widest(name))[1]);
    for (b.out.steps) |span| right = @max(right, span.right);
    for (b.out.frames) |fc| right = @max(right, fc.right);
    for (s.frags, b.out.guard_col) |f, cols| for (f.guards, cols) |guard, col| {
        if (guard) |g| right = @max(right, col + texts.widest(g) - 1);
    };
    b.out.width = @intCast(right + 1);
    for (b.out.gap_width, 0..) |*w, g| w.* = if (g == n) right - b.out.x[n - 1] else b.gapOf(g);
    return b.out;
}

const Builder = struct {
    arena: Allocator,
    s: *const seq.Sequence,
    texts: *const Texts,
    rows: *const tb_rows.Rows,
    m: i32,
    dem: []i32,
    fixed: []i32 = &.{},
    out: Layout,

    fn own(b: *Builder, gap: usize, t: seq.TextIx) !void {
        if (b.texts.count(t) > 0) try b.out.owners[gap].append(b.arena, t);
    }

    fn need(b: *Builder, gap: usize, v: i32) void {
        b.dem[gap] = @max(b.dem[gap], v);
    }

    fn room(b: *Builder, g: usize, r0: u32, r1: u32, empty: i32) void {
        b.need(g, b.rows.right(g - 1, r0, r1) + 1 + empty + b.rows.left(g, r0, r1));
    }

    fn labelRoom(b: *Builder, ix: usize, g: usize) void {
        const sr = b.rows.steps[ix];
        b.room(g, sr.first, sr.stroke - 1, b.texts.widest(b.s.steps[ix].message.label) + 2 * b.m);
    }

    fn gapOf(b: *const Builder, g: usize) i32 {
        return if (g == 0) b.out.x[0] else b.out.x[g] - b.out.x[g - 1];
    }

    fn lifelines(b: *Builder) void {
        var at: i32 = 0;
        for (b.out.x, b.dem[0..b.out.x.len]) |*x, dem| {
            at += dem;
            x.* = at;
        }
    }

    fn settle(b: *Builder, floating: []const usize) void {
        var pass: usize = 0;
        while (true) : (pass += 1) {
            @memcpy(b.dem, b.fixed);
            for (floating) |ix| b.labelRoom(ix, b.out.label_gap[ix]);
            if (pass == max_rounds) return;
            var moved = false;
            for (floating) |ix| {
                const g = b.preferred(ix);
                moved = moved or g != b.out.label_gap[ix];
                b.out.label_gap[ix] = g;
            }
            if (!moved) return;
        }
    }

    fn preferred(b: *const Builder, ix: usize) usize {
        const msg = b.s.steps[ix].message;
        const sr = b.rows.steps[ix];
        const lo = @min(msg.from, msg.to);
        const hi = @max(msg.from, msg.to);
        var best: usize = 0;
        var best_room: i32 = std.math.minInt(i32);
        var k: usize = 0;
        while (k < hi - lo) : (k += 1) {
            const g = if (msg.from < msg.to) lo + 1 + k else hi - k;
            const r = b.dem[g] - 1 - b.rows.right(g - 1, sr.first, sr.stroke - 1) - b.rows.left(g, sr.first, sr.stroke - 1);
            if (r <= best_room) continue;
            best = g;
            best_room = r;
        }
        return best;
    }

    fn noteSpan(b: *const Builder, note: seq.Note, sr: tb_rows.StepRows) [2]i32 {
        const reach = [2]i32{ b.rows.right(note.first, sr.first, sr.stroke), b.rows.right(note.last, sr.first, sr.stroke) };
        const half = halves(b.texts.widest(note.text));
        return switch (note.position) {
            .right_of => .{ reach[0] + 2, reach[0] + half[0] + half[1] + 2 },
            .left_of => .{ -@min(reach[0], 1) - half[0] - half[1] - 2, -@min(reach[0], 1) - 2 },
            .over => if (note.first == note.last) .{ -half[0], half[1] } else .{ if (reach[0] > 0) reach[0] - 1 else -1, if (reach[1] > 0) reach[1] - 1 else 1 },
        };
    }

    fn spanNotes(b: *Builder) bool {
        b.lifelines();
        var grew = false;
        for (b.s.steps, b.rows.steps) |step, sr| {
            if (step != .note or step.note.first == step.note.last) continue;
            const note = step.note;
            const d = b.noteSpan(note, sr);
            const short = b.texts.widest(note.text) - (b.out.x[note.last] + d[1] - b.out.x[note.first] - d[0] - 3);
            if (short <= 0) continue;
            grew = true;
            const k: i32 = @intCast(note.last - note.first);
            var i: i32 = 0;
            while (i < k) : (i += 1) {
                const g = note.first + 1 + @as(usize, @intCast(i));
                b.dem[g] = b.gapOf(g) + @divFloor(short, k) + @intFromBool(i < @mod(short, k));
                b.fixed[g] = @max(b.fixed[g], b.dem[g]);
            }
            b.lifelines();
        }
        return grew;
    }

    fn columns(b: *Builder) void {
        const x = b.out.x;
        for (b.s.steps, b.rows.steps, b.out.steps, b.out.label_col, b.out.label_gap) |step, sr, *span, *col, g| switch (step) {
            .message => |msg| if (msg.from == msg.to) {
                const w = b.texts.widest(msg.label);
                col.* = x[msg.from] + b.rows.right(msg.from, sr.first, sr.stroke + 1) + 1 + b.m;
                span.* = .{ .left = x[msg.from], .right = @max(col.* + 2 - b.m, if (w > 0) col.* + w - 1 else 0) };
            } else {
                col.* = x[g - 1] + b.rows.right(g - 1, sr.first, @max(sr.stroke - 1, sr.first)) + 1 + b.m;
                span.* = .{ .left = x[@min(msg.from, msg.to)], .right = x[@max(msg.from, msg.to)] };
            },
            .note => |note| {
                const d = b.noteSpan(note, sr);
                span.* = .{ .left = x[note.first] + d[0], .right = x[note.last] + d[1] };
            },
        };
        for (b.s.frags, b.rows.frames, b.out.guard_col) |f, fr, cols| for (f.guards, fr.sides, cols) |guard, top, *col| {
            if (guard) |g| col.* = x[f.lo] + b.rows.right(f.lo, top, top + b.texts.count(g) - 1) + 1 + b.m;
        };
    }

    fn frames(b: *Builder) bool {
        const s = b.s;
        const x = b.out.x;
        const out = b.out.frames;
        for (s.frags, b.rows.frames, out, b.out.guard_col) |f, fr, *fc, cols| {
            fc.* = .{ .left = x[f.lo] - @as(i32, @intCast(@tagName(f.kind).len + 4)), .right = x[f.hi] + 4 };
            var p = f.lo;
            while (p <= f.hi) : (p += 1) grow(fc, x[p] - b.rows.left(p, fr.sides[0], fr.bottom), x[p] + b.rows.right(p, fr.sides[0], fr.bottom));
            for (f.guards, cols) |guard, col| {
                if (guard) |g| fc.right = @max(fc.right, col + b.texts.widest(g) + 2);
            }
            for (b.rows.steps, b.out.steps) |sr, span| {
                if (sr.first > fr.sides[0] and sr.first < fr.bottom) grow(fc, span.left, span.right);
            }
        }
        var i = s.frags.len;
        while (i > 0) {
            i -= 1;
            const parent = s.frags[i].parent orelse continue;
            out[parent].left = @min(out[parent].left, out[i].left - 1);
            out[parent].right = @max(out[parent].right, out[i].right + 1);
        }
        for (s.frags, out) |f, *fc| {
            const parent = f.parent orelse continue;
            if (f.lo == s.frags[parent].lo) fc.left = out[parent].left + 1;
            if (f.hi == s.frags[parent].hi) fc.right = out[parent].right - 1;
        }
        var widened = false;
        for (s.frags, b.rows.frames, out) |f, fr, fc| {
            const before = if (f.lo == 0) -2 else x[f.lo - 1] + b.rows.right(f.lo - 1, fr.sides[0], fr.bottom);
            if (fc.left < before + 2) widened = b.widen(f.lo, before + 2 - fc.left);
            if (f.hi + 1 == x.len) continue;
            const after = x[f.hi + 1] - b.rows.left(f.hi + 1, fr.sides[0], fr.bottom);
            if (fc.right > after - 2) widened = b.widen(f.hi + 1, fc.right - after + 2);
        }
        return widened;
    }

    fn grow(fc: *Span, lo: i32, hi: i32) void {
        fc.left = @min(fc.left, lo - 2);
        fc.right = @max(fc.right, hi + 2);
    }

    fn widen(b: *Builder, g: usize, by: i32) bool {
        b.fixed[g] = @max(b.fixed[g], b.gapOf(g) + by);
        return true;
    }
};
