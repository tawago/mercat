const std = @import("std");
const lattice = @import("lattice.zig");
const prim = @import("prim");

const box = prim.box;
const OVERFLOW_MARKER = lattice.OVERFLOW_MARKER;

comptime {
    std.debug.assert(prim.codepointWidth(OVERFLOW_MARKER) == 1);
    for ([_]lattice.BorderRole{ .corner_nw, .corner_ne, .corner_se, .corner_sw }, 0..) |role, i| std.debug.assert(@intFromEnum(role) == i);
}

const Outline = struct {
    corners: [4]?u21 = @splat(null),
    west: ?u21 = null,
    east: ?u21 = null,
    lids: bool = false,
};

const rounded = [4]?u21{ box.rounded[0], box.rounded[1], box.rounded[2], box.rounded[3] };
const slashed = [4]?u21{ '╱', '╲', '╱', '╲' };

const outlines = std.EnumArray(lattice.Shape, Outline).init(.{
    .rect = .{},
    .subroutine = .{},
    .round = .{ .corners = rounded },
    .stadium = .{ .corners = rounded, .west = '(', .east = ')' },
    .cylinder = .{ .corners = rounded, .lids = true },
    .circle = .{ .corners = slashed },
    .asymmetric_right = .{ .corners = .{ null, '>', '>', null }, .east = '>' },
    .rhombus = .{ .corners = @splat('◇') },
    .hexagon = .{ .corners = slashed, .west = '<', .east = '>' },
    .parallelogram = .{ .corners = @splat('╱') },
    .trapezoid = .{ .corners = .{ '/', '\\', '\\', '/' } },
});

pub fn ink(cell: lattice.Cell) ?u21 {
    const n = cell.neighbours;
    const mask = n.toMask();
    return switch (cell.occupant) {
        .edge_segment => |seg| switch (seg.kind) {
            .solid => box.light[mask],
            .dotted => box.dotted[mask],
            .thick => box.thick[mask],
            .invisible => ' ',
        },
        .arrowhead => |a| switch (a.arrow) {
            .none => unreachable,
            .filled => box.filled_arrow[@intFromEnum(a.dir)],
            .open => box.open_arrow[@intFromEnum(a.dir)],
            .circle => '○',
            .cross => '\u{2715}',
            .diamond_filled => '◆',
            .diamond_hollow => '◇',
        },
        .node_border => |b| switch (cell.stroke_kind) {
            .dotted => box.light[mask],
            .thick => box.thick_border[mask],
            .solid, .invisible => blk: {
                const outline = outlines.get(cell.shape);
                const own: ?u21 = switch (b.role) {
                    .corner_nw, .corner_ne, .corner_se, .corner_sw => outline.corners[@intFromEnum(b.role)],
                    .edge_w => outline.west,
                    .edge_e => outline.east,
                    .edge_n => if (!outline.lids) null else if (n.s) '╤' else if (n.n) '╧' else '═',
                    .edge_s => if (!outline.lids) null else if (n.n) '╧' else if (n.s) '╤' else '═',
                    .rule => null,
                };
                break :blk own orelse box.light[mask];
            },
        },
        .cluster_border => if (cell.stroke_kind == .thick) box.thick_border[mask] else box.light[mask],
        .empty, .node_interior, .label_char, .label_cont => null,
    };
}

pub fn paint(allocator: std.mem.Allocator, lat: lattice.Lattice, max_width: u32) ![]u8 {
    const painted = try paintColoured(allocator, lat, max_width);
    allocator.free(painted.runs);
    return painted.text;
}

pub const Painted = struct {
    text: []u8,
    runs: []prim.ColourRun,
};

const CellBytes = struct { start: usize, end: usize, colour: u8 };

