const std = @import("std");
const prim = @import("prim");

pub const Cardinality = enum { zero_or_one, one_or_more, zero_or_more, only_one, parent };

pub const Attribute = struct { type: []const u8, name: []const u8, keys: []const u8 = "", comment: []const u8 = "" };

pub const Entity = struct {
    id: []const u8,
    alias: ?[]const u8 = null,
    attributes: std.ArrayList(Attribute) = .empty,
    group: ?usize = null,
};

pub const Relation = struct {
    ends: [2][]const u8,
    marks: [2]Cardinality,
    line: prim.EdgeKind,
    label: ?[]const u8,
    source: []const u8,
};

pub const Group = struct { id: []const u8, title: []const u8, parent: ?usize, direction: ?prim.Direction = null };

pub const Diagram = struct {
    direction: ?prim.Direction = null,
    entities: std.ArrayList(Entity) = .empty,
    relations: std.ArrayList(Relation) = .empty,
    groups: std.ArrayList(Group) = .empty,
    unread: std.ArrayList([]const u8) = .empty,
    to_groups: std.ArrayList([]const u8) = .empty,
    unclosed: ?[]const u8 = null,
    styling_ignored: u32 = 0,

    pub fn find(d: *const Diagram, id: []const u8) ?usize {
        for (d.entities.items, 0..) |e, i| if (std.mem.eql(u8, e.id, id)) return i;
        return null;
    }

    fn findGroup(d: *const Diagram, id: []const u8) ?usize {
        for (d.groups.items, 0..) |g, i| if (std.mem.eql(u8, g.id, id)) return i;
        return null;
    }
};

const Error = std.mem.Allocator.Error;
const Word = struct { []const u8, Cardinality };
const cardinalities = [_]Word{
    .{ "one or zero", .zero_or_one }, .{ "one or more", .one_or_more },   .{ "one or many", .one_or_more },
    .{ "zero or one", .zero_or_one }, .{ "zero or more", .zero_or_more }, .{ "zero or many", .zero_or_more },
    .{ "only one", .only_one },       .{ "one", .only_one },              .{ "many(0)", .zero_or_more },
    .{ "many(1)", .one_or_more },     .{ "many", .zero_or_more },         .{ "1+", .one_or_more },
    .{ "0+", .zero_or_more },         .{ "1", .only_one },                .{ "||", .only_one },
    .{ "|o", .zero_or_one },          .{ "o|", .zero_or_one },            .{ "}o", .zero_or_more },
    .{ "o{", .zero_or_more },         .{ "}|", .one_or_more },            .{ "|{", .one_or_more },
};
const lines = [_]struct { []const u8, prim.EdgeKind }{
    .{ "--", .solid },  .{ "..", .dotted },            .{ ".-", .dotted },
    .{ "-.", .dotted }, .{ "optionally to", .dotted }, .{ "to", .solid },
};

pub fn parse(arena: std.mem.Allocator, source: []const u8) Error!Diagram {
    var p: Parser = .{ .arena = arena, .s = source };
    p.blank();
    _ = p.keyword("erDiagram");
    while (true) {
        p.blank();
        if (p.at == p.s.len) break;
        const start = p.at;
        const counts = [2]usize{ p.d.entities.items.len, p.d.groups.items.len };
        if (try p.statement()) continue;
        // A line that fails half way leaves nothing behind but the line itself.
        p.d.entities.shrinkRetainingCapacity(counts[0]);
        p.d.groups.shrinkRetainingCapacity(counts[1]);
        p.at = start;
        try p.d.unread.append(arena, p.restOfLine());
    }
    try p.dropGroupEnds();
    return p.d;
}

