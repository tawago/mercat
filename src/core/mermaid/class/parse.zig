const std = @import("std");
const prim = @import("prim");

pub const Mark = prim.ArrowKind;

pub const Class = struct {
    id: []const u8,
    name: []const u8,
    stereotypes: std.ArrayList([]const u8) = .empty,
    attributes: std.ArrayList([]const u8) = .empty,
    operations: std.ArrayList([]const u8) = .empty,
    namespace: ?usize = null,
    labelled: bool = false,
};

pub const Relation = struct {
    left: []const u8,
    right: []const u8,
    left_mark: Mark,
    right_mark: Mark,
    line: prim.EdgeKind,
    label: ?[]const u8 = null,
    left_multiplicity: ?[]const u8 = null,
    right_multiplicity: ?[]const u8 = null,
    glued_o: bool = false,

    pub fn leftIsFrom(r: Relation) bool {
        return structural(r.left_mark) or !structural(r.right_mark);
    }

    pub fn shareKey(r: Relation) ?u8 {
        if (r.label != null or r.left_multiplicity != null or r.right_multiplicity != null) return null;
        if (r.left_mark != .none and r.right_mark != .none) return null;
        const mark = if (r.left_mark != .none) r.left_mark else r.right_mark;
        if (r.line == .dotted) return if (mark == .open) 2 else null;
        return switch (mark) {
            .open => 1,
            .diamond_filled => 3,
            .diamond_hollow => 4,
            .filled => 5,
            .none => 7,
            .circle, .cross => null,
        };
    }
};

fn structural(m: Mark) bool {
    return m == .open or m == .diamond_filled or m == .diamond_hollow;
}

pub const Note = struct { target: ?[]const u8, text: []const u8, namespace: ?usize, after_classes: usize };

pub const Namespace = struct { name: []const u8, parent: ?usize };

pub const Diagram = struct {
    direction: ?prim.Direction = null,
    classes: std.ArrayList(Class) = .empty,
    relations: std.ArrayList(Relation) = .empty,
    notes: std.ArrayList(Note) = .empty,
    namespaces: std.ArrayList(Namespace) = .empty,
    styling_ignored: u32 = 0,
    unclosed: ?[]const u8 = null,
    unclosed_descr: bool = false,
    skipped: u32 = 0,

    pub fn find(self: *const Diagram, id: []const u8) ?usize {
        for (self.classes.items, 0..) |c, i| if (eql(c.id, id)) return i;
        return null;
    }
};

pub fn parse(arena: std.mem.Allocator, source: []const u8) !Diagram {
    var p: Parser = .{ .arena = arena };
    var lines = std.mem.splitScalar(u8, source, '\n');
    var header = false;
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0 or std.mem.startsWith(u8, line, "%%")) continue;
        if (header) try p.statement(line);
        header = true;
    }
    if (p.body) |ci| p.d.unclosed = p.d.classes.items[ci].id;
    return p.d;
}

const Error = std.mem.Allocator.Error;
const styling_keywords = [_][]const u8{ "classDef", "cssClass", "style" };
const silent_keywords = [_][]const u8{ "click", "callback", "link" };

