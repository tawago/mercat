const std = @import("std");
const prim = @import("prim");
const pb = @import("../base/ledger.zig");
const sg = @import("../sem_graph.zig");
const sk = @import("../sketch.zig");
const sugiyama = @import("sugiyama.zig");
const NodeGeom = @import("node_geom.zig").NodeGeom;
const ports = @import("ports.zig");
const sizing = @import("sizing.zig");

pub const EdgePorts = struct {
    edge: pb.EdgeId,
    source: sk.Port,
    target: sk.Port,
    source_ordinal: u32,
    target_ordinal: u32,
    source_decorated: bool = false,
    target_decorated: bool = false,
    unshared: bool = false,
};

pub const Plan = struct {
    edges: []const EdgePorts = &.{},

    pub fn forEdge(self: Plan, edge: pb.EdgeId) ?EdgePorts {
        for (self.edges) |item| if (item.edge == edge) return item;
        return null;
    }
};

pub fn midpoint(a: std.mem.Allocator, graph: sg.SemGraph, placements: []const sk.NodePlacement) error{OutOfMemory}!Plan {
    const edges = try a.alloc(EdgePorts, graph.edges.len);
    for (graph.edges, edges) |edge, *out| {
        const source_p = sk.placementById(placements, edge.from) orelse placements[0];
        const target_p = sk.placementById(placements, edge.to) orelse placements[0];
        const source = midpointPort(graph.direction, source_p, edge, .source_exit);
        const target = midpointPort(graph.direction, target_p, edge, .target_entry);
        out.* = .{ .edge = edge.id, .source = source.port, .target = target.port, .source_ordinal = 0, .target_ordinal = 0, .source_decorated = edge.arrow_from != .none, .target_decorated = edge.arrow_to != .none };
    }
    return .{ .edges = edges };
}

pub fn predict(
    a: std.mem.Allocator,
    graph: sg.SemGraph,
    lg: sugiyama.LayeredGraph,
    geom: []const NodeGeom,
    derived: []const ports.DerivedAttachment,
    bundles: pb.RealizedBundles,
    active: bool,
    node_lines: []const []const []const u8,
    flip_rules: bool,
) error{OutOfMemory}!Plan {
    const top_of = try a.alloc(i32, lg.nodes.len);
    @memset(top_of, 0);
    var top: i32 = 0;
    for (lg.layers) |row| {
        var tallest: u32 = 0;
        for (row) |idx| {
            top_of[idx] = top;
            tallest = @max(tallest, geom[idx].h);
        }
        top += @as(i32, @intCast(tallest)) + 1;
    }
    const transposed = graph.direction == .LR or graph.direction == .RL;
    var placements: std.ArrayListUnmanaged(sk.NodePlacement) = .empty;
    for (lg.nodes, 0..) |ln, i| switch (ln) {
        .real => |nid| {
            const h = if (transposed) geom[i].w else geom[i].h;
            try placements.append(a, .{
                .id = nid,
                .rect = if (transposed)
                    .{ .x = top_of[i], .y = geom[i].x, .w = geom[i].h, .h = geom[i].w }
                else
                    .{ .x = geom[i].x, .y = top_of[i], .w = geom[i].w, .h = geom[i].h },
                .shape = .rect,
                .lines = &.{},
                .cluster_id = null,
                .rules = try sizing.ruleOffsets(a, sizing.realNode(graph, nid), node_lines[i], h, flip_rules),
            });
        },
        .virtual => {},
    };
    if (placements.items.len == 0) return .{};
    return if (active)
        allocate(a, graph, placements.items, derived, bundles)
    else
        midpoint(a, graph, placements.items);
}

const FaceAssignments = struct { node: pb.NodeId, side: sk.Dir4, items: []const ports.Assignment };

