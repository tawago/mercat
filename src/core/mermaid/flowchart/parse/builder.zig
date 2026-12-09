const std = @import("std");
const prim = @import("prim");
const sg = @import("../../engine/sem_graph.zig");
const token = @import("token.zig");

const NodeId = sg.NodeId;
const ClusterId = sg.ClusterId;
const Rgb = prim.Rgb;

pub const Role = enum { source, target };

const ClusterRec = struct {
    raw_id: []const u8,
    label: []const u8,
    parent: ?ClusterId,
    direction: ?sg.Direction = null,
    depth: u32,
    end: ?ClusterId = null,
    members: std.ArrayList(NodeId) = .empty,
    subs: std.ArrayList(ClusterId) = .empty,
};

const Undo = struct { node: NodeId, side: u1, old: u32 };

pub const Mark = struct { nodes: usize, edges: usize, attached: usize };

pub const Builder = struct {
    a: std.mem.Allocator,
    nodes: std.ArrayList(sg.Node) = .empty,
    links: std.ArrayList([2]u32) = .empty,
    edges: std.ArrayList(sg.Edge) = .empty,
    clusters: std.ArrayList(ClusterRec) = .empty,
    node_ids: std.StringHashMapUnmanaged(NodeId) = .empty,
    cluster_ids: std.StringHashMapUnmanaged(ClusterId) = .empty,
    open: ?ClusterId = null,
    undo: std.ArrayList(Undo) = .empty,
    classes: std.StringHashMapUnmanaged(?Rgb) = .empty,
    attached: std.ArrayList([2][]const u8) = .empty,
    node_strokes: std.ArrayList(struct { []const u8, Rgb }) = .empty,
    link_strokes: std.ArrayList(struct { ?u32, Rgb }) = .empty,

    pub fn node(b: *Builder, raw_id: []const u8) error{OutOfMemory}!NodeId {
        if (b.node_ids.get(raw_id)) |id| return id;
        const id: NodeId = @intCast(b.nodes.items.len);
        try b.nodes.append(b.a, .{ .id = id, .raw_id = raw_id, .label = raw_id, .shape = .rect, .classes = &.{}, .cluster = b.open, .named = id });
        try b.links.append(b.a, .{ 0, 0 });
        try b.node_ids.put(b.a, raw_id, id);
        if (b.open) |c| try b.clusters.items[c].members.append(b.a, id);
        return id;
    }

    pub fn addEdge(b: *Builder, from: NodeId, to: NodeId, link: token.Link, label: ?[]const u8) error{OutOfMemory}!void {
        const id: sg.EdgeId = @intCast(b.edges.items.len);
        try b.edges.append(b.a, .{ .id = id, .from = from, .to = to, .kind = link.kind, .arrow_from = link.from, .arrow_to = link.to, .label = label });
        const depth = b.commonDepth(from, to);
        if (depth == 0) return;
        for ([2]NodeId{ from, to }, 0..) |n, side| {
            const deepest = &b.links.items[n][side];
            if (deepest.* >= depth) continue;
            try b.undo.append(b.a, .{ .node = n, .side = @intCast(side), .old = deepest.* });
            deepest.* = depth;
        }
    }

    pub fn openCluster(b: *Builder, raw_id: []const u8, label: []const u8) error{OutOfMemory}!void {
        const id: ClusterId = @intCast(b.clusters.items.len);
        const depth: u32 = if (b.open) |p| b.clusters.items[p].depth + 1 else 1;
        try b.clusters.append(b.a, .{ .raw_id = raw_id, .label = label, .parent = b.open, .depth = depth });
        if (raw_id.len > 0) try b.cluster_ids.put(b.a, raw_id, id);
        if (b.open) |p| try b.clusters.items[p].subs.append(b.a, id);
        b.open = id;
    }

    pub fn closeCluster(b: *Builder) bool {
        const id = b.open orelse return false;
        const c = &b.clusters.items[id];
        c.end = @intCast(b.clusters.items.len - 1);
        b.open = c.parent;
        return true;
    }

    pub fn representative(b: *const Builder, cluster: ClusterId, role: Role) ?NodeId {
        const depth = b.clusters.items[cluster].depth;
        const last = b.clusters.items[cluster].end orelse b.clusters.items.len - 1;
        const count = b.nodes.items.len;
        var first_inside: ?NodeId = null;
        for (0..count) |k| {
            const i = if (role == .source) count - 1 - k else k;
            const holder = b.nodes.items[i].cluster orelse continue;
            if (holder < cluster or holder > last) continue;
            if (first_inside == null) first_inside = @intCast(i);
            if (b.links.items[i][@intFromEnum(role)] < depth) return @intCast(i);
        }
        return first_inside;
    }

    fn commonDepth(b: *const Builder, a: NodeId, other: NodeId) u32 {
        var x = b.nodes.items[a].cluster orelse return 0;
        var y = b.nodes.items[other].cluster orelse return 0;
        while (x != y) {
            const cx = b.clusters.items[x];
            const cy = b.clusters.items[y];
            if (cx.depth >= cy.depth) {
                x = cx.parent orelse return 0;
            } else {
                y = cy.parent orelse return 0;
            }
        }
        return b.clusters.items[x].depth;
    }

    pub fn begin(b: *Builder) Mark {
        b.undo.clearRetainingCapacity();
        return .{ .nodes = b.nodes.items.len, .edges = b.edges.items.len, .attached = b.attached.items.len };
    }

    pub fn rollback(b: *Builder, mark: Mark) void {
        while (b.undo.pop()) |u| b.links.items[u.node][u.side] = u.old;
        while (b.nodes.items.len > mark.nodes) {
            const n = b.nodes.pop().?;
            _ = b.links.pop();
            _ = b.node_ids.remove(n.raw_id);
            if (n.cluster) |c| _ = b.clusters.items[c].members.pop();
        }
        b.edges.shrinkRetainingCapacity(mark.edges);
        b.attached.shrinkRetainingCapacity(mark.attached);
    }

    pub fn stroke(b: *const Builder, class: []const u8) ?Rgb {
        return b.classes.get(class) orelse null;
    }

    pub fn finish(b: *Builder) error{OutOfMemory}!sg.SemGraph {
        const n = b.clusters.items.len;
        const keep = try b.a.alloc(bool, n);
        var i = n;
        while (i > 0) {
            i -= 1;
            const c = b.clusters.items[i];
            keep[i] = c.members.items.len > 0;
            for (c.subs.items) |s| keep[i] = keep[i] or keep[s];
        }
        const renumber = try b.a.alloc(ClusterId, n);
        var kept: ClusterId = 0;
        for (keep, renumber) |k, *r| {
            r.* = kept;
            kept += @intFromBool(k);
        }
        const clusters = try b.a.alloc(sg.Cluster, kept);
        for (b.clusters.items, keep, renumber) |*c, k, id| {
            if (!k) continue;
            var subs: usize = 0;
            for (c.subs.items) |s| {
                if (!keep[s]) continue;
                c.subs.items[subs] = renumber[s];
                subs += 1;
            }
            clusters[id] = .{
                .id = id,
                .raw_id = c.raw_id,
                .label = c.label,
                .parent = if (c.parent) |p| renumber[p] else null,
                .members = c.members.items,
                .sub_clusters = c.subs.items[0..subs],
                .direction = c.direction,
            };
        }
        const base = b.stroke("node") orelse b.stroke("default");
        for (b.nodes.items) |*rec| {
            if (rec.cluster) |c| rec.cluster = renumber[c];
            rec.outline = base;
            for (b.attached.items) |at| if (std.mem.eql(u8, at[0], rec.raw_id)) {
                if (b.stroke(at[1])) |rgb| rec.outline = rgb;
            };
            for (b.node_strokes.items) |ns| if (std.mem.eql(u8, ns[0], rec.raw_id)) {
                rec.outline = ns[1];
            };
        }
        const edges = b.edges.items;
        var colours: []?Rgb = &.{};
        if (b.link_strokes.items.len != 0 and edges.len != 0) {
            colours = try b.a.alloc(?Rgb, edges.len);
            @memset(colours, null);
            for (b.link_strokes.items) |l| if (l[0] == null) @memset(colours, l[1]);
            for (b.link_strokes.items) |l| if (l[0]) |at| if (at < edges.len) {
                colours[at] = l[1];
            };
        }
        return .{ .direction = .TD, .nodes = b.nodes.items, .edges = edges, .clusters = clusters, .classes = &.{}, .edge_colours = colours, .arena = null };
    }
};

