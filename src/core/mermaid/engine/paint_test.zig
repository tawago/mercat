const std = @import("std");
const kit = @import("../kit_test.zig");
const prim = @import("prim");
const lattice = @import("lattice.zig");
const painter = @import("paint.zig");

const testing = std.testing;
const Cell = lattice.Cell;

fn border(role: lattice.BorderRole) lattice.Occupant {
    return .{ .node_border = .{ .node = 0, .role = role } };
}

fn inkOf(occupant: lattice.Occupant, comptime arms: []const u8, stroke: lattice.EdgeKind, shape: lattice.Shape) ?u21 {
    return painter.ink(.{ .occupant = occupant, .neighbours = kit.arms(arms), .stroke_kind = stroke, .shape = shape });
}

test "every ink glyph is one column wide and none is a tofu cross; an invisible stroke is a blank" {
    defer @import("../kit_test.zig").reset();
    var occupants: std.ArrayList(lattice.Occupant) = .empty;
    for (std.enums.values(lattice.EdgeKind)) |kind| try occupants.append(kit.arena(), .{ .edge_segment = .{ .edge = 0, .kind = kind } });
    for (std.enums.values(lattice.ArrowKind)) |arrow| for (std.enums.values(lattice.Dir4)) |dir| {
        if (arrow != .none) try occupants.append(kit.arena(), .{ .arrowhead = .{ .dir = dir, .edge = 0, .arrow = arrow } });
    };
    for (std.enums.values(lattice.BorderRole)) |role| {
        try occupants.append(kit.arena(), border(role));
        try occupants.append(kit.arena(), .{ .cluster_border = .{ .cluster = 0, .role = role } });
    }
    for (occupants.items) |occupant| for (std.enums.values(lattice.Shape)) |shape| for (std.enums.values(lattice.EdgeKind)) |stroke| for (0..16) |mask| {
        const g = painter.ink(.{ .occupant = occupant, .neighbours = lattice.Neighbours.fromMask(@intCast(mask)), .stroke_kind = stroke, .shape = shape }).?;
        try testing.expectEqual(@as(u32, 1), prim.codepointWidth(g));
        try testing.expect(g != 0x2716 and g != 0x2A2F);
        if (occupant == .edge_segment and occupant.edge_segment.kind == .invisible) try testing.expectEqual(@as(u21, ' '), g);
        if (occupant == .arrowhead and occupant.arrowhead.arrow == .diamond_filled) try testing.expectEqual(@as(u21, '◆'), g);
        if (occupant == .arrowhead and occupant.arrowhead.arrow == .diamond_hollow) try testing.expectEqual(@as(u21, '◇'), g);
    };
}

test "a thick or dotted border stroke replaces the shape glyph, an invisible one keeps it; cluster boundaries and segments follow their own kind; a rule meets the outline with tees" {
    defer @import("../kit_test.zig").reset();
    const boundary: lattice.Occupant = .{ .cluster_border = .{ .cluster = 0, .role = .edge_n } };
    try testing.expectEqual(@as(?u21, '┌'), inkOf(border(.corner_nw), "es", .thick, .round));
    try testing.expectEqual(@as(?u21, '┌'), inkOf(border(.corner_nw), "es", .dotted, .rhombus));
    try testing.expectEqual(@as(?u21, '┬'), inkOf(border(.edge_n), "esw", .dotted, .cylinder));
    try testing.expectEqual(@as(?u21, '╥'), inkOf(border(.edge_s), "esw", .thick, .rect));
    try testing.expectEqual(@as(?u21, '╨'), inkOf(border(.edge_n), "new", .thick, .rect));
    try testing.expectEqual(@as(?u21, '╞'), inkOf(border(.edge_w), "e", .thick, .rect));
    try testing.expectEqual(@as(?u21, '│'), inkOf(border(.edge_w), "ns", .dotted, .round));
    try testing.expectEqual(@as(?u21, '╭'), inkOf(border(.corner_nw), "es", .invisible, .round));
    for ([_]lattice.EdgeKind{ .solid, .dotted, .invisible }) |stroke| try testing.expectEqual(@as(?u21, '┬'), inkOf(boundary, "esw", stroke, .circle));
    try testing.expectEqual(@as(?u21, '╥'), inkOf(boundary, "esw", .thick, .circle));
    try testing.expectEqual(@as(?u21, '│'), inkOf(.{ .edge_segment = .{ .edge = 0, .kind = .solid } }, "ns", .thick, .rect));
    try testing.expectEqual(@as(?u21, '─'), inkOf(border(.rule), "ew", .solid, .rect));
    try testing.expectEqual(@as(?u21, '├'), inkOf(border(.edge_w), "nes", .solid, .rect));
    try testing.expectEqual(@as(?u21, '┤'), inkOf(border(.edge_e), "nsw", .solid, .rect));
}