pub fn paintColoured(allocator: std.mem.Allocator, lat: lattice.Lattice, max_width: u32) !Painted {
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(allocator);
    var runs: std.ArrayList(prim.ColourRun) = .empty;
    defer runs.deinit(allocator);
    var row: std.ArrayList(u8) = .empty;
    defer row.deinit(allocator);
    var starts: std.ArrayList(CellBytes) = .empty;
    defer starts.deinit(allocator);

    var y: u32 = 0;
    while (lat.width != 0 and y < lat.height) : (y += 1) {
        row.clearRetainingCapacity();
        starts.clearRetainingCapacity();

        var col: u32 = 0;
        var cut_real_content = false;
        var last_glyph_start: usize = 0;
        var x: u32 = 0;
        while (x < lat.width) : (x += 1) {
            const cell = lat.atConst(x, y).*;
            const before = row.items.len;
            const w = try appendCell(allocator, &row, lat, cell);
            if (max_width != 0 and col + w > max_width) {
                row.items.len = before;
                cut_real_content = rowHasContentFrom(lat, y, x);
                break;
            }
            if (row.items.len != before) last_glyph_start = before;
            col += w;
            const inked = cell.occupant != .empty and cell.occupant != .node_interior and cell.occupant != .label_cont;
            if (cell.colour != 0 and inked) try starts.append(allocator, .{ .start = before, .end = row.items.len, .colour = cell.colour });
        }

        if (cut_real_content and col >= max_width) row.items.len = last_glyph_start;
        const glyph_end = row.items.len;
        if (cut_real_content) try appendCp(allocator, &row, OVERFLOW_MARKER);

        const trimmed = std.mem.trimEnd(u8, row.items, " ");
        const base = out.items.len;
        try out.appendSlice(allocator, trimmed);
        try out.append(allocator, '\n');
        const end = @min(glyph_end, trimmed.len);
        for (starts.items) |c| {
            if (c.start >= end) break;
            const rgb = lat.colourOf(c.colour) orelse continue;
            const at: u32 = @intCast(base + c.start);
            const len: u32 = @intCast(@min(end, c.end) - c.start);
            const last: ?*prim.ColourRun = if (runs.items.len != 0) &runs.items[runs.items.len - 1] else null;
            if (last != null and last.?.start + last.?.len == at and std.meta.eql(last.?.rgb, rgb)) {
                last.?.len += len;
            } else try runs.append(allocator, .{ .start = at, .len = len, .rgb = rgb });
        }
    }

    return .{ .text = try out.toOwnedSlice(allocator), .runs = try runs.toOwnedSlice(allocator) };
}

fn rowHasContentFrom(lat: lattice.Lattice, y: u32, from_x: u32) bool {
    var x: u32 = from_x;
    while (x < lat.width) : (x += 1) {
        const cell = lat.atConst(x, y).*;
        switch (cell.occupant) {
            .empty, .node_interior, .label_cont => {},
            .label_char => |cp| if (cp != ' ') return true,
            .edge_segment => |seg| if (seg.kind != .invisible) return true,
            .node_border => if (cell.stroke_kind != .invisible) return true,
            else => return true,
        }
    }
    return false;
}

fn appendCell(allocator: std.mem.Allocator, row: *std.ArrayList(u8), lat: lattice.Lattice, cell: lattice.Cell) !u32 {
    switch (cell.occupant) {
        .empty, .node_interior => try row.append(allocator, ' '),
        .label_cont => return 0,
        .label_char => |cp| {
            if (!lattice.isGlyphRef(cp)) {
                try appendCp(allocator, row, cp);
                return prim.codepointWidth(cp);
            }
            const glyph: lattice.Glyph = lat.glyphOf(cp) orelse .{ .bytes = "\u{FFFD}", .width = 1 };
            try row.appendSlice(allocator, glyph.bytes);
            return glyph.width;
        },
        .edge_segment, .arrowhead, .node_border, .cluster_border => try appendCp(allocator, row, ink(cell).?),
    }
    return 1;
}

fn appendCp(allocator: std.mem.Allocator, row: *std.ArrayList(u8), cp: u21) !void {
    var buf: [4]u8 = undefined;
    try row.appendSlice(allocator, buf[0..try std.unicode.utf8Encode(cp, &buf)]);
}

test {
    _ = @import("paint_test.zig");
}
