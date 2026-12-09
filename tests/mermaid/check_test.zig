//! The reader on small hand-drawn grids.

const std = @import("std");
const check = @import("check");

fn arrow(a: []const u8, b: []const u8) check.Relation {
    return .{ .a = .{ .label = a }, .end_a = .none, .b = .{ .label = b }, .end_b = .filled, .stroke = .solid };
}

fn judge(arena: *std.heap.ArenaAllocator, labels: []const []const u8, edges: []const check.Relation, text: []const u8) !check.Judgement {
    return check.judge(arena.allocator(), .{ .labels = labels, .edges = edges }, text);
}

const star =
    \\         ┌───┐
    \\         │ A │
    \\         └─┬─┘
    \\  ┌────────┼────────┐
    \\  │        │        │
    \\  ▼        ▼        ▼
    \\┌───┐    ┌───┐    ┌───┐
    \\│ B │    │ C │    │ D │
    \\└───┘    └───┘    └───┘
;

test "a fan-out rail reads back as its members" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const j = try judge(&arena, &.{ "A", "B", "C", "D" }, &.{ arrow("A", "B"), arrow("A", "C"), arrow("A", "D") }, star);
    try std.testing.expectEqual(check.Verdict.faithful, j.verdict);
}

test "a declared edge the ink does not draw is lost" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const j = try judge(&arena, &.{ "A", "B", "C", "D" }, &.{ arrow("A", "B"), arrow("A", "C"), arrow("A", "D"), arrow("B", "C") }, star);
    try std.testing.expectEqual(check.Verdict.lying, j.verdict);
    try std.testing.expectEqual(@as(usize, 1), j.lost.len);
}

test "a stroke joining another source's rail fabricates a relation" {
    const text =
        \\┌───┐    ┌───┐
        \\│ A │    │ D │
        \\└─┬─┘    └─┬─┘
        \\  │       ┌┘
        \\ ┌┴───────┤
        \\ │        │
        \\ ▼        ▼
        \\┌───┐   ┌───┐
        \\│ B │   │ C │
        \\└───┘   └───┘
    ;
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const j = try judge(&arena, &.{ "A", "D", "B", "C" }, &.{ arrow("A", "B"), arrow("A", "C"), arrow("D", "C") }, text);
    try std.testing.expectEqual(check.Verdict.lying, j.verdict);
    try std.testing.expectEqual(@as(usize, 1), j.fabricated.len);
    try std.testing.expectEqual(@as(usize, 0), j.lost.len);
}

test "a fan-in rail does not relate its sources to each other" {
    const text =
        \\┌───┐    ┌───┐
        \\│ B │    │ C │
        \\└─┬─┘    └─┬─┘
        \\  └────┬───┘
        \\       ▼
        \\     ┌───┐
        \\     │ A │
        \\     └───┘
    ;
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const j = try judge(&arena, &.{ "B", "C", "A" }, &.{ arrow("B", "A"), arrow("C", "A") }, text);
    try std.testing.expectEqual(check.Verdict.faithful, j.verdict);
}

test "a crossing is read straight through" {
    const text =
        \\    ┌───┐
        \\    │ A │
        \\    └─┬─┘
        \\┌───┐ │  ┌───┐
        \\│ C ├───►│ D │
        \\└───┘ │  └───┘
        \\      ▼
        \\    ┌───┐
        \\    │ B │
        \\    └───┘
    ;
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const j = try judge(&arena, &.{ "A", "B", "C", "D" }, &.{ arrow("A", "B"), arrow("C", "D") }, text);
    try std.testing.expectEqual(check.Verdict.faithful, j.verdict);
}

test "a clipped grid is not charged for what the clip hides" {
    const text =
        \\┌───┐
        \\│ A ├──────»
        \\└───┘
    ;
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const j = try judge(&arena, &.{ "A", "B" }, &.{arrow("A", "B")}, text);
    try std.testing.expect(j.clipped);
    try std.testing.expectEqual(check.Verdict.faithful, j.verdict);
}