test "shape outlines: their corners, their side caps, and a cylinder's double lid that tees where an arm meets it" {
    defer @import("../kit_test.zig").reset();
    const cases = [_]struct { shape: lattice.Shape, corners: [4]u21, west: u21 = '│', east: u21 = '│' }{
        .{ .shape = .round, .corners = .{ '╭', '╮', '╯', '╰' } },
        .{ .shape = .stadium, .corners = .{ '╭', '╮', '╯', '╰' }, .west = '(', .east = ')' },
        .{ .shape = .cylinder, .corners = .{ '╭', '╮', '╯', '╰' } },
        .{ .shape = .circle, .corners = .{ '╱', '╲', '╱', '╲' } },
        .{ .shape = .hexagon, .corners = .{ '╱', '╲', '╱', '╲' }, .west = '<', .east = '>' },
        .{ .shape = .rhombus, .corners = .{ '◇', '◇', '◇', '◇' } },
        .{ .shape = .parallelogram, .corners = .{ '╱', '╱', '╱', '╱' } },
        .{ .shape = .trapezoid, .corners = .{ '/', '\\', '\\', '/' } },
        .{ .shape = .asymmetric_right, .corners = .{ '┌', '>', '>', '└' }, .east = '>' },
    };
    for (cases) |c| {
        inline for (.{ lattice.BorderRole.corner_nw, .corner_ne, .corner_se, .corner_sw }, .{ "es", "sw", "nw", "ne" }, 0..) |role, arms, i| {
            try testing.expectEqual(@as(?u21, c.corners[i]), inkOf(border(role), arms, .solid, c.shape));
        }
        try testing.expectEqual(@as(?u21, c.west), inkOf(border(.edge_w), "ns", .solid, c.shape));
        try testing.expectEqual(@as(?u21, c.east), inkOf(border(.edge_e), "ns", .solid, c.shape));
    }
    inline for (.{ "ew", "esw", "new", "nesw" }, .{ '═', '╤', '╧', '╤' }, .{ '═', '╤', '╧', '╧' }) |arms, lid, base| {
        try testing.expectEqual(@as(?u21, lid), inkOf(border(.edge_n), arms, .solid, .cylinder));
        try testing.expectEqual(@as(?u21, base), inkOf(border(.edge_s), arms, .solid, .cylinder));
    }
}

fn label(cp: u21, colour: u8) Cell {
    return .{ .occupant = .{ .label_char = cp }, .neighbours = .{}, .colour = colour };
}

fn L(cp: u21) Cell {
    return label(cp, 0);
}

