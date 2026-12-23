const std = @import("std");
const Allocator = std.mem.Allocator;
const Scanner = @import("../scan.zig").Scanner;
const seq = @import("seq.zig");

const max_depth = 64;
const unset = std.math.maxInt(u32);
const heads = [_]struct { []const u8, @FieldType(seq.Arrow, "head") }{ .{ ">>", .arrow }, .{ "x", .cross }, .{ ")", .open }, .{ ">", .line } };
const dividers = [_]struct { []const u8, seq.FragmentKind }{ .{ "else", .alt }, .{ "and", .par }, .{ "option", .critical } };

pub fn parse(arena: Allocator, source: []const u8) !seq.Sequence {
    var b: Builder = .{ .a = arena };
    var s = Scanner.init(arena, source);
    s.skipWhitespaceAndComments();
    _ = s.consumeKeyword("sequenceDiagram");
    s.skipWhitespace();
    if (!s.peekKeyword("direction")) s.skipToNextLine();
    while (true) {
        s.skipWhitespaceAndComments();
        if (s.isAtEnd()) break;
        try b.line(&s);
        s.skipToNextLine();
    }
    while (b.depth > 0) try b.end();
    if (b.steps.items.len > 0) {
        while (b.open.getLastOrNull()) |bar| try b.release(bar.part, @intCast(b.steps.items.len - 1));
    }
    std.mem.sort(seq.Bar, b.bars.items, {}, barBefore);

    const n: seq.TextIx = @intCast(b.names.items.len);
    const names = try arena.alloc(seq.TextIx, n);
    for (names, 0..) |*name, p| name.* = @intCast(p);
    for (b.steps.items) |*step| switch (step.*) {
        .message => |*msg| msg.label += n,
        .note => |*note| note.text += n,
    };
    for (b.frags.items) |*f| {
        for (f.guards) |*guard| if (guard.*) |*t| {
            t.* += n;
        };
        if (f.lo <= f.hi) continue;
        f.lo = if (f.parent) |p| b.frags.items[p].lo else 0;
        f.hi = if (f.parent) |p| b.frags.items[p].hi else 0;
    }
    return .{
        .texts = try std.mem.concat(arena, []const u8, &.{ b.names.items, b.texts.items }),
        .names = names,
        .steps = b.steps.items,
        .items = b.items.items,
        .bars = b.bars.items,
        .frags = b.frags.items,
        .direction = b.direction,
    };
}

fn barBefore(_: void, a: seq.Bar, b: seq.Bar) bool {
    if (a.first != b.first) return a.first < b.first;
    if (a.part != b.part) return a.part < b.part;
    return a.depth < b.depth;
}

fn rest(s: *Scanner) []const u8 {
    s.skipWhitespace();
    return std.mem.trim(u8, s.restOfLine(), " \t\r");
}