const Parser = struct {
    arena: std.mem.Allocator,
    d: Diagram = .{},
    body: ?usize = null,
    namespaces: std.ArrayList(usize) = .empty,

    fn statement(p: *Parser, line: []const u8) Error!void {
        if (line.len == 0) return;
        if (p.d.unclosed_descr) {
            const close = std.mem.indexOfScalar(u8, line, '}') orelse return;
            p.d.unclosed_descr = false;
            return p.statement(trim(line[close + 1 ..]));
        }
        if (p.body) |ci| {
            const close = std.mem.indexOfScalar(u8, line, '}');
            const text = trim(line[0 .. close orelse line.len]);
            if (text.len != 0) try p.bodyLine(ci, text);
            if (close) |c| {
                p.body = null;
                try p.statement(trim(line[c + 1 ..]));
            }
            return;
        }
        if (line[0] == '}') {
            if (p.namespaces.pop() == null) p.skip();
            return p.statement(trim(line[1..]));
        }
        const word = firstWord(line);
        const rest = trim(line[word.len..]);
        const keyword = std.mem.trimEnd(u8, word, ":");
        if (eql(word, "direction")) return p.direction(rest);
        if (eql(word, "class")) return p.declaration(rest);
        if (eql(word, "namespace")) return p.namespace(rest);
        if (eql(word, "note")) return p.note(rest);
        if (eql(keyword, "accTitle") or eql(keyword, "accDescr")) {
            const after = trim(line[keyword.len..]);
            if (std.mem.startsWith(u8, after, ":")) return;
            if (eql(keyword, "accDescr") and std.mem.startsWith(u8, after, "{")) {
                p.d.unclosed_descr = true;
                return p.statement(trim(after[1..]));
            }
        }
        const styling = keywordStatement(word, rest, &styling_keywords);
        if (styling or keywordStatement(word, rest, &silent_keywords)) {
            if (!try p.relationLine(line)) p.d.styling_ignored += @intFromBool(styling);
            return;
        }
        if (stereotype(line)) |s| {
            const n = name(line[s.end..]) orelse return p.skip();
            if (s.end + n.end != line.len) return p.skip();
            return p.stereotyped(try p.class(n), s);
        }
        if (try p.relationLine(line)) return;
        if (try p.featureLine(line)) return;
        p.skip();
    }

    fn stereotyped(p: *Parser, c: *Class, s: Span) Error!void {
        try c.stereotypes.append(p.arena, try std.fmt.allocPrint(p.arena, "«{s}»", .{s.text}));
    }

    fn bodyLine(p: *Parser, ci: usize, text: []const u8) Error!void {
        const c = &p.d.classes.items[ci];
        if (stereotype(text)) |s| if (s.end == text.len) return p.stereotyped(c, s);
        const part = if (std.mem.indexOfScalar(u8, text, '(') != null) &c.operations else &c.attributes;
        try part.append(p.arena, try generics(p.arena, text, true));
    }

    fn skip(p: *Parser) void {
        p.d.skipped += 1;
    }

    fn direction(p: *Parser, rest: []const u8) Error!void {
        const word = firstWord(rest);
        const tail = trim(rest[word.len..]);
        if (tail.len != 0 and tail[0] != '}') return p.skip();
        p.d.direction = (prim.DirectionWord.parse(word) orelse return p.skip()).direction();
        return p.statement(tail);
    }

    fn class(p: *Parser, n: Name) !*Class {
        const shown = if (n.generic) |g| try std.fmt.allocPrint(p.arena, "{s}<{s}>", .{ n.id, try generics(p.arena, g, false) }) else n.id;
        const at = p.d.find(n.id) orelse p.d.classes.items.len;
        if (at == p.d.classes.items.len) try p.d.classes.append(p.arena, .{ .id = n.id, .name = shown });
        const c = &p.d.classes.items[at];
        if (!c.labelled and eql(c.name, c.id)) c.name = shown;
        if (c.namespace == null) c.namespace = p.namespaces.getLastOrNull();
        return c;
    }

    fn declaration(p: *Parser, rest: []const u8) Error!void {
        const n = name(rest) orelse return p.skip();
        var tail = trim(rest[n.end..]);
        var label: ?[]const u8 = null;
        if (std.mem.startsWith(u8, tail, "[\"")) {
            if (std.mem.indexOfPos(u8, tail, 2, "\"]")) |close| {
                label = tail[2..close];
                tail = trim(tail[close + 2 ..]);
            }
        }
        const styled = styleLen(tail);
        tail = trim(tail[styled..]);
        const s = stereotype(tail);
        if (s) |x| tail = tail[x.end..];
        if (tail.len != 0 and tail[0] != '{' and tail[0] != '}') return p.skip();
        p.d.styling_ignored += @intFromBool(styled != 0);
        const c = try p.class(n);
        if (label) |l| {
            c.name = l;
            c.labelled = true;
        }
        if (s) |x| try p.stereotyped(c, x);
        if (tail.len == 0) return;
        if (tail[0] == '}') return p.statement(tail);
        p.body = p.d.find(c.id).?;
        return p.statement(trim(tail[1..]));
    }

    fn namespace(p: *Parser, rest: []const u8) Error!void {
        const n = name(rest) orelse return p.skip();
        const tail = trim(rest[n.end..]);
        if (tail.len != 0 and tail[0] != '{') return p.skip();
        const at = for (p.d.namespaces.items, 0..) |ns, i| {
            if (eql(ns.name, n.id)) break i;
        } else blk: {
            try p.d.namespaces.append(p.arena, .{ .name = n.id, .parent = p.namespaces.getLastOrNull() });
            break :blk p.d.namespaces.items.len - 1;
        };
        try p.namespaces.append(p.arena, at);
        if (tail.len != 0) return p.statement(trim(tail[1..]));
    }

    fn note(p: *Parser, rest: []const u8) Error!void {
        var target: ?[]const u8 = null;
        var tail = rest;
        if (eql(firstWord(rest), "for")) {
            const after = std.mem.trimStart(u8, rest[3..], " \t");
            const n = name(after) orelse return p.skip();
            target = n.id;
            tail = std.mem.trimStart(u8, after[n.end..], " \t");
        }
        const q = quoted(tail) orelse return p.skip();
        const after = trim(tail[q.end..]);
        if (after.len != 0 and after[0] != '}') return p.skip();
        try p.d.notes.append(p.arena, .{ .target = target, .text = q.text, .namespace = p.namespaces.getLastOrNull(), .after_classes = p.d.classes.items.len });
        return p.statement(after);
    }

    fn relationLine(p: *Parser, line: []const u8) !bool {
        const a = name(line) orelse return false;
        const a_style = styleLen(line[a.end..]);
        var i = skipSpace(line, a.end + a_style);
        const m1 = quoted(line[i..]);
        if (m1) |q| i = skipSpace(line, i + q.end);
        const op = lex(line[i..]) orelse return false;
        const glued = i + op.len;
        i = skipSpace(line, glued);
        const m2 = quoted(line[i..]);
        if (m2) |q| i = skipSpace(line, i + q.end);
        const b = name(line[i..]) orelse return false;
        const b_style = styleLen(line[i + b.end ..]);
        const tail = std.mem.trimStart(u8, line[i + b.end + b_style ..], " \t");
        if (tail.len != 0 and tail[0] != ':') return false;
        const label = if (tail.len == 0) "" else std.mem.trim(u8, tail[1..], " \t");
        p.d.styling_ignored += @as(u32, @intFromBool(a_style != 0)) + @intFromBool(b_style != 0);
        _ = try p.class(a);
        _ = try p.class(b);
        try p.d.relations.append(p.arena, .{
            .left = a.id,
            .right = b.id,
            .left_mark = op.left,
            .right_mark = op.right,
            .line = op.line,
            .label = if (label.len != 0) label else null,
            .left_multiplicity = if (m1) |q| q.text else null,
            .right_multiplicity = if (m2) |q| q.text else null,
            .glued_o = op.right == .none and i == glued and b.id.len > 1 and b.id[0] == 'o',
        });
        return true;
    }

    fn featureLine(p: *Parser, line: []const u8) !bool {
        const n = name(line) orelse return false;
        const tail = std.mem.trimStart(u8, line[n.end..], " \t");
        if (tail.len == 0 or tail[0] != ':') return false;
        const text = std.mem.trim(u8, tail[1..], " \t");
        _ = try p.class(n);
        if (text.len != 0) try p.bodyLine(p.d.find(n.id).?, text);
        return true;
    }
};

