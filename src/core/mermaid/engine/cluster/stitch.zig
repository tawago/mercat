const std = @import("std");
const prim = @import("prim");
const sketch = @import("../sketch.zig");
const sketch_ports = @import("../sketch_ports.zig");
const rail_star = @import("../base/rail_star.zig");
const ledger = @import("../base/ledger.zig");
const bundle_plan = @import("../base/bundle_plan.zig");
const bridge_fans = @import("bridge_fans.zig");
const split_mod = @import("split.zig");
const bridges = @import("bridges.zig");
const entry_inset = @import("entry_inset.zig");

fn superPad(scale: u32, synthetic: bool) struct { x: u32, y: u32 } {
    if (synthetic) return .{ .x = 0, .y = 0 };
    return .{ .x = prim.framePadX(scale), .y = prim.framePadY(scale) };
}

pub fn superSize(child_bbox: sketch.Rect, scale: u32, synthetic: bool) struct { w: u32, h: u32 } {
    const pad = superPad(scale, synthetic);
    return .{ .w = child_bbox.w + 2 * pad.x, .h = child_bbox.h + 2 * pad.y };
}

pub fn entryInsetFor(sr: split_mod.SplitResult, children: []const Clustered, super: split_mod.SuperNode, scale: u32) entry_inset.EntryInset {
    return entry_inset.entryArrivalInset(sr.arrivals, sr.departures, super, scale, children[super.child_piece].sketch);
}

pub const StitchError = error{ OutOfMemory, PieceSketchMismatch };

pub const Clustered = struct { sketch: sketch.Sketch };

pub fn stitch(arena: std.mem.Allocator, sr: split_mod.SplitResult, outer: sketch.Sketch, children: []const Clustered, scale: u32, merge_joins: bool, bridge_build: prim.BridgeBuild) StitchError!Clustered {
    if (children.len != sr.pieces.len) return error.PieceSketchMismatch;
    var p: sketch.Parts = .{};
    var claims: std.ArrayListUnmanaged(rail_star.RailClaim) = .empty;
    var joins: std.ArrayListUnmanaged(PieceBundles) = .empty;
    const moved = try arena.alloc(sketch.Sketch, sr.supers.len);
    for (sr.supers, moved) |super, *child| {
        const pad = superPad(scale, super.synthetic);
        const inset = entryInsetFor(sr, children, super, scale);
        const at = (sketch.placementById(outer.nodes, super.outer_node) orelse outer.nodes[0]).rect;
        child.* = try children[super.child_piece].sketch.moved(arena, .{
            .dx = at.x + @as(i32, @intCast(pad.x)) + inset.dxExtra(),
            .dy = at.y + @as(i32, @intCast(pad.y)) + inset.dyExtra(),
        });
    }
    for (outer.nodes) |stand_in| {
        const si = sr.superIndex(stand_in.id) orelse {
            var plain = stand_in;
            plain.cluster_id = null;
            try p.nodes.append(arena, plain);
            continue;
        };
        const super = sr.supers[si];
        for (moved[si].nodes) |cp| {
            var inner = cp;
            inner.cluster_id = cp.cluster_id orelse super.cluster_id;
            try p.nodes.append(arena, inner);
        }
        for (moved[si].clusters) |cf| {
            var inner = cf;
            inner.parent_id = cf.parent_id orelse super.cluster_id;
            inner.depth = cf.depth + 1;
            try p.clusters.append(arena, inner);
        }
        try p.clusters.append(arena, .{ .id = super.cluster_id, .rect = stand_in.rect, .parent_id = null, .label = try std.mem.join(arena, " ", stand_in.lines), .depth = 0, .direction = moved[si].direction, .synthetic = super.synthetic });
    }
    for (moved) |child| {
        try claims.appendSlice(arena, child.sharing.claims);
        try joins.append(arena, .{ .bundles = child.sharing.realized });
        const first = p.edges.items.len;
        try p.addInk(arena, child);
        for (p.edges.items[first..]) |*e| e.label_left_of_run = false;
        for (child.sharing.bundles) |cs| if (cs.origin != .port_share) try p.bundles.append(arena, cs);
    }
    for (outer.edges) |oe| {
        if (sr.isSuper(oe.from) or sr.isSuper(oe.to)) continue;
        var kept = oe;
        kept.polyline = try arena.dupe(sketch.Point, oe.polyline);
        kept.label_left_of_run = false;
        try p.edges.append(arena, kept);
    }
    try p.slots.appendSlice(arena, outer.slots);
    p.slots_omitted += outer.slots_omitted;
    for (outer.rails) |rail| if (try survivingRail(arena, sr, rail)) |kept| try p.rails.append(arena, kept);

    const bridge_start = p.edges.items.len;
    try p.edges.appendSlice(arena, try bridges.route(arena, sr.crossings, .{ .placements = p.nodes.items, .clusters = p.clusters.items, .rails = p.rails.items, .edge_paths = p.edges.items }, outer.direction, bridge_build));
    var stand_ins: std.ArrayListUnmanaged(sketch.EdgeId) = .empty;
    for (sr.pieces[0].graph.edges) |e| if (e.isStandIn()) try stand_ins.append(arena, e.id);
    const bridge_joins: ledger.RealizedBundles = if (merge_joins) try bridge_fans.plan(arena, sr.crossings, p.edges.items[bridge_start..]) else .{};
    try joins.appendSlice(arena, &.{ .{ .bundles = outer.sharing.realized, .stand_ins = stand_ins.items }, .{ .bundles = bridge_joins } });
    try p.bundles.appendSlice(arena, try bundle_plan.bundlesFromPlan(arena, bridge_joins));
    try claims.appendSlice(arena, outer.sharing.claims);
    for (claims.items, 1..) |*claim, id| claim.id = @intCast(id);
    var merged = p.into(outer);
    merged.sharing = .{
        .realized = if (merge_joins) try merge(arena, joins.items) else .{},
        .bundles = try sketch_ports.rebuildFinalPortShares(arena, p.bundles.items, p.edges.items, p.rails.items),
        .claims = claims.items,
    };
    merged.end_labels = sr.end_labels;
    merged.end_side = sr.end_side;
    return .{ .sketch = merged };
}

