const std = @import("std");
const prim = @import("prim");
const parse = @import("parse.zig");
const sg = @import("../engine/sem_graph.zig");
const generics = @import("../class/parse.zig").generics;

const Diagram = parse.Diagram;

fn mark(c: parse.Cardinality, left: bool) []const u8 {
    return switch (c) {
        .only_one => "||",
        .zero_or_one => if (left) "|o" else "o|",
        .one_or_more => if (left) "}|" else "|{",
        .zero_or_more => if (left) "}o" else "o{",
        .parent => "u",
    };
}

fn rows(arena: std.mem.Allocator, lines: *std.ArrayList([]const u8), attributes: []const parse.Attribute) !void {
    var widths: [4]u32 = @splat(0);
    const cells = try arena.alloc([4][]const u8, attributes.len);
    for (attributes, cells) |a, *c| c.* = .{ try generics(arena, a.type, false), a.name, a.keys, a.comment };
    for (cells) |c| for (&widths, c) |*w, text| {
        w.* = @max(w.*, prim.displayWidth(text));
    };
    for (cells) |c| {
        var line: std.ArrayList(u8) = .empty;
        for (widths, c) |w, text| {
            if (w == 0) continue;
            if (line.items.len != 0) try line.append(arena, ' ');
            try line.appendSlice(arena, text);
            try line.appendNTimes(arena, ' ', w - prim.displayWidth(text));
        }
        try lines.append(arena, std.mem.trimEnd(u8, line.items, " "));
    }
}

/// Each group's cluster id, or null for a group that holds no entity at any depth.
pub fn drawnGroups(arena: std.mem.Allocator, d: *const Diagram) ![]const ?sg.ClusterId {
    const ids = try arena.alloc(?sg.ClusterId, d.groups.items.len);
    @memset(ids, null);
    for (d.entities.items) |e| {
        var at = e.group;
        while (at) |g| : (at = d.groups.items[g].parent) ids[g] = 0;
    }
    var next: sg.ClusterId = 0;
    for (ids) |*id| if (id.* != null) {
        id.* = next;
        next += 1;
    };
    return ids;
}

fn clusters(arena: std.mem.Allocator, d: *const Diagram, nodes: []sg.Node) ![]const sg.Cluster {
    const ids = try drawnGroups(arena, d);
    for (nodes, d.entities.items) |*n, e| n.cluster = if (e.group) |g| ids[g] else null;
    var out: std.ArrayList(sg.Cluster) = .empty;
    for (d.groups.items, ids) |group, id| {
        const cid = id orelse continue;
        var members: std.ArrayList(sg.NodeId) = .empty;
        for (nodes) |n| if (n.cluster == cid) try members.append(arena, n.id);
        var subs: std.ArrayList(sg.ClusterId) = .empty;
        for (d.groups.items, ids) |inner, inner_id| {
            if (inner_id != null and inner.parent != null and ids[inner.parent.?] == cid) try subs.append(arena, inner_id.?);
        }
        try out.append(arena, .{
            .id = cid,
            .raw_id = try std.fmt.allocPrint(arena, "`group{d}`", .{cid}),
            .label = group.title,
            .parent = if (group.parent) |p| ids[p] else null,
            .members = members.items,
            .sub_clusters = subs.items,
            .direction = group.direction,
        });
    }
    return out.items;
}

pub fn build(arena: std.mem.Allocator, d: *const Diagram) !sg.SemGraph {
    const nodes = try arena.alloc(sg.Node, d.entities.items.len);
    for (d.entities.items, nodes, 0..) |e, *n, i| {
        var lines: std.ArrayList([]const u8) = .empty;
        var heading = std.mem.splitScalar(u8, try prim.labelBreaks(arena, e.alias orelse e.id), prim.LINE_BREAK);
        while (heading.next()) |line| try lines.append(arena, line);
        const starts: []const u32 = if (e.attributes.items.len == 0) &.{} else try arena.dupe(u32, &.{@intCast(lines.items.len)});
        try rows(arena, &lines, e.attributes.items);
        n.* = .{
            .id = @intCast(i),
            .raw_id = e.id,
            .label = try std.mem.join(arena, "\n", lines.items),
            .shape = .rect,
            .classes = &.{},
            .cluster = null,
            .compartment_starts = starts,
            .head_breaks = .at_spaces,
            .named = @intCast(i),
        };
    }
    const mirrored = d.direction == .RL;
    const edges = try arena.alloc(sg.Edge, d.relations.items.len);
    const end_labels = try arena.alloc(prim.EndLabels, edges.len);
    const end_side = try arena.alloc(bool, edges.len);
    @memset(end_side, true);
    for (d.relations.items, edges, end_labels, 0..) |r, *e, *ends, i| {
        const from: sg.NodeId = @intCast(d.find(r.ends[0]).?);
        const to: sg.NodeId = @intCast(d.find(r.ends[1]).?);
        e.* = .{
            .id = @intCast(i),
            .from = from,
            .to = to,
            .kind = r.line,
            .arrow_from = .none,
            .arrow_to = .none,
            .label = if (r.label) |l| try prim.labelBreaks(arena, l) else null,
            .share_key = null,
            .fusion_closed = true,
            .earlier = from,
        };
        ends.* = .{
            .{ .node = from, .text = mark(r.marks[0], !mirrored), .at_source = true },
            .{ .node = to, .text = mark(r.marks[1], mirrored), .at_source = false },
        };
    }
    return .{
        .direction = d.direction orelse .LR,
        .direction_declared = d.direction != null,
        .nodes = nodes,
        .edges = edges,
        .clusters = try clusters(arena, d, nodes),
        .classes = &.{},
        .skipped_lines = @intCast(d.unread.items.len),
        .end_labels = end_labels,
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
