const std = @import("std");
const prim = @import("prim");
const parse = @import("parse.zig");
const sg = @import("../engine/sem_graph.zig");

const Diagram = parse.Diagram;

fn namespaceOf(d: *const Diagram, node: usize) ?usize {
    if (node < d.classes.items.len) return d.classes.items[node].namespace;
    const note = d.notes.items[node - d.classes.items.len];
    if (anchorOf(d, note)) |c| return d.classes.items[c].namespace;
    return note.namespace;
}

pub fn drawnNamespaces(arena: std.mem.Allocator, d: *const Diagram) ![]const ?sg.ClusterId {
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

fn clusters(arena: std.mem.Allocator, d: *const Diagram, nodes: []sg.Node) ![]const sg.Cluster {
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

pub fn build(arena: std.mem.Allocator, d: *const Diagram) !sg.SemGraph {
    const classes = d.classes.items;
    const notes = d.notes.items;
    const relations = d.relations.items;
    const nodes = try arena.alloc(sg.Node, classes.len + notes.len);
    for (classes, nodes[0..classes.len], 0..) |c, *n, i| {
        var lines: std.ArrayList([]const u8) = .empty;
        try lines.appendSlice(arena, c.stereotypes.items);
        try lines.append(arena, c.name);
        var starts: []u32 = &.{};
        if (c.attributes.items.len + c.operations.items.len != 0) {
            starts = try arena.alloc(u32, 2);
            for ([_][]const []const u8{ c.attributes.items, c.operations.items }, starts) |part, *start| {
                start.* = @intCast(lines.items.len);
                try lines.appendSlice(arena, if (part.len == 0) &.{""} else part);
            }
        }
        var named = i;
        for (notes) |note| named += @intFromBool(note.after_classes <= i);
        n.* = .{
            .id = @intCast(i),
            .raw_id = c.id,
            .label = try std.mem.join(arena, "\n", lines.items),
            .shape = .rect,
            .classes = &.{},
            .cluster = null,
            .compartment_starts = starts,
            .head_breaks = .at_spaces,
            .named = @intCast(named),
        };
    }
    var anchors: usize = 0;
    for (notes, nodes[classes.len..], 0..) |note, *n, k| {
        anchors += @intFromBool(anchorOf(d, note) != null);
        n.* = .{
            .id = @intCast(classes.len + k),
            .raw_id = try std.fmt.allocPrint(arena, "`note{d}`", .{k}),
            .label = try prim.labelBreaks(arena, note.text),
            .shape = .round,
            .classes = &.{},
            .cluster = null,
            .head_breaks = .at_spaces,
            .named = @intCast(note.after_classes + k),
        };
    }
    const edges = try arena.alloc(sg.Edge, relations.len + anchors);
    const end_labels = try arena.alloc(prim.EndLabels, edges.len);
    @memset(end_labels, .{ null, null });
    const end_side = try arena.alloc(bool, edges.len);
    for (end_side, 0..) |*side, i| side.* = i < relations.len;
    var any_end = false;
    for (relations, edges[0..relations.len], 0..) |r, *e, i| {
        const left: sg.NodeId = @intCast(d.find(r.left).?);
        const right: sg.NodeId = @intCast(d.find(r.right).?);
        const forward = r.leftIsFrom();
        e.* = .{
            .id = @intCast(i),
            .from = if (forward) left else right,
            .to = if (forward) right else left,
            .kind = r.line,
            .arrow_from = if (forward) r.left_mark else r.right_mark,
            .arrow_to = if (forward) r.right_mark else r.left_mark,
            .label = r.label,
            .share_key = if (std.meta.eql(classes[left].namespace, classes[right].namespace)) r.shareKey() else null,
            .fusion_closed = true,
            .earlier = if (forward) left else right,
        };
        if (r.left_multiplicity) |m| end_labels[i][0] = .{ .node = left, .text = m, .at_source = forward };
        if (r.right_multiplicity) |m| end_labels[i][1] = .{ .node = right, .text = m, .at_source = !forward };
        any_end = any_end or r.left_multiplicity != null or r.right_multiplicity != null;
    }
    var next = relations.len;
    for (notes, 0..) |note, k| {
        const class = anchorOf(d, note) orelse continue;
        edges[next] = .{
            .id = @intCast(next),
            .from = @intCast(class),
            .to = @intCast(classes.len + k),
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

pub fn anchorOf(d: *const Diagram, note: parse.Note) ?usize {
    return d.find(note.target orelse return null);
}