const Builder = struct {
    a: Allocator,
    ids: std.ArrayList([]const u8) = .empty,
    names: std.ArrayList([]const u8) = .empty,
    texts: std.ArrayList([]const u8) = .empty,
    steps: std.ArrayList(seq.Step) = .empty,
    items: std.ArrayList(seq.Item) = .empty,
    bars: std.ArrayList(seq.Bar) = .empty,
    open: std.ArrayList(seq.Bar) = .empty,
    pending: std.ArrayList(seq.PartIx) = .empty,
    frags: std.ArrayList(seq.Fragment) = .empty,
    stack: [max_depth]?seq.FragIx = undefined,
    depth: usize = 0,
    inner: ?seq.FragIx = null,
    last_message: ?seq.StepIx = null,
    direction: ?@import("../types.zig").Direction = null,

    fn line(b: *Builder, s: *Scanner) !void {
        if (s.consumeKeyword("participant") or s.consumeKeyword("actor")) {
            s.skipWhitespace();
            const id = s.identifier();
            s.skipWhitespace();
            const data = participantData(s);
            s.skipWhitespace();
            if (id.len > 0) _ = try b.part(id, if (s.consumeKeyword("as")) alias(s) else dataAlias(data));
            return;
        }
        if (s.consumeKeyword("direction")) {
            s.skipWhitespace();
            b.direction = s.parseDirection();
            return;
        }
        if (s.consumeKeyword("autonumber")) return;
        if (s.consumeKeyword("Note") or s.consumeKeyword("note")) return b.note(s);
        const on = s.consumeKeyword("activate");
        if (on or s.consumeKeyword("deactivate")) {
            s.skipWhitespace();
            const id = s.identifier();
            if (id.len > 0) try b.activation(try b.part(id, null), on);
            return;
        }
        for (std.enums.values(seq.FragmentKind)) |kind| {
            if (!s.consumeKeyword(@tagName(kind))) continue;
            if (b.depth >= max_depth) return b.push(null);
            try b.frags.append(b.a, .{ .kind = kind, .parent = b.inner, .lo = unset });
            b.inner = @intCast(b.frags.items.len - 1);
            b.push(b.inner);
            return b.side(b.inner.?, rest(s));
        }
        if (s.consumeKeyword("rect") or s.consumeKeyword("box")) return b.push(null);
        for (dividers) |divider| {
            if (!s.consumeKeyword(divider[0])) continue;
            const f = if (b.depth == 0 or b.depth > max_depth) null else b.stack[b.depth - 1];
            if (f != null and b.frags.items[f.?].kind == divider[1]) try b.side(f.?, rest(s));
            return;
        }
        if (s.consumeKeyword("end")) return b.end();

        const from = s.identifier();
        s.skipWhitespace();
        if (from.len == 0 or !s.matchChar('-')) return;
        const dashed = s.matchChar('-');
        const head = for (heads) |h| {
            if (s.matchString(h[0])) break h[1];
        } else return;
        s.skipWhitespace();
        const plus = s.matchChar('+');
        const minus = !plus and s.matchChar('-');
        s.skipWhitespace();
        const to = s.identifier();
        if (to.len == 0) return;
        s.skipWhitespace();
        const label = s.labelAfterColon() orelse "";
        const a = try b.part(from, null);
        const z = try b.part(to, null);
        const ix = try b.step(.{ .message = .{ .from = a, .to = z, .kind = .{ .dashed = dashed, .head = head }, .label = try b.text(label) } }, a, z);
        b.last_message = ix;
        for (b.open.items) |*bar| bar.first = @min(bar.first, ix);
        for (b.pending.items) |part_ix| try b.release(part_ix, ix);
        b.pending.clearRetainingCapacity();
        if (plus) try b.activation(z, true);
        if (minus) try b.activation(a, false);
    }

    fn alias(s: *Scanner) []const u8 {
        s.skipWhitespace();
        return quoted(s) orelse rest(s);
    }

    fn quoted(s: *Scanner) ?[]const u8 {
        const quote = s.current();
        if (quote != '"' and quote != '\'') return null;
        s.advance();
        const start = s.pos;
        while (!s.isAtEnd() and s.current() != quote) s.advance();
        const words = s.source[start..s.pos];
        s.advance();
        return words;
    }

    fn participantData(s: *Scanner) []const u8 {
        const close = std.mem.indexOfScalarPos(u8, s.source, s.pos, '}') orelse return "";
        if (!s.matchString("@{")) return "";
        defer s.pos = close + 1;
        return s.source[s.pos..close];
    }

    fn dataAlias(data: []const u8) ?[]const u8 {
        var s = Scanner.init(undefined, data);
        while (true) {
            s.pos = std.mem.indexOfNonePos(u8, data, s.pos, " \t\r\n,") orelse return null;
            const key = quoted(&s) orelse s.identifier();
            s.skipWhitespace();
            if (!s.matchChar(':')) return null;
            s.skipWhitespace();
            const value = quoted(&s) orelse s.textUntil(",\n");
            if (std.mem.eql(u8, key, "alias") and value.len > 0) return value;
        }
    }

    fn note(b: *Builder, s: *Scanner) !void {
        s.skipWhitespace();
        var position: seq.NotePosition = .over;
        if (s.consumeKeyword("right")) position = .right_of else if (s.consumeKeyword("left")) position = .left_of else _ = s.consumeKeyword("over");
        s.skipWhitespace();
        if (position != .over) _ = s.consumeKeyword("of");
        s.skipWhitespace();
        const first = s.identifier();
        s.skipWhitespace();
        const second = if (s.matchChar(',')) blk: {
            s.skipWhitespace();
            break :blk s.identifier();
        } else "";
        s.skipWhitespace();
        const words = s.labelAfterColon() orelse "";
        if (first.len == 0) return;
        const a = try b.part(first, null);
        const z = if (second.len > 0) try b.part(second, null) else a;
        _ = try b.step(.{ .note = .{ .position = if (a != z) .over else position, .first = @min(a, z), .last = @max(a, z), .text = try b.text(words) } }, a, z);
    }

    fn part(b: *Builder, id: []const u8, name: ?[]const u8) !seq.PartIx {
        for (b.ids.items, 0..) |known, p| if (std.mem.eql(u8, known, id)) return @intCast(p);
        try b.ids.append(b.a, id);
        try b.names.append(b.a, name orelse id);
        return @intCast(b.ids.items.len - 1);
    }

    fn text(b: *Builder, words: []const u8) !seq.TextIx {
        try b.texts.append(b.a, words);
        return @intCast(b.texts.items.len - 1);
    }

    fn step(b: *Builder, new: seq.Step, p: seq.PartIx, q: seq.PartIx) !seq.StepIx {
        try b.steps.append(b.a, new);
        try b.items.append(b.a, .{ .step = @intCast(b.steps.items.len - 1) });
        var around = b.inner;
        while (around) |f| : (around = b.frags.items[f].parent) {
            b.frags.items[f].lo = @min(b.frags.items[f].lo, p, q);
            b.frags.items[f].hi = @max(b.frags.items[f].hi, p, q);
        }
        return @intCast(b.steps.items.len - 1);
    }

    fn activation(b: *Builder, p: seq.PartIx, on: bool) !void {
        if (!on) return if (b.last_message) |ix| b.release(p, ix) else b.pending.append(b.a, p);
        var depth: u8 = 1;
        for (b.open.items) |bar| {
            if (bar.part == p) depth +|= 1;
        }
        var i = b.items.items.len;
        while (i > 0 and b.items.items[i - 1] == .engage) i -= 1;
        const joined = i > 0 and b.items.items[i - 1] == .release and b.bars.getLast().part == p and b.bars.getLast().depth == depth;
        try b.open.append(b.a, .{ .part = p, .first = b.last_message orelse unset, .depth = depth, .joined = joined, .engage = @intCast(b.items.items.len) });
        try b.items.append(b.a, .engage);
    }

    fn release(b: *Builder, p: seq.PartIx, last: seq.StepIx) !void {
        var i = b.open.items.len;
        while (i > 0) {
            i -= 1;
            if (b.open.items[i].part != p) continue;
            var bar = b.open.orderedRemove(i);
            bar.first = @min(bar.first, last);
            bar.release = @intCast(b.items.items.len);
            try b.items.append(b.a, .release);
            return b.bars.append(b.a, bar);
        }
    }

    fn push(b: *Builder, block: ?seq.FragIx) void {
        if (b.depth < max_depth) b.stack[b.depth] = block;
        b.depth += 1;
    }

    fn side(b: *Builder, f: seq.FragIx, guard: []const u8) !void {
        const frag = &b.frags.items[f];
        const t = if (guard.len > 0) try b.text(try std.mem.concat(b.a, u8, &.{ "[", guard, "]" })) else null;
        try b.items.append(b.a, .{ .side = .{ .frag = f, .operand = @intCast(frag.guards.len) } });
        frag.guards = try std.mem.concat(b.a, ?seq.TextIx, &.{ frag.guards, &.{t} });
    }

    fn end(b: *Builder) !void {
        if (b.depth == 0) return;
        b.depth -= 1;
        const f = (if (b.depth < max_depth) b.stack[b.depth] else null) orelse return;
        b.inner = b.frags.items[f].parent;
        try b.items.append(b.a, .{ .close = f });
    }
};