pub const Operator = struct { left: Mark = .none, right: Mark = .none, line: prim.EdgeKind = .solid, len: usize = 0 };

const End = struct { []const u8, Mark };
const left_ends = [_]End{ .{ "<|", .open }, .{ "()", .circle }, .{ "*", .diamond_filled }, .{ "o", .diamond_hollow }, .{ "<", .filled } };
const right_ends = [_]End{ .{ "|>", .open }, .{ "()", .circle }, .{ ">", .filled }, .{ "*", .diamond_filled } };

pub fn lex(text: []const u8) ?Operator {
    var op: Operator = .{};
    for (left_ends) |end| if (std.mem.startsWith(u8, text, end[0])) {
        op = .{ .left = end[1], .len = end[0].len };
        break;
    };
    const line = text[op.len..];
    op.line = if (std.mem.startsWith(u8, line, "--")) .solid else if (std.mem.startsWith(u8, line, "..")) .dotted else return null;
    op.len += 2;
    const rest = line[2..];
    for (right_ends) |end| if (std.mem.startsWith(u8, rest, end[0])) {
        op.right = end[1];
        op.len += end[0].len;
        return op;
    };
    if (rest.len != 0 and rest[0] == 'o' and (rest.len == 1 or rest[1] == ' ' or rest[1] == '\t' or rest[1] == '"')) {
        op.right = .diamond_hollow;
        op.len += 1;
    }
    return op;
}