pub fn strokeOf(text: []const u8) ?Rgb {
    const flag = "!important";
    var found: ?Rgb = null;
    var props = std.mem.splitScalar(u8, text, ',');
    while (props.next()) |prop| {
        const colon = std.mem.indexOfScalar(u8, prop, ':') orelse continue;
        if (!std.mem.eql(u8, std.mem.trim(u8, prop[0..colon], " \t\r"), "stroke")) continue;
        var value = std.mem.trim(u8, prop[colon + 1 ..], " \t\r;");
        if (std.mem.endsWith(u8, value, flag)) value = std.mem.trimEnd(u8, value[0 .. value.len - flag.len], " \t");
        found = if (value.len > 0 and value[0] == '#') Rgb.fromHex(value[1..]) else null;
    }
    return found;
}

pub fn linkProps(text: []const u8) []const u8 {
    const rest = std.mem.trimStart(u8, text, " \t");
    const word = "interpolate";
    if (!std.mem.startsWith(u8, rest, word)) return text;
    const after = rest[word.len..];
    if (after.len == 0 or (after[0] != ' ' and after[0] != '\t')) return text;
    const curve = std.mem.trimStart(u8, after, " \t");
    const end = std.mem.indexOfAny(u8, curve, " \t") orelse curve.len;
    return curve[end..];
}
