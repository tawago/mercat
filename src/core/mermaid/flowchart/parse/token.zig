const std = @import("std");
const prim = @import("prim");
const sg = @import("../../engine/sem_graph.zig");

pub const Kind = enum { header, dir, subgraph, end, class_def, class, direction, id, string, open, close, link, pipe, semicolon, comma, colon, amp, newline, eof, other };

pub const Link = struct { kind: sg.EdgeKind, from: sg.ArrowEnd, to: sg.ArrowEnd, label: ?[]const u8 };

pub const Token = struct { kind: Kind, text: []const u8, link: ?Link = null };

pub const Shaped = struct { shape: sg.NodeShape, label: []const u8 };

const Closer = struct { sg.NodeShape, []const u8 };

pub const Scanner = struct {
    src: []const u8,
    pos: usize = 0,

    pub fn at(sc: Scanner, offset: usize) u8 {
        const i = sc.pos + offset;
        return if (i < sc.src.len) sc.src[i] else 0;
    }

    pub fn done(sc: Scanner) bool {
        return sc.pos >= sc.src.len;
    }

    pub fn skip(sc: *Scanner, n: usize) void {
        sc.pos = @min(sc.src.len, sc.pos + n);
    }

    pub fn until(sc: *Scanner, stops: []const u8) []const u8 {
        const start = sc.pos;
        while (!sc.done() and std.mem.indexOfScalar(u8, stops, sc.at(0)) == null) sc.skip(1);
        return sc.src[start..sc.pos];
    }

    fn quoted(sc: *Scanner) []const u8 {
        sc.skip(1);
        const text = sc.until("\"\n");
        if (sc.at(0) == '"') sc.skip(1);
        return text;
    }

    pub fn peek(sc: Scanner) Token {
        var copy = sc;
        return copy.next();
    }

    pub fn next(sc: *Scanner) Token {
        while (true) switch (sc.at(0)) {
            ' ', '\t' => sc.skip(1),
            '%' => if (sc.at(1) == '%') {
                _ = sc.until("\n");
            } else break,
            else => break,
        };
        if (sc.done()) return .{ .kind = .eof, .text = "" };
        const start = sc.pos;
        const c = sc.src[start];
        if (std.mem.indexOfScalar(u8, "-=~<ox", c) != null) if (sc.link()) |t| return t;
        var n: usize = 1;
        const kind: Kind = switch (c) {
            '\n' => .newline,
            '\r' => blk: {
                n += @intFromBool(sc.at(1) == '\n');
                break :blk .newline;
            },
            '|' => .pipe,
            ';' => .semicolon,
            ',' => .comma,
            ':' => .colon,
            '&' => .amp,
            '[', '(', '{', '>' => .open,
            ']', ')', '}' => .close,
            '"' => return .{ .kind = .string, .text = sc.quoted() },
            else => if (isWordByte(c)) {
                while (isWordByte(sc.at(0))) sc.skip(1);
                const text = sc.src[start..sc.pos];
                return .{ .kind = keyword(text), .text = text };
            } else .other,
        };
        sc.skip(n);
        return .{ .kind = kind, .text = sc.src[start..sc.pos] };
    }

    fn link(sc: *Scanner) ?Token {
        const start = sc.pos;
        if (sc.at(0) == '<' or sc.at(0) == 'o' or sc.at(0) == 'x') {
            if (std.mem.indexOfScalar(u8, "-=~", sc.at(1)) == null) return null;
            sc.skip(1);
        }
        const connector = sc.at(0);
        const run_start = sc.pos;
        while (sc.at(0) == connector or (connector == '-' and sc.at(0) == '.')) sc.skip(1);
        const run = sc.src[run_start..sc.pos];
        var dotted = std.mem.indexOfScalar(u8, run, '.') != null;
        var label: ?[]const u8 = null;
        if (connector == '~') {
            if (run.len < 3) return sc.reset(start);
        } else if (!sc.tail(run[run.len - 1] == connector and run.len >= 2) and sc.pos - start < 3) {
            label = sc.inlineLabel(connector, &dotted) orelse return sc.reset(start);
        }
        const text = sc.src[start..sc.pos];
        return .{ .kind = .link, .text = text, .link = .{
            .kind = switch (connector) {
                '~' => .invisible,
                '=' => .thick,
                else => if (dotted) .dotted else .solid,
            },
            .from = endMarker(text[0], '<'),
            .to = endMarker(text[text.len - 1], '>'),
            .label = label,
        } };
    }

    fn reset(sc: *Scanner, pos: usize) ?Token {
        sc.pos = pos;
        return null;
    }

    fn tail(sc: *Scanner, complete: bool) bool {
        const c = sc.at(0);
        if (c != '>' and !((c == 'o' or c == 'x') and complete)) return false;
        sc.skip(1);
        return true;
    }

    fn inlineLabel(sc: *Scanner, connector: u8, dotted: *bool) ?[]const u8 {
        const c0 = sc.at(0);
        if (sc.done() or c0 == '\n' or c0 == '\r' or c0 == '|') return null;
        while (sc.at(0) == ' ' or sc.at(0) == '\t') sc.skip(1);
        const start = sc.pos;
        var end = sc.pos;
        while (!sc.done()) {
            const c = sc.at(0);
            if (c == '\n' or c == '\r') return null;
            if (c == connector or (connector == '-' and c == '.')) {
                const n = sc.at(1);
                if (n == connector or n == '.' or n == '>' or n == 'o' or n == 'x') break;
            }
            sc.skip(1);
            if (c != ' ' and c != '\t') end = sc.pos;
        }
        if (sc.done()) return null;
        var closed = false;
        while (true) {
            const c = sc.at(0);
            if (c == connector and !sc.done()) {
                closed = true;
            } else if (connector == '-' and c == '.') {
                dotted.* = true;
            } else break;
            sc.skip(1);
        }
        if (!closed) return null;
        _ = sc.tail(true);
        return std.mem.trim(u8, sc.src[start..end], " \t");
    }

    fn span(sc: *Scanner, closes: []const []const u8) []const u8 {
        const start = sc.pos;
        scan: while (!sc.done() and sc.at(0) != '\n') {
            if (sc.at(0) == '"') {
                _ = sc.quoted();
                continue;
            }
            for (closes) |close| if (std.mem.startsWith(u8, sc.src[sc.pos..], close)) break :scan;
            sc.skip(1);
        }
        return unquote(sc.src[start..sc.pos]);
    }

    pub fn rawUntil(sc: *Scanner, close: []const u8, past_line_end: bool) []const u8 {
        const text = sc.span(&.{close});
        if (past_line_end or sc.at(0) == close[0]) sc.skip(close.len);
        return text;
    }

    pub fn shape(sc: *Scanner) Shaped {
        const open = sc.next().text[0];
        const second = sc.peek();
        if (second.kind == .open and open != '>') {
            _ = sc.next();
            const double: Closer = switch (open) {
                '[' => switch (second.text[0]) {
                    '[' => .{ .subroutine, "]]" },
                    '(' => .{ .cylinder, ")]" },
                    else => .{ .rect, "]" },
                },
                '(' => switch (second.text[0]) {
                    '(' => blk: {
                        const third = sc.peek();
                        if (third.kind != .open or third.text[0] != '(') break :blk .{ .circle, "))" };
                        _ = sc.next();
                        break :blk .{ .double_circle, ")))" };
                    },
                    '[' => .{ .stadium, "])" },
                    else => .{ .round, ")" },
                },
                else => .{ .hexagon, "}}" },
            };
            return .{ .shape = double[0], .label = sc.rawUntil(double[1], true) };
        }
        if (open == '[' and (sc.at(0) == '/' or sc.at(0) == '\\')) return sc.slanted();
        const single: Closer = switch (open) {
            '[' => .{ .rect, "]" },
            '(' => .{ .round, ")" },
            '{' => .{ .rhombus, "}" },
            else => .{ .asymmetric_right, "]" },
        };
        return .{ .shape = single[0], .label = sc.rawUntil(single[1], false) };
    }

    fn slanted(sc: *Scanner) Shaped {
        const lead = sc.at(0);
        sc.skip(1);
        const label = sc.span(&.{ "/]", "\\]" });
        if (sc.done()) return .{ .shape = .rect, .label = label };
        const close = sc.at(0);
        sc.skip(1);
        if (sc.at(0) == ']') sc.skip(1);
        return .{ .label = label, .shape = switch (close) {
            '/' => if (lead == '/') .parallelogram else .trapezoid_alt,
            '\\' => if (lead == '/') .trapezoid else .parallelogram_alt,
            else => .rect,
        } };
    }
};

fn isWordByte(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_';
}

fn keyword(text: []const u8) Kind {
    const table = [_]struct { []const u8, Kind }{
        .{ "flowchart", .header },   .{ "graph", .header },       .{ "subgraph", .subgraph }, .{ "end", .end },
        .{ "classDef", .class_def }, .{ "classdef", .class_def }, .{ "class", .class },       .{ "direction", .direction },
    };
    if (prim.DirectionWord.parse(text) != null) return .dir;
    for (table) |entry| if (std.mem.eql(u8, text, entry[0])) return entry[1];
    return .id;
}

fn endMarker(c: u8, arrow: u8) sg.ArrowEnd {
    if (c == arrow) return .filled;
    return switch (c) {
        'o' => .circle,
        'x' => .cross,
        else => .none,
    };
}

pub fn unquote(text: []const u8) []const u8 {
    const t = std.mem.trimEnd(u8, std.mem.trimStart(u8, text, " \t"), " \t\r");
    if (t.len >= 2 and (t[0] == '"' or t[0] == '\'') and t[t.len - 1] == t[0]) return t[1 .. t.len - 1];
    return t;
}
