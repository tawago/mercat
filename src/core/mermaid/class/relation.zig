//! Relation operators: lexing `<|--`, `*..`, `--()` and their kin, and which class of a
//! relation becomes the drawn edge's source.

const std = @import("std");
const prim = @import("prim");
const model = @import("model.zig");

const Mark = model.Mark;
const Line = model.Line;

pub const Operator = struct {
    left: Mark,
    right: Mark,
    line: Line,
    len: usize,
};

/// The operator at the start of `text`. A right `o` counts only when whitespace, a quote or the
/// end follows it; a left `o` reaches here only after whitespace, since a name swallows it.
pub fn lex(text: []const u8) ?Operator {
    var i: usize = 0;
    const left: Mark = if (startsWith(text, "<|")) blk: {
        i = 2;
        break :blk .triangle;
    } else if (startsWith(text, "()")) blk: {
        i = 2;
        break :blk .circle;
    } else if (text.len != 0 and (text[0] == '*' or text[0] == 'o' or text[0] == '<')) blk: {
        i = 1;
        break :blk switch (text[0]) {
            '*' => .diamond_filled,
            'o' => .diamond_hollow,
            else => .arrow,
        };
    } else .none;
    const line: Line = if (startsWith(text[i..], "--")) .solid else if (startsWith(text[i..], "..")) .dashed else return null;
    i += 2;
    const rest = text[i..];
    const right: Mark, const n: usize = if (startsWith(rest, "|>"))
        .{ .triangle, 2 }
    else if (startsWith(rest, "()"))
        .{ .circle, 2 }
    else if (startsWith(rest, ">"))
        .{ .arrow, 1 }
    else if (startsWith(rest, "*"))
        .{ .diamond_filled, 1 }
    else if (startsWith(rest, "o") and (rest.len == 1 or rest[1] == ' ' or rest[1] == '\t' or rest[1] == '"'))
        .{ .diamond_hollow, 1 }
    else
        .{ .none, 0 };
    return .{ .left = left, .right = right, .line = line, .len = i + n };
}

fn startsWith(s: []const u8, p: []const u8) bool {
    return std.mem.startsWith(u8, s, p);
}

pub const Ends = struct {
    /// Whether the left class is the edge's source, the earlier layer.
    left_is_from: bool,
    arrow_from: prim.ArrowKind,
    arrow_to: prim.ArrowKind,
    kind: prim.EdgeKind,
};

/// The class at the one structural end (triangle or diamond) is the source; otherwise the class
/// written first is. Each end keeps the decoration written at it.
pub fn ends(r: model.Relation) Ends {
    const left_is_from = !(r.right_mark.structural() and !r.left_mark.structural());
    const from_mark, const to_mark = if (left_is_from) .{ r.left_mark, r.right_mark } else .{ r.right_mark, r.left_mark };
    return .{
        .left_is_from = left_is_from,
        .arrow_from = arrow(from_mark),
        .arrow_to = arrow(to_mark),
        .kind = switch (r.line) {
            .solid => .solid,
            .dashed => .dotted,
        },
    };
}

fn arrow(m: Mark) prim.ArrowKind {
    return switch (m) {
        .none => .none,
        .triangle => .open,
        .diamond_filled => .diamond_filled,
        .diamond_hollow => .diamond_hollow,
        .arrow => .filled,
        .circle => .circle,
    };
}

/// The kind a relation asserts; null for a two-way form or a decoration its line does not take.
pub fn kindOf(r: model.Relation) ?model.RelationKind {
    if (r.left_mark != .none and r.right_mark != .none) return null;
    const mark = if (r.left_mark != .none) r.left_mark else r.right_mark;
    return switch (r.line) {
        .solid => switch (mark) {
            .triangle => .generalization,
            .diamond_filled => .composition,
            .diamond_hollow => .aggregation,
            .arrow => .association,
            .none => .link,
            .circle => .lollipop,
        },
        .dashed => switch (mark) {
            .triangle => .realization,
            .arrow => .dependency,
            .none => .dashed_link,
            .diamond_filled, .diamond_hollow, .circle => null,
        },
    };
}

/// The key a relation shares ink under: one per kind that may share, null when it has a label or
/// an end label, or its kind never shares.
pub fn shareKey(r: model.Relation) ?u8 {
    if (r.label != null or r.left_multiplicity != null or r.right_multiplicity != null) return null;
    const kind = kindOf(r) orelse return null;
    return switch (kind) {
        .generalization, .realization, .composition, .aggregation, .association, .link => @intFromEnum(kind) + 1,
        .dependency, .dashed_link, .lollipop => null,
    };
}
