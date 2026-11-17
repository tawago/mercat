//! Class diagram source → Diagram. Line oriented and tolerant: a line that matches no statement
//! is counted in `skipped`. Every string lives in the caller's arena.

const std = @import("std");
const model = @import("model.zig");
const relation = @import("relation.zig");

const Diagram = model.Diagram;
const Class = model.Class;

pub fn parse(arena: std.mem.Allocator, source: []const u8) !Diagram {
    var p: Parser = .{ .arena = arena };
    var lines = std.mem.splitScalar(u8, source, '\n');
    var header = false;
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0 or std.mem.startsWith(u8, line, "%%")) continue;
        if (!header) {
            header = true;
            continue;
        }
        try p.statement(line);
    }
    return p.d;
}

const Parser = struct {
    arena: std.mem.Allocator,
    d: Diagram = .{},
    body: ?usize = null,
    namespaces: std.ArrayList([]const u8) = .empty,

    fn statement(p: *Parser, line: []const u8) !void {
        if (p.body) |ci| {
            if (line[0] == '}') {
                p.body = null;
            } else if (stereotype(line)) |s| {
                try p.d.classes.items[ci].stereotypes.append(p.arena, try guillemets(p.arena, s.text));
            } else {
                try p.feature(ci, line);
            }
            return;
        }
        if (line[0] == '}') {
            if (p.namespaces.pop() == null) p.d.skipped += 1;
            return;
        }
        const word = firstWord(line);
        const rest = std.mem.trimStart(u8, line[word.len..], " \t");
        const keyword = std.mem.trimEnd(u8, word, ":");
        if (eql(word, "direction")) return p.direction(rest);
        if (eql(word, "class")) return p.declaration(rest);
        if (eql(word, "namespace")) return p.namespace(rest);
        if (eql(word, "note")) return p.note(rest);
        if (eql(word, "classDef") or eql(word, "cssClass") or eql(word, "style")) {
            p.d.styling_ignored += 1;
            return;
        }
        for ([_][]const u8{ "click", "callback", "link", "accTitle", "accDescr" }) |silent| {
            if (eql(keyword, silent)) return;
        }
        if (stereotype(line)) |s| {
            const n = name(line[s.end..]) orelse return p.skip();
            const c = try p.class(n);
            try c.stereotypes.append(p.arena, try guillemets(p.arena, s.text));
            return;
        }
        if (try p.relationLine(line)) return;
        if (try p.featureLine(line)) return;
        p.skip();
    }

    fn skip(p: *Parser) void {
        p.d.skipped += 1;
    }

    fn direction(p: *Parser, rest: []const u8) void {
        const word = firstWord(rest);
        p.d.direction = if (eql(word, "TB") or eql(word, "TD"))
            .TD
        else if (eql(word, "BT"))
            .BT
        else if (eql(word, "LR"))
            .LR
        else if (eql(word, "RL"))
            .RL
        else
            return p.skip();
    }

    fn class(p: *Parser, n: Name) !*Class {
        const c = try p.d.ensure(p.arena, n.id, try n.display(p.arena));
        if (c.namespace == null and p.namespaces.items.len != 0) c.namespace = p.namespaces.items[p.namespaces.items.len - 1];
        return c;
    }

    fn declaration(p: *Parser, rest: []const u8) !void {
        const n = name(rest) orelse return p.skip();
        const c = try p.class(n);
        var tail = std.mem.trimStart(u8, rest[n.end..], " \t");
        if (std.mem.startsWith(u8, tail, "[\"")) {
            if (std.mem.indexOfPos(u8, tail, 2, "\"]")) |close| {
                c.name = tail[2..close];
                c.labelled = true;
                tail = std.mem.trimStart(u8, tail[close + 2 ..], " \t");
            }
        }
        tail = p.styleSuffix(tail);
        if (stereotype(tail)) |s| {
            try c.stereotypes.append(p.arena, try guillemets(p.arena, s.text));
            tail = std.mem.trimStart(u8, tail[s.end..], " \t");
        }
        if (tail.len == 0 or tail[0] != '{') return;
        const inner = std.mem.trim(u8, tail[1..], " \t");
        if (std.mem.indexOfScalar(u8, inner, '}')) |close| {
            const one = std.mem.trim(u8, inner[0..close], " \t");
            if (one.len != 0) try p.feature(p.d.find(c.id).?, one);
            return;
        }
        p.body = p.d.find(c.id).?;
        if (inner.len != 0) try p.feature(p.body.?, inner);
    }

    fn styleSuffix(p: *Parser, tail: []const u8) []const u8 {
        const n = styleLen(tail);
        if (n == 0) return tail;
        p.d.styling_ignored += 1;
        return std.mem.trimStart(u8, tail[n..], " \t");
    }

    fn namespace(p: *Parser, rest: []const u8) !void {
        const n = name(rest) orelse return p.skip();
        try p.namespaces.append(p.arena, n.id);
        try p.d.namespaces.append(p.arena, n.id);
    }

    fn note(p: *Parser, rest: []const u8) !void {
        var target: ?[]const u8 = null;
        var tail = rest;
        if (eql(firstWord(rest), "for")) {
            const after = std.mem.trimStart(u8, rest[3..], " \t");
            const n = name(after) orelse return p.skip();
            target = n.id;
            tail = std.mem.trimStart(u8, after[n.end..], " \t");
        }
        const text = if (quoted(tail)) |q| q.text else tail;
        try p.d.notes.append(p.arena, .{ .target = target, .text = text });
    }

    fn relationLine(p: *Parser, line: []const u8) !bool {
        const a = name(line) orelse return false;
        var styled: u32 = 0;
        var i = a.end;
        const a_style = styleLen(line[i..]);
        if (a_style != 0) styled += 1;
        i = skipSpace(line, i + a_style);
        const m1 = quoted(line[i..]);
        if (m1) |q| i = skipSpace(line, i + q.end);
        const op = relation.lex(line[i..]) orelse return false;
        i = skipSpace(line, i + op.len);
        const m2 = quoted(line[i..]);
        if (m2) |q| i = skipSpace(line, i + q.end);
        const b = name(line[i..]) orelse return false;
        i += b.end;
        const b_style = styleLen(line[i..]);
        if (b_style != 0) styled += 1;
        var tail = std.mem.trimStart(u8, line[i + b_style ..], " \t");
        var label: ?[]const u8 = null;
        if (tail.len != 0) {
            if (tail[0] != ':') return false;
            tail = std.mem.trim(u8, tail[1..], " \t");
            if (tail.len != 0) label = tail;
        }
        p.d.styling_ignored += styled;
        _ = try p.class(a);
        _ = try p.class(b);
        try p.d.relations.append(p.arena, .{
            .left = a.id,
            .right = b.id,
            .left_mark = op.left,
            .right_mark = op.right,
            .line = op.line,
            .label = label,
            .left_multiplicity = if (m1) |q| q.text else null,
            .right_multiplicity = if (m2) |q| q.text else null,
        });
        return true;
    }

    fn featureLine(p: *Parser, line: []const u8) !bool {
        const n = name(line) orelse return false;
        const tail = std.mem.trimStart(u8, line[n.end..], " \t");
        if (tail.len == 0 or tail[0] != ':') return false;
        const text = std.mem.trim(u8, tail[1..], " \t");
        const c = try p.class(n);
        if (text.len == 0) return true;
        if (stereotype(text)) |s| {
            try c.stereotypes.append(p.arena, try guillemets(p.arena, s.text));
            return true;
        }
        try p.feature(p.d.find(n.id).?, text);
        return true;
    }

    fn feature(p: *Parser, ci: usize, text: []const u8) !void {
        const c = &p.d.classes.items[ci];
        const shown = try generics(p.arena, text, true);
        if (std.mem.indexOfScalar(u8, text, '(') != null) {
            try c.operations.append(p.arena, shown);
        } else {
            try c.attributes.append(p.arena, shown);
        }
    }
};