fn survivingRail(arena: std.mem.Allocator, sr: split_mod.SplitResult, rail: sketch.Rail) error{OutOfMemory}!?sketch.Rail {
    var taps: std.ArrayListUnmanaged(sketch.Tap) = .empty;
    for (rail.taps) |tap| if (!sr.isSuper(tap.node)) try taps.append(arena, tap);
    if (sr.isSuper(rail.pivot) or taps.items.len == 0) return null;
    var out = rail;
    out.taps = taps.items;
    out.crossbar[0].x = rail.junction().x;
    out.crossbar[1].x = rail.junction().x;
    for (out.taps) |tap| {
        out.crossbar[0].x = @min(out.crossbar[0].x, tap.at.x);
        out.crossbar[1].x = @max(out.crossbar[1].x, tap.at.x);
    }
    return out;
}

pub const PieceBundles = struct {
    bundles: ledger.RealizedBundles,
    stand_ins: []const ledger.EdgeId = &.{},

    fn names(self: PieceBundles, edge: ledger.EdgeId) bool {
        return ledger.containsEdge(self.stand_ins, edge);
    }
};

pub fn merge(a: std.mem.Allocator, pieces: []const PieceBundles) error{OutOfMemory}!ledger.RealizedBundles {
    var selected: std.ArrayListUnmanaged(ledger.SelectedBundle) = .empty;
    var memberships: std.ArrayListUnmanaged(ledger.RealizedEdgeMembership) = .empty;
    var discharged: std.ArrayListUnmanaged(ledger.EdgeId) = .empty;
    for (pieces) |piece| {
        const base: ledger.SelectedBundleId = @intCast(selected.items.len);
        for (piece.bundles.selected_bundles) |sel| {
            var members: std.ArrayListUnmanaged(ledger.EdgeId) = .empty;
            for (sel.members) |m| if (!piece.names(m)) try members.append(a, m);
            try selected.append(a, .{ .id = sel.id + base, .candidate_bundle = sel.candidate_bundle, .members = members.items });
        }
        for (piece.bundles.memberships) |m| {
            if (!piece.names(m.edge)) try memberships.append(a, .{ .edge = m.edge, .source = shifted(m.source, base), .target = shifted(m.target, base) });
        }
        for (piece.bundles.discharged) |e| if (!piece.names(e)) try discharged.append(a, e);
    }
    return .{ .selected_bundles = selected.items, .memberships = memberships.items, .discharged = discharged.items };
}

fn shifted(d: ?ledger.MembershipDisposition, base: ledger.SelectedBundleId) ?ledger.MembershipDisposition {
    const disp = d orelse return null;
    return if (disp == .selected) .{ .selected = disp.selected + base } else disp;
}
