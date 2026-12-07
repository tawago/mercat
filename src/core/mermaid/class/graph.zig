//! Diagram → SemGraph: one box per class, its compartments as label lines, one edge per
//! relation with its multiplicities as end labels, then one rounded box per note joined to its
//! class by a dashed undecorated anchor;
//! relations of one kind share ink; each namespace that holds anything is a cluster titled by its name.

const std = @import("std");
const flowchart = @import("../flowchart/entry.zig");
const prim = @import("prim");
const model = @import("model.zig");
const relation = @import("relation.zig");

const sg = flowchart.sem_graph;

/// Both classes sit in the same innermost namespace, or in none.
fn sameNamespace(d: *const model.Diagram, x: usize, y: usize) bool {
    return std.meta.eql(d.classes.items[x].namespace, d.classes.items[y].namespace);
}

/// The namespace a node sits in: a class's own, an attached note's class's, else where the note is written.
fn namespaceOf(d: *const model.Diagram, node: usize) ?usize {
    if (node < d.classes.items.len) return d.classes.items[node].namespace;
    const note = d.notes.items[node - d.classes.items.len];
    if (anchorOf(d, note)) |c| return d.classes.items[c].namespace;
    return note.namespace;
}

/// The cluster each namespace draws as, by namespace index; null for a namespace that holds
/// no class and no note, at any depth.
pub fn drawnNamespaces(arena: std.mem.Allocator, d: *const model.Diagram) ![]const ?sg.ClusterId {
    const held = try arena.alloc(bool, d.namespaces.items.len);
    @memset(held, false);
    for (0..d.classes.items.len + d.notes.items.len) |node| {
        var at = namespaceOf(d, node);
        while (at) |i| : (at = d.namespaces.items[i].parent) held[i] = true;
    }
    const ids = try arena.alloc(?sg.ClusterId, held.len);
    var next: sg.ClusterId = 0;
    for (held, ids) |h, *id| {
        id.* = if (h) next else null;
        next += @intFromBool(h);
    }
    return ids;
}

fn clusters(arena: std.mem.Allocator, d: *const model.Diagram, nodes: []sg.Node) ![]const sg.Cluster {
    const ids = try drawnNamespaces(arena, d);
    for (nodes, 0..) |*n, i| n.cluster = if (namespaceOf(d, i)) |ns| ids[ns] else null;
    var out: std.ArrayList(sg.Cluster) = .empty;
    for (d.namespaces.items, ids) |ns, id| {
        const cid = id orelse continue;
        var members: std.ArrayList(sg.NodeId) = .empty;
        for (nodes) |n| if (n.cluster == cid) try members.append(arena, n.id);
        var subs: std.ArrayList(sg.ClusterId) = .empty;
        for (d.namespaces.items, ids) |inner, inner_id| {
            if (inner_id != null and inner.parent != null and ids[inner.parent.?] == cid) try subs.append(arena, inner_id.?);
        }
        try out.append(arena, .{
            .id = cid,
            .raw_id = try std.fmt.allocPrint(arena, "`ns{s}`", .{ns.name}),
            .label = ns.name,
            .parent = if (ns.parent) |p| ids[p] else null,
            .members = members.items,
            .sub_clusters = subs.items,
        });
    }
    return out.items;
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
    nameInOrder(d, nodes);
    const edges = try arena.alloc(sg.Edge, d.relations.items.len + anchors);
    const end_labels = try arena.alloc(prim.EndLabels, edges.len);
    @memset(end_labels, .{ null, null });
    const end_side = try arena.alloc(bool, edges.len);
    for (end_side, 0..) |*side, i| side.* = i < d.relations.items.len;
    var any_end = false;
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
            .fusion_closed = true,
            .earlier = if (ends.left_is_from) left else right,
        };
        if (r.left_multiplicity) |m| end_labels[i][0] = .{ .node = left, .text = m, .at_source = ends.left_is_from };
        if (r.right_multiplicity) |m| end_labels[i][1] = .{ .node = right, .text = m, .at_source = !ends.left_is_from };
        any_end = any_end or r.left_multiplicity != null or r.right_multiplicity != null;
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
            .fusion_closed = true,
        };
        next += 1;
    }
    return .{
        .direction = d.direction orelse .TD,
        .nodes = nodes,
        .edges = edges,
        .clusters = try clusters(arena, d, nodes),
        .classes = &.{},
        .skipped_lines = d.skipped,
        .end_labels = if (any_end) end_labels else &.{},
        .end_side = end_side,
        .sharing_by_place = false,
        .plain_base = true,
        .plain_member_base = true,
        .one_rail_line = true,
        .related_divergent_apart = true,
        .degradation = .{ .walk = .in_order, .unshare_strays = true, .omit_cluster_boundaries = true },
        .arena = null,
    };
}

/// Each node's place in the order the source first names classes and notes: a note comes after
/// the classes named before it is written, and notes keep their own order.
fn nameInOrder(d: *const model.Diagram, nodes: []sg.Node) void {
    const classes = d.classes.items.len;
    const notes = d.notes.items;
    for (nodes[0..classes], 0..) |*n, i| {
        var before: usize = i;
        for (notes) |note| before += @intFromBool(writtenAfter(note, classes) <= i);
        n.named = @intCast(before);
    }
    for (notes, nodes[classes..], 0..) |note, *n, k| n.named = @intCast(writtenAfter(note, classes) + k);
}

fn writtenAfter(note: model.Note, classes: usize) usize {
    return @min(note.after_classes orelse classes, classes);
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
