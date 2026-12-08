const std = @import("std");
const Allocator = std.mem.Allocator;
const box = @import("prim").box;
const seq = @import("seq.zig");
const ladder = @import("../shared/ladder.zig");
const text = @import("text.zig");
const ink_mod = @import("ink.zig");
const Line = text.Line;

const Msg = struct {
    from: usize,
    to: usize,
    kind: seq.Arrow,
    words: []const Line,
    wide: i32 = 0,
    hemmed: bool = false,
    offset: i32 = 0,
    r0: i32 = 0,
    r1: i32 = -1,
    col: i32 = 0,

    fn isSelf(self: Msg) bool {
        return self.from == self.to;
    }

    fn down(self: Msg) bool {
        return self.to > self.from;
    }

    fn centred(self: Msg) bool {
        return self.hemmed and !self.isSelf();
    }

    fn lo(self: Msg) i32 {
        return if (self.isSelf()) self.col - 2 else self.col;
    }

    fn halfL(self: Msg) i32 {
        return @divFloor(self.wide - 1, 2);
    }
};

const Plan = struct {
    msgs: []Msg,
    names: [][]const Line,
    box_w: i32 = 4,
    life: []i32,
    up_used: []i32,
    down_used: []i32,

    fn above(self: *const Plan, p: usize) i32 {
        return @divFloor(@as(i32, @intCast(@max(self.names[p].len, 1))) + 1, 2);
    }

    fn below(self: *const Plan, p: usize) i32 {
        return @as(i32, @intCast(@max(self.names[p].len, 1))) + 1 - self.above(p);
    }

    fn lineRows(self: *const Plan, m: Msg) [2]i32 {
        return if (m.isSelf()) .{ self.life[m.from] + 1, self.life[m.from] + 1 } else .{ self.life[@min(m.from, m.to)] + 1, self.life[@max(m.from, m.to)] - 1 };
    }

    fn crosses(self: *const Plan, line: Msg, label: Msg) bool {
        const r = self.lineRows(line);
        return label.words.len > 0 and r[0] <= label.r1 and label.r0 <= r[1];
    }

    fn rows(plan: *Plan) void {
        @memset(plan.down_used, 0);
        @memset(plan.up_used, 0);
        for (plan.msgs) |*m| {
            const k: i32 = @intCast(m.words.len);
            if (k == 0 and !m.isSelf()) continue;
            const used = if (m.down()) &plan.down_used[m.to - 1] else &plan.up_used[m.to];
            m.offset = if (m.centred()) @max(used.*, 1) else used.*;
            used.* = m.offset + @max(k, 1);
        }
        plan.life[0] = plan.above(0);
        for (1..plan.life.len) |p| {
            plan.life[p] = plan.life[p - 1] + 1 + @max(plan.below(p - 1) + plan.above(p), plan.down_used[p - 1] + plan.up_used[p - 1]);
        }
        for (plan.msgs) |*m| {
            const k: i32 = @intCast(m.words.len);
            m.r0 = if (m.down()) plan.life[m.to] - m.offset - k else plan.life[m.to] + 1 + m.offset;
            m.r1 = m.r0 + k - 1;
        }
    }

    fn columns(plan: *Plan) void {
        var reach: i32 = 0;
        for (plan.msgs) |m| reach = @max(reach, m.wide + 2);
        for (plan.msgs, 0..) |*m, k| {
            const span_l = m.lo() - m.col;
            var cand: i32 = plan.box_w + 1 - span_l;
            if (k > 0) {
                const prev = plan.msgs[k - 1];
                cand = @max(cand, prev.col + 1 + @as(i32, @intFromBool(prev.down() == (m.down() or m.isSelf()))) - span_l);
            }
            if (m.words.len > 0) {
                if (m.centred()) cand = @max(cand, plan.box_w + 1 + m.halfL()) else if (m.down()) cand = @max(cand, plan.box_w + 1 + m.wide);
            }
            var j = k;
            while (j > 0) {
                j -= 1;
                const other = plan.msgs[j];
                if (other.col + reach + 2 < cand) break;
                if (m.centred() and plan.crosses(other, m.*)) cand = @max(cand, other.col + m.halfL() + 1);
                if (other.hemmed and plan.crosses(m.*, other)) cand = @max(cand, other.col + (if (other.isSelf()) other.wide else @divFloor(other.wide, 2)) + 1 - span_l);
            }
            m.col = cand;
        }
    }

    fn hem(plan: *Plan) bool {
        var any = false;
        for (plan.msgs, 0..) |*m, k| {
            if (m.hemmed or m.words.len == 0) continue;
            var j = k;
            while (m.down() and j > 0) {
                j -= 1;
                if (plan.msgs[j].col < m.col - m.wide) break;
                if (plan.crosses(plan.msgs[j], m.*)) m.hemmed = true;
            }
            for (plan.msgs[k + 1 ..]) |other| {
                if (m.down() or other.lo() > m.col + m.wide) break;
                if (plan.crosses(other, m.*)) m.hemmed = true;
            }
            any = any or m.hemmed;
        }
        return any;
    }
};