const Parser = struct {
    arena: std.mem.Allocator,
    s: []const u8,
    at: usize = 0,
    d: Diagram = .{},
    open: std.ArrayList(usize) = .empty,

    /// Reads one statement; false when the text at the cursor is not one.
    fn statement(p: *Parser) Error!bool {
        const start = p.at;
        if (p.accessibility()) return true;
        if (p.keyword("direction")) {
            p.spaces();
            for (std.enums.values(prim.DirectionWord)) |w| if (p.keyword(@tagName(w))) {
                if (p.open.getLastOrNull()) |g| p.d.groups.items[g].direction = w.direction() else p.d.direction = w.direction();
                return p.endsLine();
            };
            p.at = start;
        }
        if (p.keyword("subgraph")) {
            if (!p.endsEntityName()) return p.subgraph();
            p.at = start;
        }
        if (p.keyword("end")) {
            if (!p.endsEntityName() or p.endsLine()) return p.open.pop() != null;
            p.at = start;
        }
        for ([_][]const u8{ "classDef", "class", "style" }) |word| if (p.keyword(word)) {
            if (!p.endsEntityName()) {
                _ = p.restOfLine();
                p.d.styling_ignored += 1;
                return true;
            }
            p.at = start;
        };
        return p.entity();
    }

    fn accessibility(p: *Parser) bool {
        const start = p.at;
        if (p.keyword("accTitle") or p.keyword("accDescr")) {
            p.spaces();
            if (p.match(":")) {
                _ = p.restOfLine();
                return true;
            }
            if (p.match("{")) if (std.mem.indexOfScalarPos(u8, p.s, p.at, '}')) |close| {
                p.at = close + 1;
                return true;
            };
        }
        p.at = start;
        return false;
    }

    fn subgraph(p: *Parser) Error!bool {
        p.spaces();
        const id = p.name() orelse return false;
        p.spaces();
        var title = id;
        if (p.match("[")) {
            const close = std.mem.indexOfAnyPos(u8, p.s, p.at, "]\n") orelse return false;
            if (p.s[close] != ']') return false;
            title = std.mem.trim(u8, p.s[p.at..close], " \t\"");
            p.at = close + 1;
        }
        if (!p.endsLine()) return false;
        try p.open.append(p.arena, p.d.groups.items.len);
        try p.d.groups.append(p.arena, .{ .id = id, .title = title, .parent = if (p.open.items.len > 1) p.open.items[p.open.items.len - 2] else null });
        return true;
    }

    fn entity(p: *Parser) Error!bool {
        const start = p.at;
        const a = p.name() orelse return false;
        p.spaces();
        if (p.match("[")) {
            p.spaces();
            const alias = p.name() orelse return false;
            p.spaces();
            if (!p.match("]")) return false;
            const e = try p.mention(a);
            if (e.alias == null) e.alias = alias;
            p.spaces();
            p.classNames();
            return try p.block(a) or p.endsLine();
        }
        p.classNames();
        if (p.cardinality()) |left| {
            p.spaces();
            const line = p.lineKind() orelse return false;
            p.spaces();
            const right = p.cardinality() orelse return false;
            p.spaces();
            const b = p.name() orelse return false;
            p.spaces();
            p.classNames();
            const label = if (p.match(":")) std.mem.trim(u8, p.restOfLine(), " \t\"") else "";
            if (!p.endsLine()) return false;
            _ = try p.mention(a);
            _ = try p.mention(b);
            try p.d.relations.append(p.arena, .{
                .ends = .{ a, b },
                .marks = .{ left, right },
                .line = line,
                .label = if (label.len == 0) null else label,
                .source = std.mem.trimEnd(u8, p.s[start..p.at], " \t\r"),
            });
            return true;
        }
        if (p.at == p.s.len or p.s[p.at] != '{') {
            if (!p.endsLine()) return false;
            _ = try p.mention(a);
            return true;
        }
        _ = try p.mention(a);
        return p.block(a);
    }

    fn mention(p: *Parser, id: []const u8) Error!*Entity {
        const i = p.d.find(id) orelse blk: {
            try p.d.entities.append(p.arena, .{ .id = id });
            break :blk p.d.entities.items.len - 1;
        };
        const e = &p.d.entities.items[i];
        const group = p.open.getLastOrNull() orelse return e;
        // The innermost subgraph that names an entity holds it; otherwise the first one does.
        var up: ?usize = group;
        while (up) |g| : (up = p.d.groups.items[g].parent) if (e.group == null or e.group == g) {
            e.group = group;
            break;
        };
        return e;
    }

    fn block(p: *Parser, id: []const u8) Error!bool {
        if (!p.match("{")) return false;
        const e = p.d.find(id).?;
        while (true) {
            p.blank();
            if (p.match("}")) return true;
            if (p.at == p.s.len) {
                p.d.unclosed = id;
                return true;
            }
            const start = p.at;
            if (p.attribute()) |a| {
                try p.d.entities.items[e].attributes.append(p.arena, a);
                continue;
            }
            p.at = start;
            const end = std.mem.indexOfAnyPos(u8, p.s, start + 1, "}\n") orelse p.s.len;
            try p.d.unread.append(p.arena, std.mem.trim(u8, p.s[start..end], " \t\r"));
            p.at = end;
        }
    }

    fn attribute(p: *Parser) ?Attribute {
        const kind = p.attributeWord() orelse return null;
        p.spaces();
        var out: Attribute = .{ .type = kind, .name = p.attributeWord() orelse return null };
        p.spaces();
        const start = p.at;
        while (p.key()) {
            out.keys = p.s[start..p.at];
            p.spaces();
            if (!p.match(",")) break;
            p.spaces();
        }
        p.at = start + out.keys.len;
        p.spaces();
        if (p.at < p.s.len and p.s[p.at] == '"') {
            const close = std.mem.indexOfScalarPos(u8, p.s, p.at + 1, '"') orelse return null;
            out.comment = p.s[p.at + 1 .. close];
            p.at = close + 1;
        }
        p.spaces();
        // Another attribute may follow on the line, but nothing else may.
        return if (p.at == p.s.len or p.s[p.at] == '\n' or p.s[p.at] == '}' or attributeByte(p.s[p.at]) or p.s[p.at] == '`') out else null;
    }

    fn key(p: *Parser) bool {
        return for ([_][]const u8{ "PK", "FK", "UK" }) |k| {
            if (p.keyword(k)) break true;
        } else false;
    }

    fn attributeWord(p: *Parser) ?[]const u8 {
        const start = p.at;
        if (p.match("`")) {
            const close = std.mem.indexOfAnyPos(u8, p.s, p.at, "`\n") orelse return null;
            if (p.s[close] != '`' or close == p.at) return null;
            p.at = close + 1;
            return p.s[start + 1 .. close];
        }
        while (p.at < p.s.len and attributeByte(p.s[p.at])) p.at += 1;
        if (p.at == start) return null;
        _ = p.match("?");
        return p.s[start..p.at];
    }

    fn name(p: *Parser) ?[]const u8 {
        const start = p.at;
        if (p.match("\"")) {
            const close = std.mem.indexOfAnyPos(u8, p.s, p.at, "\"\n") orelse return null;
            if (p.s[close] != '"' or close == p.at) return null;
            p.at = close + 1;
            return p.s[start + 1 .. close];
        }
        while (p.at < p.s.len and nameByte(p.s[p.at])) p.at += 1;
        return if (p.at == start) null else p.s[start..p.at];
    }

    fn cardinality(p: *Parser) ?Cardinality {
        for (cardinalities) |c| if (p.phrase(c[0])) return c[1];
        const next = if (p.at + 1 < p.s.len) p.s[p.at + 1] else return null;
        if (std.ascii.toLower(p.s[p.at]) != 'u' or std.mem.indexOfScalar(u8, ".-|", next) == null) return null;
        p.at += 1;
        return .parent;
    }

    fn lineKind(p: *Parser) ?prim.EdgeKind {
        for (lines) |l| if (p.phrase(l[0])) return l[1];
        return null;
    }

    fn classNames(p: *Parser) void {
        if (!p.match(":::")) return;
        while (p.name() != null) {
            p.d.styling_ignored += 1;
            const end = p.at;
            p.spaces();
            if (!p.match(",")) {
                p.at = end;
                break;
            }
            p.spaces();
        }
        p.spaces();
    }

    /// Whether the word just read names an entity: a cardinality, `{`, `[` or nothing follows it.
    fn endsEntityName(p: *Parser) bool {
        const start = p.at;
        defer p.at = start;
        p.spaces();
        if (p.at == p.s.len or std.mem.indexOfScalar(u8, "\n{[", p.s[p.at]) != null) return true;
        if (p.cardinality() == null) return false;
        p.spaces();
        return p.lineKind() != null;
    }

    fn dropGroupEnds(p: *Parser) Error!void {
        var kept: usize = 0;
        for (p.d.relations.items) |r| {
            if (p.d.findGroup(r.ends[0]) != null or p.d.findGroup(r.ends[1]) != null) {
                try p.d.to_groups.append(p.arena, r.source);
                continue;
            }
            p.d.relations.items[kept] = r;
            kept += 1;
        }
        p.d.relations.shrinkRetainingCapacity(kept);
        kept = 0;
        for (p.d.entities.items) |e| {
            if (p.d.findGroup(e.id) != null) continue;
            p.d.entities.items[kept] = e;
            kept += 1;
        }
        p.d.entities.shrinkRetainingCapacity(kept);
    }

    fn match(p: *Parser, text: []const u8) bool {
        if (!std.mem.startsWith(u8, p.s[p.at..], text)) return false;
        p.at += text.len;
        return true;
    }

    fn keyword(p: *Parser, word: []const u8) bool {
        const rest = p.s[p.at..];
        if (!std.mem.startsWith(u8, rest, word) or (rest.len > word.len and nameByte(rest[word.len]))) return false;
        p.at += word.len;
        return true;
    }

    fn phrase(p: *Parser, text: []const u8) bool {
        const rest = p.s[p.at..];
        if (rest.len < text.len or !std.ascii.eqlIgnoreCase(rest[0..text.len], text)) return false;
        if (std.ascii.isAlphabetic(text[text.len - 1]) and std.ascii.isAlphabetic(text[0]) and rest.len > text.len and wordByte(rest[text.len])) return false;
        p.at += text.len;
        return true;
    }

    fn spaces(p: *Parser) void {
        p.at = std.mem.indexOfNonePos(u8, p.s, p.at, " \t\r") orelse p.s.len;
    }

    fn blank(p: *Parser) void {
        while (true) {
            p.at = std.mem.indexOfNonePos(u8, p.s, p.at, " \t\r\n") orelse p.s.len;
            if (!std.mem.startsWith(u8, p.s[p.at..], "%%")) return;
            _ = p.restOfLine();
        }
    }

    fn endsLine(p: *Parser) bool {
        p.spaces();
        return p.at == p.s.len or p.s[p.at] == '\n';
    }

    fn restOfLine(p: *Parser) []const u8 {
        const start = p.at;
        p.at = std.mem.indexOfScalarPos(u8, p.s, start, '\n') orelse p.s.len;
        return std.mem.trimEnd(u8, p.s[start..p.at], " \t\r");
    }
};

fn wordByte(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_' or c >= 0x80;
}

fn nameByte(c: u8) bool {
    return wordByte(c) or c == '-' or c == '.' or c == '*';
}

fn attributeByte(c: u8) bool {
    return wordByte(c) or std.mem.indexOfScalar(u8, "-[]().,*~<>", c) != null;
}
