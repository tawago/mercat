//! Diagram → SemGraph: one box per class, its compartments as label lines, one edge per
//! relation, then one rounded box per note joined to its class by a dashed undecorated anchor;
//! relations of one kind share ink.

const std = @import("std");
const flowchart = @import("../flowchart/entry.zig");
const model = @import("model.zig");
const relation = @import("relation.zig");

const sg = flowchart.sem_graph;

/// Both classes sit in the same innermost namespace, or in none.
fn sameNamespace(d: *const model.Diagram, x: usize, y: usize) bool {
    const a = d.classes.items[x].namespace;
    const b = d.classes.items[y].namespace;
    if (a == null or b == null) return a == null and b == null;
    return std.mem.eql(u8, a.?, b.?);
}

pub fn build(arena: std.mem.Allocator, d: *const model.Diagram) !sg.SemGraph {
    const nodes = try arena.alloc(sg.Node, d.classes.items.len + d.notes.items.len);
    for (d.classes.items, nodes[0..d.classes.items.len], 0..) |c, *n, i| {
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
    var anchors: usize = 0;
    for (d.notes.items, nodes[d.classes.items.len..], 0..) |note, *n, k| {
        if (anchorOf(d, note) != null) anchors += 1;
        n.* = .{
            .id = @intCast(d.classes.items.len + k),
            .raw_id = try std.fmt.allocPrint(arena, "`note{d}`", .{k}),
            .label = try flowchart.labelBreaks(arena, note.text),
            .shape = .round,
            .classes = &.{},
            .cluster = null,
            .head_breaks = .at_spaces,
        };
    }
    const edges = try arena.alloc(sg.Edge, d.relations.items.len + anchors);
    for (d.relations.items, edges[0..d.relations.items.len], 0..) |r, *e, i| {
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
            .share_key = if (sameNamespace(d, left, right)) relation.shareKey(r) else null,
        };
    }
    var next = d.relations.items.len;
    for (d.notes.items, 0..) |note, k| {
        const class = anchorOf(d, note) orelse continue;
        edges[next] = .{
            .id = @intCast(next),
            .from = @intCast(class),
            .to = @intCast(d.classes.items.len + k),
            .kind = .dotted,
            .arrow_from = .none,
            .arrow_to = .none,
            .label = null,
            .share_key = null,
        };
        next += 1;
    }
    return .{
        .direction = d.direction orelse .TD,
        .nodes = nodes,
        .edges = edges,
        .clusters = &.{},
        .classes = &.{},
        .ink_sharing = .keyed,
        .degradation = .in_order,
        .arena = null,
    };
}

/// The class a note is attached to; null for a diagram note or a target that is not a class.
pub fn anchorOf(d: *const model.Diagram, note: model.Note) ?usize {
    return d.find(note.target orelse return null);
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