pub fn allocate(
    a: std.mem.Allocator,
    graph: sg.SemGraph,
    placements: []const sk.NodePlacement,
    derived: []const ports.DerivedAttachment,
    bundles: pb.RealizedBundles,
) error{OutOfMemory}!Plan {
    const resolved = try a.dupe(ports.DerivedAttachment, derived);
    for (resolved) |*item| {
        const edge = graph.edgeById(item.attachment.edge orelse continue) orelse continue;
        const opposite_id = if (item.node == edge.from) edge.to else edge.from;
        const opposite = sk.placementById(placements, opposite_id) orelse continue;
        item.attachment.opposite_center = switch (item.side) {
            .north, .south => opposite.rect.x + @divTrunc(@as(i32, @intCast(opposite.rect.w)), 2),
            .east, .west => opposite.rect.y + @divTrunc(@as(i32, @intCast(opposite.rect.h)), 2),
        };
    }

    var faces: std.ArrayListUnmanaged(FaceAssignments) = .empty;
    const sides = [_]sk.Dir4{ .north, .south, .east, .west };
    for (placements) |placement| for (sides) |side| {
        const attachments = try ports.forSide(a, resolved, placement.id, side);
        if (attachments.len == 0) continue;
        const len = switch (side) {
            .north, .south => placement.rect.w,
            .east, .west => placement.rect.h,
        };
        const items = try allocateFace(a, placement.id, side, len, faceRules(placement, side), attachments);
        if (faceRules(placement, side).len == 0 and labelledFace(graph, placement.id, side, items)) spread(graph, placement.id, side, len, items);
        try faces.append(a, .{ .node = placement.id, .side = side, .items = items });
    };

    const edge_ports = try a.alloc(EdgePorts, graph.edges.len);
    for (graph.edges, edge_ports) |edge, *out| {
        const source = resolvePort(graph, placements, faces.items, resolved, bundles, edge, .source_exit);
        const target = resolvePort(graph, placements, faces.items, resolved, bundles, edge, .target_entry);
        out.* = .{
            .edge = edge.id,
            .source = source.port,
            .target = target.port,
            .source_ordinal = source.ordinal,
            .target_ordinal = target.ordinal,
            .source_decorated = edge.arrow_from != .none,
            .target_decorated = edge.arrow_to != .none,
            .unshared = !graph.sharing_by_place,
        };
    }
    return .{ .edges = edge_ports };
}

fn faceRules(placement: sk.NodePlacement, side: sk.Dir4) []const u32 {
    return switch (side) {
        .north, .south => &.{},
        .east, .west => placement.rules,
    };
}

fn allocateFace(a: std.mem.Allocator, node: pb.NodeId, side: sk.Dir4, side_len: u32, rules: []const u32, attachments: []const ports.Attachment) error{OutOfMemory}![]const ports.Assignment {
    return switch (try ports.allocateRuled(a, side_len, rules, attachments)) {
        .assigned => |items| items,
        .key_collision => allocateCollidingClaims(a, node, side, side_len, rules, attachments),
        .capacity_exceeded => portCapacityInvariant(node, side, side_len, attachments.len),
    };
}

fn allocateCollidingClaims(a: std.mem.Allocator, node: pb.NodeId, side: sk.Dir4, side_len: u32, rules: []const u32, attachments: []const ports.Attachment) error{OutOfMemory}![]const ports.Assignment {
    if (!ports.satisfiable(ports.freeLen(side_len, rules), @intCast(attachments.len)))
        portCapacityInvariant(node, side, side_len, attachments.len);
    const sorted = try a.dupe(ports.Attachment, attachments);
    std.mem.sort(ports.Attachment, sorted, {}, ports.attachmentLess);
    const out = try a.alloc(ports.Assignment, sorted.len);
    for (sorted, out, 0..) |attachment, *assignment, i| assignment.* = .{
        .attachment = attachment,
        .ordinal = @intCast(i),
        .offset = ports.ruledOffsetAt(side_len, rules, @intCast(sorted.len), @intCast(i)),
    };
    return out;
}

fn portCapacityInvariant(node: pb.NodeId, side: sk.Dir4, side_len: u32, demand: usize) noreturn {
    std.debug.panic("port demand was not applied before allocation: node={d} side={s} len={d} demand={d}", .{ node, @tagName(side), side_len, demand });
}

const ResolvedPort = struct { port: sk.Port, ordinal: u32 };

fn resolvePort(
    graph: sg.SemGraph,
    placements: []const sk.NodePlacement,
    faces: []const FaceAssignments,
    derived: []const ports.DerivedAttachment,
    bundles: pb.RealizedBundles,
    edge: sg.Edge,
    endpoint: pb.EndpointSide,
) ResolvedPort {
    const node = if (endpoint == .source_exit) edge.from else edge.to;
    const placement = sk.placementById(placements, node) orelse placements[0];
    const selected_group = selectedGroup(bundles, edge.id, endpoint);
    for (faces) |face| {
        if (face.node != node) continue;
        for (face.items) |assignment| {
            const matches = if (selected_group) |group|
                assignment.attachment.class == .rail_pivot and assignment.attachment.group == group
            else
                assignment.attachment.key.endpoint_side == endpoint and
                    ((assignment.attachment.class == .independent and assignment.attachment.edge == edge.id) or
                        (assignment.attachment.class == .rail_pivot and pb.containsEdge(assignment.attachment.members, edge.id)));
            if (matches) return .{
                .port = .{ .node = node, .side = face.side, .offset = assignment.offset },
                .ordinal = assignment.ordinal,
            };
        }
    }
    if (hasDemandedClaim(derived, bundles, node, edge, endpoint))
        std.debug.panic("derived port claim was not assigned: edge={d} endpoint={s}", .{ edge.id, @tagName(endpoint) });
    return midpointPort(graph.direction, placement, edge, endpoint);
}