test "a box naming no declared node makes the grid undecodable" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const j = try judge(&arena, &.{ "A", "B", "C", "E" }, &.{ arrow("A", "B"), arrow("A", "C"), arrow("A", "E") }, star);
    try std.testing.expectEqual(check.Verdict.undecodable, j.verdict);
    try std.testing.expectEqual(@as(usize, 1), j.unknown_boxes.len);
}

test "wrapped and broken labels name their node" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectEqualStrings(try check.key(a, "one<br/>two three"), try check.key(a, "one\ntwo\nthree"));
}

fn rel(a: []const u8, end_a: check.End, b: []const u8, end_b: check.End) check.Relation {
    return .{ .a = .{ .label = a }, .end_a = end_a, .b = .{ .label = b }, .end_b = end_b, .stroke = .solid };
}

test "a rhombus is read as a box by its four diamond corners" {
    const text =
        \\ ┌───┐
        \\ │ C │
        \\ └─┬─┘
        \\   │
        \\   ▼
        \\◇─────◇
        \\│ Yes │
        \\◇──┬──◇
        \\   │
        \\   ▼
        \\ ┌───┐
        \\ │ B │
        \\ └───┘
    ;
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const j = try judge(&arena, &.{ "C", "Yes", "B" }, &.{ arrow("C", "Yes"), arrow("Yes", "B") }, text);
    try std.testing.expectEqual(check.Verdict.faithful, j.verdict);
}

test "a rectangle with one diamond corner is not a box" {
    const text =
        \\◇──┐
        \\│ A│
        \\└──┘
    ;
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const j = try judge(&arena, &.{"A"}, &.{}, text);
    try std.testing.expectEqual(@as(usize, 1), j.missing_nodes.len);
}

const diamonds =
    \\┌───┐   ┌───┐
    \\│ A │   │ C │
    \\└───┘   └───┘
    \\  ◆       ◇
    \\  │       │
    \\┌───┐   ┌───┐
    \\│ B │   │ D │
    \\└───┘   └───┘
;

test "filled and hollow diamonds are read as the ends at their own box" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const j = try judge(&arena, &.{ "A", "C", "B", "D" }, &.{
        rel("A", .diamond_filled, "B", .none),
        rel("C", .diamond_hollow, "D", .none),
    }, diamonds);
    try std.testing.expectEqual(check.Verdict.faithful, j.verdict);
}

test "a diamond read at the other end or of the other fill is not the declared relation" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const j = try judge(&arena, &.{ "A", "C", "B", "D" }, &.{
        rel("A", .none, "B", .diamond_filled),
        rel("C", .diamond_filled, "D", .none),
    }, diamonds);
    try std.testing.expectEqual(check.Verdict.lying, j.verdict);
    try std.testing.expectEqual(@as(usize, 2), j.lost.len);
}

test "a box with separators reads as one box naming its whole text" {
    const text =
        \\┌────────────┐
        \\│   Animal   │
        \\├────────────┤
        \\│ +age: Int  │
        \\├────────────┤
        \\│ +eat() Bool│
        \\└──────┬─────┘
        \\       │
        \\       ▼
        \\    ┌─────┐
        \\    │ Dog │
        \\    └─────┘
    ;
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const j = try judge(&arena, &.{ "Animal\n+age: Int\n+eat() Bool", "Dog" }, &.{arrow("Animal\n+age: Int\n+eat() Bool", "Dog")}, text);
    try std.testing.expectEqual(check.Verdict.faithful, j.verdict);
}

test "a row of rule ink that does not meet both walls is still ink inside the box" {
    const text =
        \\┌────────────┐
        \\│   Animal   │
        \\│ ─────────  │
        \\│ +age: Int  │
        \\└──────┬─────┘
        \\       │
        \\       ▼
        \\    ┌─────┐
        \\    │ Dog │
        \\    └─────┘
    ;
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const j = try judge(&arena, &.{ "Animal\n+age: Int", "Dog" }, &.{arrow("Animal\n+age: Int", "Dog")}, text);
    try std.testing.expect(j.verdict != check.Verdict.faithful);
}