pub fn render(allocator: Allocator, s: *const seq.Sequence, max_width: u32) !ladder.Fit {
    var arena_state = std.heap.ArenaAllocator.init(allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const texts = try text.Texts.init(arena, s.texts);
    const n = s.names.len;
    var plan = Plan{
        .msgs = try arena.alloc(Msg, s.steps.len),
        .names = try arena.alloc([]const Line, n),
        .life = try arena.alloc(i32, n),
        .up_used = try arena.alloc(i32, n),
        .down_used = try arena.alloc(i32, n),
    };
    for (s.names, plan.names) |t, *name| {
        name.* = texts.of(t);
        plan.box_w = @max(plan.box_w, texts.widest(t) + 4);
    }
    for (s.steps, plan.msgs) |step, *m| {
        var words: std.ArrayList(Line) = .empty;
        for (texts.of(step.message.label)) |line| {
            var it = std.mem.tokenizeScalar(u8, line.bytes, ' ');
            while (it.next()) |word| try words.append(arena, .of(word));
        }
        m.* = .{ .from = step.message.from, .to = step.message.to, .kind = step.message.kind, .words = words.items };
        for (words.items) |word| m.wide = @max(m.wide, word.width);
    }
    var round: usize = 0;
    while (round <= plan.msgs.len) : (round += 1) {
        plan.rows();
        plan.columns();
        if (!plan.hem()) break;
    }

    var right: i32 = plan.box_w;
    for (plan.msgs) |m| {
        right = @max(right, m.col);
        if (m.words.len == 0) continue;
        if (m.centred()) right = @max(right, m.col + @divFloor(m.wide, 2)) else if (!m.down()) right = @max(right, m.col + m.wide);
    }
    if (right + 2 > max_width) return .{ .too_wide = @intCast(right + 2) };

    var ink = try ink_mod.Ink.init(arena, @intCast(right + 2), @intCast(plan.life[n - 1] + 1 + @max(plan.below(n - 1), plan.up_used[n - 1])));
    for (plan.names, plan.life, 0..) |name, y, p| {
        try ink.textBox(0, y - plan.above(p), plan.box_w - 1, y + plan.below(p), box.rounded, .box, name);
        var c = plan.box_w;
        while (c < right + 2) : (c += 1) try ink.put(c, y, '┄', .lifeline);
    }
    for (plan.msgs) |m| {
        if (m.isSelf()) {
            const y = plan.life[m.from];
            try ink.put(m.col - 2, y + 1, '└', .stroke);
            try ink.put(m.col - 1, y + 1, ink_mod.stroke(m.kind, .left), .stroke);
            try ink.put(m.col, y + 1, '┘', .stroke);
            try ink.put(m.col, y, ink_mod.tip(m.kind, .up), .stroke);
            continue;
        }
        const r = plan.lineRows(m);
        var y = r[0];
        while (y <= r[1]) : (y += 1) try ink.put(m.col, y, ink_mod.stroke(m.kind, .up), .stroke);
        try ink.put(m.col, plan.life[m.to], ink_mod.tip(m.kind, if (m.down()) .down else .up), .stroke);
    }
    for (plan.msgs) |m| {
        for (m.words, 0..) |word, i| {
            const y = m.r0 + @as(i32, @intCast(i));
            if (m.centred()) ink.clear(m.col, y, .stroke);
            try ink.text(if (m.centred()) m.col - @divFloor(word.width - 1, 2) else if (m.down()) m.col - word.width else m.col + 1, y, word, .label);
        }
    }
    return .{ .drawn = try ink.toText(allocator) };
}