const Name = struct { id: []const u8, generic: ?[]const u8 = null, end: usize };

fn name(s: []const u8) ?Name {
    if (s.len == 0) return null;
    if (s[0] == '`') {
        const close = std.mem.indexOfScalarPos(u8, s, 1, '`') orelse return null;
        if (close == 1) return null;
        return .{ .id = s[1..close], .end = close + 1 };
    }
    var i: usize = 0;
    while (i < s.len) : (i += 1) {
        const c = s[i];
        if (nameByte(c)) continue;
        if ((c == '-' or c == '.') and i != 0 and i + 1 < s.len and nameByte(s[i + 1])) continue;
        break;
    }
    if (i == 0) return null;
    const id = s[0..i];
    if (i >= s.len or s[i] != '~') return .{ .id = id, .end = i };
    var depth: u32 = 1;
    var k = i + 1;
    while (k < s.len) : (k += 1) {
        if (s[k] != '~') continue;
        if (k + 1 < s.len and nameByte(s[k + 1])) {
            depth += 1;
        } else {
            depth -= 1;
            if (depth == 0) return .{ .id = id, .generic = s[i + 1 .. k], .end = k + 1 };
        }
    }
    return .{ .id = id, .end = i };
}

fn nameByte(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_' or c >= 0x80;
}

pub fn generics(arena: std.mem.Allocator, text: []const u8, keep_lead: bool) ![]const u8 {
    if (std.mem.indexOfScalar(u8, text, '~') == null) return text;
    const out = try arena.dupe(u8, text);
    var depth: u32 = 0;
    for (out, 0..) |c, i| {
        if (c != '~' or (keep_lead and i == 0)) continue;
        if (i + 1 < out.len and nameByte(out[i + 1])) {
            out[i] = '<';
            depth += 1;
        } else if (depth > 0) {
            out[i] = '>';
            depth -= 1;
        }
    }
    return out;
}

fn styleLen(s: []const u8) usize {
    if (!std.mem.startsWith(u8, s, ":::")) return 0;
    var i: usize = 3;
    while (i < s.len and nameByte(s[i])) i += 1;
    return i;
}

const Span = struct { text: []const u8, end: usize };

fn stereotype(s: []const u8) ?Span {
    if (!std.mem.startsWith(u8, s, "<<")) return null;
    const close = std.mem.indexOfPos(u8, s, 2, ">>") orelse return null;
    return .{ .text = std.mem.trim(u8, s[2..close], " \t"), .end = skipSpace(s, close + 2) };
}

fn quoted(s: []const u8) ?Span {
    if (s.len == 0 or s[0] != '"') return null;
    const close = std.mem.indexOfScalarPos(u8, s, 1, '"') orelse return null;
    return .{ .text = s[1..close], .end = close + 1 };
}

fn keywordStatement(word: []const u8, rest: []const u8, keywords: []const []const u8) bool {
    if (rest.len == 0 or rest[0] == ':') return false;
    for (keywords) |k| if (eql(word, k)) return true;
    return false;
}

fn firstWord(s: []const u8) []const u8 {
    return s[0 .. std.mem.indexOfAny(u8, s, " \t{") orelse s.len];
}

fn trim(s: []const u8) []const u8 {
    return std.mem.trim(u8, s, " \t");
}

fn skipSpace(s: []const u8, from: usize) usize {
    return std.mem.indexOfNonePos(u8, s, from, " \t") orelse s.len;
}

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}
