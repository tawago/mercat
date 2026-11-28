const std = @import("std");
const relation = @import("relation.zig");
const model = @import("model.zig");

test "every operator form lexes to its two ends and line" {
    const cases = [_]struct { []const u8, model.Mark, model.Mark, model.Line, usize }{
        .{ "<|--", .triangle, .none, .solid, 4 },
        .{ "--|>", .none, .triangle, .solid, 4 },
        .{ "<|..", .triangle, .none, .dashed, 4 },
        .{ "..|>", .none, .triangle, .dashed, 4 },
        .{ "*--", .diamond_filled, .none, .solid, 3 },
        .{ "--*", .none, .diamond_filled, .solid, 3 },
        .{ "o--", .diamond_hollow, .none, .solid, 3 },
        .{ "--o ", .none, .diamond_hollow, .solid, 3 },
        .{ "-->", .none, .arrow, .solid, 3 },
        .{ "<--", .arrow, .none, .solid, 3 },
        .{ "..>", .none, .arrow, .dashed, 3 },
        .{ "<..", .arrow, .none, .dashed, 3 },
        .{ "--", .none, .none, .solid, 2 },
        .{ "..", .none, .none, .dashed, 2 },
        .{ "()--", .circle, .none, .solid, 4 },
        .{ "--()", .none, .circle, .solid, 4 },
        .{ "<|--|>", .triangle, .triangle, .solid, 6 },
        .{ "*--*", .diamond_filled, .diamond_filled, .solid, 4 },
        .{ "<-->", .arrow, .arrow, .solid, 4 },
        .{ "o..o\"", .diamond_hollow, .diamond_hollow, .dashed, 4 },
    };
    for (cases) |c| {
        const op = relation.lex(c[0]).?;
        try std.testing.expectEqual(c[1], op.left);
        try std.testing.expectEqual(c[2], op.right);
        try std.testing.expectEqual(c[3], op.line);
        try std.testing.expectEqual(c[4], op.len);
    }
}

test "a right o glued to the next name is the name's first letter" {
    const op = relation.lex("--oB").?;
    try std.testing.expectEqual(model.Mark.none, op.right);
    try std.testing.expectEqual(@as(usize, 2), op.len);
    try std.testing.expect(relation.lex("-x") == null);
    try std.testing.expect(relation.lex("") == null);
}

fn rel(left: model.Mark, right: model.Mark, line: model.Line) model.Relation {
    return .{ .left = "L", .right = "R", .left_mark = left, .right_mark = right, .line = line };
}

test "the one structural end is the source; otherwise the class written first is" {
    const general_left = relation.ends(rel(.triangle, .none, .solid));
    try std.testing.expect(general_left.left_is_from);
    try std.testing.expectEqual(.open, general_left.arrow_from);
    try std.testing.expectEqual(.none, general_left.arrow_to);

    const general_right = relation.ends(rel(.none, .triangle, .dashed));
    try std.testing.expect(!general_right.left_is_from);
    try std.testing.expectEqual(.open, general_right.arrow_from);
    try std.testing.expectEqual(.dotted, general_right.kind);

    const whole_right = relation.ends(rel(.arrow, .diamond_hollow, .solid));
    try std.testing.expect(!whole_right.left_is_from);
    try std.testing.expectEqual(.diamond_hollow, whole_right.arrow_from);
    try std.testing.expectEqual(.filled, whole_right.arrow_to);

    const back_arrow = relation.ends(rel(.arrow, .none, .solid));
    try std.testing.expect(back_arrow.left_is_from);
    try std.testing.expectEqual(.filled, back_arrow.arrow_from);

    const two_way = relation.ends(rel(.diamond_filled, .diamond_filled, .solid));
    try std.testing.expect(two_way.left_is_from);
    try std.testing.expectEqual(.diamond_filled, two_way.arrow_to);

    const lollipop = relation.ends(rel(.none, .circle, .solid));
    try std.testing.expect(lollipop.left_is_from);
    try std.testing.expectEqual(.circle, lollipop.arrow_to);
}
