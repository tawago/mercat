//! Diagram → SemGraph: one box per class, its compartments as label lines, one edge per
//! relation, drawn unshared.

const std = @import("std");
const flowchart = @import("../flowchart/entry.zig");
const model = @import("model.zig");
const relation = @import("relation.zig");

const sg = flowchart.sem_graph;

pub fn build(arena: std.mem.Allocator, d: *const model.Diagram) !sg.SemGraph {
    const nodes = try arena.alloc(sg.Node, d.classes.items.len);
    for (d.classes.items, nodes, 0..) |c, *n, i| {
        const box = try compartments(arena, c);
        n.* = .{
            .id = @intCast(i),
            .raw_id = c.id,
            .label = box.label,
            .shape = .rect,
            .classes = &.{},
            .cluster = null,
            .compartment_starts = box.starts,
            .head_breaks = .at_spaces,
        };
    }
    const edges = try arena.alloc(sg.Edge, d.relations.items.len);
    for (d.relations.items, edges, 0..) |r, *e, i| {
        const ends = relation.ends(r);
        const left: sg.NodeId = @intCast(d.find(r.left).?);
        const right: sg.NodeId = @intCast(d.find(r.right).?);
        e.* = .{
            .id = @intCast(i),
            .from = if (ends.left_is_from) left else right,
            .to = if (ends.left_is_from) right else left,
            .kind = ends.kind,
            .arrow_from = ends.arrow_from,
            .arrow_to = ends.arrow_to,
            .label = r.label,
        };
    }
    return .{
        .direction = d.direction orelse .TD,
        .nodes = nodes,
        .edges = edges,
        .clusters = &.{},
        .classes = &.{},
        .ink_sharing = .none,
        .degradation = .in_order,
        .arena = null,
    };
}

const Box = struct { label: []const u8, starts: []const u32 };

/// The name compartment (stereotypes, then the name), then the attributes, then the operations;
/// a class with any feature shows both feature compartments, an empty one as one blank line.
pub fn compartments(arena: std.mem.Allocator, c: model.Class) !Box {
    var text: std.ArrayList(u8) = .empty;
    var starts: std.ArrayList(u32) = .empty;
    var lines: u32 = 0;
    for (c.stereotypes.items) |s| try appendLine(arena, &text, &lines, s);
    try appendLine(arena, &text, &lines, c.name);
    if (c.attributes.items.len + c.operations.items.len == 0) return .{ .label = text.items, .starts = &.{} };
    for ([_][]const []const u8{ c.attributes.items, c.operations.items }) |part| {
        try starts.append(arena, lines);
        if (part.len == 0) try appendLine(arena, &text, &lines, "");
        for (part) |f| try appendLine(arena, &text, &lines, f);
    }
    return .{ .label = text.items, .starts = starts.items };
}

fn appendLine(arena: std.mem.Allocator, text: *std.ArrayList(u8), lines: *u32, line: []const u8) !void {
    if (lines.* != 0) try text.append(arena, '\n');
    try text.appendSlice(arena, line);
    lines.* += 1;
}