fn hasDemandedClaim(derived: []const ports.DerivedAttachment, bundles: pb.RealizedBundles, node: pb.NodeId, edge: sg.Edge, endpoint: pb.EndpointSide) bool {
    const selected_group = selectedGroup(bundles, edge.id, endpoint);
    for (derived) |item| {
        if (item.node != node or item.attachment.key.endpoint_side != endpoint) continue;
        if (selected_group) |group| {
            if (item.attachment.class == .rail_pivot and item.attachment.group == group) return true;
        } else if ((item.attachment.class == .independent and item.attachment.edge == edge.id) or
            (item.attachment.class == .rail_pivot and pb.containsEdge(item.attachment.members, edge.id))) return true;
    }
    return false;
}

fn midpointPort(direction: sg.Direction, placement: sk.NodePlacement, edge: sg.Edge, endpoint: pb.EndpointSide) ResolvedPort {
    const side = if (edge.from == edge.to)
        ports.selfLoopSide(direction, endpoint)
    else
        ports.forwardSide(direction, endpoint);
    const len = switch (side) {
        .north, .south => placement.rect.w,
        .east, .west => placement.rect.h,
    };
    return .{ .port = .{ .node = placement.id, .side = side, .offset = ports.ruledOffsetAt(len, faceRules(placement, side), 1, 0) }, .ordinal = 0 };
}

fn selectedGroup(bundles: pb.RealizedBundles, edge: pb.EdgeId, endpoint: pb.EndpointSide) ?pb.CandidateBundleId {
    for (bundles.memberships) |membership| {
        if (membership.edge != edge) continue;
        const disposition = if (endpoint == .source_exit) membership.source else membership.target;
        const selected = disposition orelse return null;
        const jid = switch (selected) {
            .selected => |id| id,
            .independent => return null,
        };
        for (bundles.selected_bundles) |sel| if (sel.id == jid) return sel.candidate_bundle;
    }
    return null;
}

/// Ports on one face spaced so an end label at this class fits beside its own line before the
/// next: right of a vertical line its width and four cells, below a horizontal one three rows.
/// Left as they are when the face is too short.
fn spread(graph: sg.SemGraph, node: pb.NodeId, side: sk.Dir4, side_len: u32, items: []const ports.Assignment) void {
    if (items.len < 2 or items.len > 16) return;
    const out: []ports.Assignment = @constCast(items);
    var gaps: [16]u32 = undefined;
    var widened = false;
    var span: u32 = 0;
    for (out[0 .. out.len - 1], out[1..], 0..) |x, y, i| {
        const want = room(graph, node, side, x.attachment.edge);
        gaps[i] = @max(want, y.offset -| x.offset);
        span += gaps[i];
        widened = widened or want > y.offset -| x.offset;
    }
    if (!widened or span + 2 >= side_len) return;
    var at: u32 = std.math.clamp(ports.midpoint(side_len) -| span / 2, 1, side_len - 2 - span);
    for (out, 0..) |*x, i| {
        x.offset = at;
        if (i + 1 < out.len) at += gaps[i];
    }
}

/// Whether some line at this face carries an end label at this node.
fn labelledFace(graph: sg.SemGraph, node: pb.NodeId, side: sk.Dir4, items: []const ports.Assignment) bool {
    for (items) |x| if (room(graph, node, side, x.attachment.edge) > 2) return true;
    return false;
}

fn room(graph: sg.SemGraph, node: pb.NodeId, side: sk.Dir4, edge_id: ?pb.EdgeId) u32 {
    const e = graph.edgeById(edge_id orelse return 2) orelse return 2;
    const el = e.endLabelOf(graph.end_labels, node) orelse return 2;
    return switch (side) {
        .north, .south => @as(u32, @intCast(prim.displayWidth(el.text))) + 4,
        .east, .west => 3,
    };
}

/// A face whose lines carry end labels at its class grows until `spread` can
/// space them: every gap but the smallest at full room, and a cell clear at each corner.
pub fn applyEndLabelDemand(graph: sg.SemGraph, lg: sugiyama.LayeredGraph, geom: []NodeGeom, derived: []const ports.DerivedAttachment) void {
    const swap = graph.direction == .LR or graph.direction == .RL;
    for (lg.nodes, 0..) |node, i| switch (node) {
        .virtual => {},
        .real => |id| for ([_]sk.Dir4{ .north, .south, .east, .west }) |side| {
            var count: u32 = 0;
            var sum: u32 = 0;
            var least: u32 = std.math.maxInt(u32);
            var labelled = false;
            for (derived) |d| if (d.node == id and d.side == side) {
                const r = room(graph, id, side, d.attachment.edge);
                count += 1;
                sum += r;
                least = @min(least, r);
                labelled = labelled or r > 2;
            };
            if (count < 2 or !labelled) continue;
            const need = sum - least + 3;
            const across = side == .north or side == .south;
            const len = if (across != swap) &geom[i].w else &geom[i].h;
            len.* = @max(len.*, need);
        },
    };
}
