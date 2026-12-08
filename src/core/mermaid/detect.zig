const std = @import("std");
const text = @import("text");

pub const Kind = enum {
    flowchart,
    sequence,
    class_diagram,
    state,
    er,
    unsupported,

    pub fn fromSource(src: []const u8) Kind {
        return if (head(src)) |h| h.kind else .unsupported;
    }
};

const keywords = [_]struct { []const u8, Kind }{
    .{ "graph", .flowchart },
    .{ "flowchart", .flowchart },
    .{ "sequenceDiagram", .sequence },
    .{ "classDiagram", .class_diagram },
    .{ "stateDiagram", .state },
    .{ "erDiagram", .er },
};

const directions = [_][]const u8{ "TB", "TD", "BT", "LR", "RL" };

const Head = struct { kind: Kind, indented: bool, rest: []const u8 };

fn head(src: []const u8) ?Head {
    const line = firstLine(text.stripBom(src)) orelse return null;
    const body = std.mem.trimStart(u8, line, " \t");
    for (keywords) |k| {
        if (std.mem.startsWith(u8, body, k[0])) {
            return .{ .kind = k[1], .indented = body.len != line.len, .rest = body[k[0].len..] };
        }
    }
    return null;
}

pub fn looksLikeBareMermaid(src: []const u8) bool {
    const h = head(src) orelse return false;
    if (h.indented) return false;
    const rest = if (std.mem.startsWith(u8, h.rest, "-v2")) h.rest[3..] else h.rest;
    if (!endsWord(rest)) return false;
    if (h.kind == .flowchart and !startsWithDirection(std.mem.trim(u8, rest, " \t;:"))) return false;
    return !hasMermaidFence(text.stripBom(src));
}

fn startsWithDirection(s: []const u8) bool {
    for (directions) |d| {
        if (std.mem.startsWith(u8, s, d) and endsWord(s[d.len..])) return true;
    }
    return false;
}

fn endsWord(rest: []const u8) bool {
    return rest.len == 0 or std.mem.indexOfScalar(u8, " \t;:", rest[0]) != null;
}

fn firstLine(src: []const u8) ?[]const u8 {
    var lines = std.mem.tokenizeAny(u8, src, "\r\n");
    while (lines.next()) |raw| {
        const line = std.mem.trimEnd(u8, raw, " \t");
        const body = std.mem.trimStart(u8, line, " \t");
        if (body.len == 0 or std.mem.startsWith(u8, body, "%%")) continue;
        return line;
    }
    return null;
}

fn hasMermaidFence(src: []const u8) bool {
    var lines = std.mem.tokenizeAny(u8, src, "\r\n");
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t");
        if (!std.mem.startsWith(u8, line, "```") and !std.mem.startsWith(u8, line, "~~~")) continue;
        if (std.mem.startsWith(u8, std.mem.trimStart(u8, line, "`~ \t"), "mermaid")) return true;
    }
    return false;
}

test "fromSource names the kind from the first meaningful line; looksLikeBareMermaid is stricter" {
    const cases = [_]struct { []const u8, Kind }{
        .{ "\xEF\xBB\xBF%% note\r\n\r\n  graph LR\r\nA-->B", .flowchart },
        .{ "graphviz", .flowchart },
        .{ "flowchart TD", .flowchart },
        .{ "sequenceDiagram", .sequence },
        .{ "classDiagram", .class_diagram },
        .{ "stateDiagram", .state },
        .{ "stateDiagram-v2\n", .state },
        .{ "erDiagram", .er },
        .{ "---\ntitle: x\n---\ngraph TD", .unsupported },
        .{ "%% only\n", .unsupported },
        .{ "pie", .unsupported },
        .{ "gantt", .unsupported },
    };
    for (cases) |case| try std.testing.expectEqual(case[1], Kind.fromSource(case[0]));
    try std.testing.expect(looksLikeBareMermaid("flowchart;TD"));
    try std.testing.expect(!looksLikeBareMermaid("graph LR\n```mermaid\n```"));
}