test "paint: a node's border, clipping, the overflow marker and grapheme cells" {
    defer @import("../kit_test.zig").reset();
    const lat = try kit.makeLattice(kit.arena(), 3, 3);
    @memcpy(lat.cells, &[9]Cell{
        kit.wall(7, .corner_nw, "es"), kit.wall(7, .edge_n, "ew"),                             kit.wall(7, .corner_ne, "sw"),
        kit.wall(7, .edge_w, "ns"),    .{ .occupant = .{ .node_interior = 7 }, .neighbours = .{} }, kit.wall(7, .edge_e, "ns"),
        kit.wall(7, .corner_sw, "ne"), kit.wall(7, .edge_s, "ew"),                             kit.wall(7, .corner_se, "nw"),
    });
    try testing.expectEqualStrings("┌─┐\n│ │\n└─┘\n", try painter.paint(kit.arena(), lat, 1000));

    const E = Cell.empty;
    const C: Cell = .{ .occupant = .label_cont, .neighbours = .{} };
    const ref = lattice.glyphRef;
    const family = "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}";
    const table = [_]lattice.Glyph{ .{ .bytes = "e\u{0301}", .width = 1 }, .{ .bytes = family, .width = 2 } };
    const Row = struct { cells: []const Cell, h: u32 = 1, max: u32, want: []const u8 };
    const rows = [_]Row{
        .{ .cells = &.{}, .h = 0, .max = 1000, .want = "" },
        .{ .cells = &.{ E, E, E, E, E, E }, .h = 2, .max = 1000, .want = "\n\n" },
        .{ .cells = &.{ L('A'), L('B'), E, E, E }, .max = 2, .want = "AB\n" },
        .{ .cells = &.{ L('A'), L('B'), L('C'), E, E }, .max = 2, .want = "A\u{00BB}\n" },
        .{ .cells = &.{ L('A'), L('B'), L('C'), L('D') }, .max = 3, .want = "AB\u{00BB}\n" },
        .{ .cells = &.{ L('A'), L('\u{4E2D}'), L('\u{4E2D}') }, .max = 4, .want = "A\u{4E2D}\u{00BB}\n" },
        .{ .cells = &.{ L('\u{65E5}'), C, L('x') }, .max = 0, .want = "\u{65E5}x\n" },
        .{ .cells = &.{ L('A'), L('B'), L('\u{65E5}'), C }, .max = 3, .want = "AB\u{00BB}\n" },
        .{ .cells = &.{ L('c'), L(ref(0)), L(ref(1)), C, L('x') }, .max = 0, .want = "ce\u{0301}" ++ family ++ "x\n" },
        .{ .cells = &.{ L('c'), L(ref(0)), L(ref(1)), C, L('x') }, .max = 4, .want = "ce\u{0301}\u{00BB}\n" },
        .{ .cells = &.{ L('A'), L('B'), L(ref(0)), L('D') }, .max = 3, .want = "AB\u{00BB}\n" },
        .{ .cells = &.{ L(ref(7)), L('x') }, .max = 0, .want = "\u{FFFD}x\n" },
        .{ .cells = &.{ L('\u{65E5}'), C, C }, .max = 2, .want = "\u{65E5}\n" },
    };
    for (rows) |r| {
        var buf: [8]Cell = undefined;
        @memcpy(buf[0..r.cells.len], r.cells);
        const w: u32 = if (r.h == 0) 0 else @intCast(r.cells.len / r.h);
        try testing.expectEqualStrings(r.want, try painter.paint(kit.arena(), .{ .width = w, .height = r.h, .cells = buf[0..r.cells.len], .glyphs = &table }, r.max));
    }
}

const red: prim.Rgb = .{ .r = 0xff, .g = 0, .b = 0 };
const blue: prim.Rgb = .{ .r = 0, .g = 0, .b = 0xff };

fn run(colour: u8) Cell {
    var cell = kit.seg(0, "ew", .{});
    cell.colour = colour;
    return cell;
}

test "coloured paint returns the plain text and byte runs over multibyte glyphs; a blank wears none, the clip cuts the runs and its marker wears none, later rows carry absolute offsets, and no palette means no runs" {
    defer @import("../kit_test.zig").reset();
    const space: Cell = .{ .occupant = .{ .node_interior = 0 }, .neighbours = .{}, .colour = 1 };
    const Row = struct { cells: []const Cell, w: u32, max: u32 = 0, palette: []const prim.Rgb = &.{ red, blue }, text: []const u8, runs: []const prim.ColourRun };
    const rows = [_]Row{
        .{ .cells = &.{ run(1), run(1), space, label('x', 2), run(0), run(2), label(' ', 1), Cell.empty }, .w = 8, .text = "── x──\n", .runs = &.{ .{ .start = 0, .len = 6, .rgb = red }, .{ .start = 7, .len = 1, .rgb = blue }, .{ .start = 11, .len = 3, .rgb = blue } } },
        .{ .cells = &.{ run(1), run(1), run(1), run(1) }, .w = 4, .max = 2, .text = "─»\n", .runs = &.{.{ .start = 0, .len = 3, .rgb = red }} },
        .{ .cells = &.{run(1)}, .w = 1, .palette = &.{}, .text = "─\n", .runs = &.{} },
        .{ .cells = &.{ run(0), Cell.empty, run(1), Cell.empty }, .w = 2, .text = "─\n─\n", .runs = &.{.{ .start = 4, .len = 3, .rgb = red }} },
    };
    for (rows) |r| {
        var buf: [8]Cell = undefined;
        @memcpy(buf[0..r.cells.len], r.cells);
        const lat: lattice.Lattice = .{ .width = r.w, .height = @intCast(r.cells.len / r.w), .cells = buf[0..r.cells.len], .palette = r.palette };
        const got = try painter.paintColoured(kit.arena(), lat, r.max);
        try testing.expectEqualStrings(r.text, got.text);
        try testing.expectEqualStrings(got.text, try painter.paint(kit.arena(), lat, r.max));
        try testing.expectEqualDeep(r.runs, @as([]const prim.ColourRun, got.runs));
    }
}