const Name = struct {
    id: []const u8,
    generic: ?[]const u8 = null,
    end: usize,

    fn display(n: Name, arena: std.mem.Allocator) ![]const u8 {
        const g = n.generic orelse return n.id;
        return std.fmt.allocPrint(arena, "{s}<{s}>", .{ n.id, try generics(arena, g, false) });
    }
};

/// A class name at the start of `s`: a backticked name, or name bytes with an optional generic
/// parameter between tildes.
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

/// `~T~` pairs read as `<T>`, nesting included: a tilde followed by a name byte opens, any
/// other closes an open one. A leading tilde of a feature is its visibility mark and stays.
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

/// The length of a `:::name` style suffix at the start of `s`, or 0.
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

fn guillemets(arena: std.mem.Allocator, s: []const u8) ![]const u8 {
    return std.fmt.allocPrint(arena, "«{s}»", .{s});
}

fn quoted(s: []const u8) ?Span {
    if (s.len == 0 or s[0] != '"') return null;
    const close = std.mem.indexOfScalarPos(u8, s, 1, '"') orelse return null;
    return .{ .text = s[1..close], .end = close + 1 };
}

fn firstWord(s: []const u8) []const u8 {
    const end = std.mem.indexOfAny(u8, s, " \t{") orelse s.len;
    return s[0..end];
}

fn skipSpace(s: []const u8, from: usize) usize {
    var i = from;
    while (i < s.len and (s[i] == ' ' or s[i] == '\t')) i += 1;
    return i;
}

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}
