const std = @import("std");
const prim = @import("prim");
const sketch = @import("../sketch.zig");
const sg = @import("../sem_graph.zig");
const ledger = @import("../base/ledger.zig");
const bundle_plan = @import("../base/bundle_plan.zig");
const split_mod = @import("split.zig");
const bridges = @import("bridges.zig");
const bridge_plan = @import("bridge_plan.zig");
const entry_inset = @import("entry_inset.zig");
const stitch_sharing = @import("stitch_sharing.zig");
const rail_star = @import("../base/rail_star.zig");
const Final = @import("final_scene.zig").Final;

fn superPad(scale: u32, synthetic: bool) struct { x: u32, y: u32 } {
    if (synthetic) return .{ .x = 0, .y = 0 };
    return .{ .x = prim.framePadX(scale), .y = prim.framePadY(scale) };
}

pub fn superSize(child_bbox: sketch.Rect, scale: u32, synthetic: bool) struct { w: u32, h: u32 } {
    const pad = superPad(scale, synthetic);
    return .{ .w = child_bbox.w + 2 * pad.x, .h = child_bbox.h + 2 * pad.y };
}

pub fn entryInsetFor(
    sr: split_mod.SplitResult,
    children: []const Clustered,
    super: split_mod.SuperNode,
    scale: u32,
) entry_inset.EntryInset {
    return entry_inset.entryArrivalInset(sr.arrivals, sr.departures, super, scale, children[super.child_piece].sketch);
}

pub const StitchError = error{
    OutOfMemory,
    PieceSketchMismatch,
};

fn flattenLines(arena: std.mem.Allocator, lines: []const []const u8) error{OutOfMemory}![]const u8 {
    if (lines.len == 0) return "";
    if (lines.len == 1) return lines[0];
    return std.mem.join(arena, " ", lines);
}

pub const Clustered = struct {
    sketch: sketch.Sketch,
};

const Stitcher = struct {
    arena: std.mem.Allocator,
    sr: split_mod.SplitResult,
    outer: sketch.Sketch,
    children: []const Clustered,
    moved: []sketch.Sketch,
    parts: sketch.Parts = .{},
    piece_joins: std.ArrayListUnmanaged(stitch_sharing.PieceBundles) = .empty,
    child_claims: [][]const rail_star.RailClaim,

    fn init(
        arena: std.mem.Allocator,
        sr: split_mod.SplitResult,
        outer: sketch.Sketch,
        children: []const Clustered,
        scale: u32,
    ) error{OutOfMemory}!Stitcher {
        const moved = try arena.alloc(sketch.Sketch, sr.supers.len);
        for (sr.supers, moved) |super, *child| {
            const pad = superPad(scale, super.synthetic);
            const inset = entryInsetFor(sr, children, super, scale);
            const at = placementOf(outer.nodes, super.outer_node).rect;
            child.* = try children[super.child_piece].sketch.moved(arena, .{
                .dx = at.x + @as(i32, @intCast(pad.x)) + inset.dxExtra(),
                .dy = at.y + @as(i32, @intCast(pad.y)) + inset.dyExtra(),
            });
        }
        return .{
            .arena = arena,
            .sr = sr,
            .outer = outer,
            .children = children,
            .moved = moved,
            .child_claims = try arena.alloc([]const rail_star.RailClaim, sr.supers.len),
        };
    }

    fn placeNodes(self: *Stitcher) error{OutOfMemory}!void {
        for (self.outer.nodes) |p| {
            if (self.sr.superIndex(p.id)) |si| {
                try self.placeChild(si, p);
            } else {
                var plain = p;
                plain.cluster_id = null;
                try self.parts.nodes.append(self.arena, plain);
            }
        }
    }

    fn placeChild(self: *Stitcher, si: usize, stand_in: sketch.NodePlacement) error{OutOfMemory}!void {
        const arena = self.arena;
        const super = self.sr.supers[si];
        const child = self.moved[si];
        const p = &self.parts;

        for (child.nodes) |cp| {
            var inner = cp;
            inner.cluster_id = cp.cluster_id orelse super.cluster_id;
            try p.nodes.append(arena, inner);
        }
        for (child.clusters) |cf| {
            var inner = cf;
            inner.parent_id = cf.parent_id orelse super.cluster_id;
            inner.depth = cf.depth + 1;
            try p.clusters.append(arena, inner);
        }
        try p.clusters.append(arena, .{
            .id = super.cluster_id,
            .rect = stand_in.rect,
            .parent_id = null,
            .label = try flattenLines(arena, stand_in.lines),
            .depth = 0,
            .direction = child.direction,
            .synthetic = super.synthetic,
        });
    }

    fn copyChildren(self: *Stitcher) error{OutOfMemory}!void {
        const arena = self.arena;
        const p = &self.parts;
        for (self.moved, self.child_claims) |child, *claims| {
            claims.* = child.sharing.claims;
            try self.piece_joins.append(arena, .{ .bundles = child.sharing.realized });
            const first = p.edges.items.len;
            try p.addInk(arena, child);
            for (p.edges.items[first..]) |*e| e.label_left_of_run = false;
            for (child.sharing.bundles) |cs| {
                if (cs.origin != .port_share) try p.bundles.append(arena, cs);
            }
        }
    }

    fn copyOuter(self: *Stitcher) error{OutOfMemory}!void {
        const arena = self.arena;
        try self.piece_joins.append(arena, .{ .bundles = self.outer.sharing.realized, .stand_ins = try standInNames(arena, self.sr.pieces[0].graph) });
        const p = &self.parts;
        for (self.outer.edges) |oe| {
            if (self.sr.isSuper(oe.from) or self.sr.isSuper(oe.to)) continue;
            var kept = oe;
            kept.polyline = try arena.dupe(sketch.Point, oe.polyline);
            kept.label_left_of_run = false;
            try p.edges.append(arena, kept);
        }
        try p.slots.appendSlice(arena, self.outer.slots);
        p.slots_omitted += self.outer.slots_omitted;
        for (self.outer.rails) |orail| {
            if (try self.survivingRail(orail)) |kept| try p.rails.append(arena, kept);
        }
    }

    fn survivingRail(self: *Stitcher, rail: sketch.Rail) error{OutOfMemory}!?sketch.Rail {
        if (self.sr.isSuper(rail.pivot)) return null;
        var taps: std.ArrayListUnmanaged(sketch.Tap) = .empty;
        for (rail.taps) |tap| {
            if (!self.sr.isSuper(tap.node)) try taps.append(self.arena, tap);
        }
        if (taps.items.len == 0) return null;
        var out = rail;
        out.taps = try taps.toOwnedSlice(self.arena);
        var min_x: i32 = rail.junction().x;
        var max_x: i32 = min_x;
        for (out.taps) |tap| {
            min_x = @min(min_x, tap.at.x);
            max_x = @max(max_x, tap.at.x);
        }
        out.crossbar = .{
            .{ .x = min_x, .y = rail.crossbar[0].y },
            .{ .x = max_x, .y = rail.crossbar[1].y },
        };
        return out;
    }

    fn finish(self: *Stitcher, merge_joins: bool, bridge_build: prim.BridgeBuild) error{OutOfMemory}!Clustered {
        const arena = self.arena;
        const p = &self.parts;
        const bridge_start = p.edges.items.len;
        try p.edges.appendSlice(arena, try bridges.route(arena, self.sr.crossings, p.nodes.items, p.clusters.items, p.rails.items, p.edges.items, self.outer.direction, bridge_build));

        const final_bridges = p.edges.items[bridge_start..];
        const bridge_joins = if (merge_joins)
            try bridge_plan.plan(arena, self.sr.crossings, final_bridges)
        else
            ledger.RealizedBundles{};
        if (merge_joins) try self.piece_joins.append(arena, .{ .bundles = bridge_joins });
        try p.bundles.appendSlice(arena, try bundle_plan.bundlesFromPlan(arena, bridge_joins));
        const fin: Final = .{
            .sr = self.sr,
            .outer = self.outer,
            .paths = p.edges.items,
            .bridges = final_bridges,
            .rails = p.rails.items,
            .placements = p.nodes.items,
        };
        const realized = if (merge_joins) try stitch_sharing.merge(arena, self.piece_joins.items) else ledger.RealizedBundles{};
        var merged = p.into(self.outer);
        merged.sharing = try stitch_sharing.finalize(arena, fin, self.child_claims, p.bundles.items, realized);
        merged.end_labels = self.sr.end_labels;
        merged.end_side = self.sr.end_side;
        return .{ .sketch = merged };
    }
};

pub fn stitch(
    arena: std.mem.Allocator,
    split_result: split_mod.SplitResult,
    outer: sketch.Sketch,
    children: []const Clustered,
    scale: u32,
    merge_joins: bool,
    bridge_build: prim.BridgeBuild,
) StitchError!Clustered {
    if (children.len != split_result.pieces.len) return error.PieceSketchMismatch;
    var st = try Stitcher.init(arena, split_result, outer, children, scale);
    try st.placeNodes();
    try st.copyChildren();
    try st.copyOuter();
    return st.finish(merge_joins, bridge_build);
}

fn placementOf(placements: []const sketch.NodePlacement, id: sketch.NodeId) sketch.NodePlacement {
    for (placements) |p| {
        if (p.id == id) return p;
    }
    return placements[0];
}

fn standInNames(arena: std.mem.Allocator, graph: sg.SemGraph) error{OutOfMemory}![]const sketch.EdgeId {
    var out: std.ArrayListUnmanaged(sketch.EdgeId) = .empty;
    for (graph.edges) |e| if (e.isStandIn()) try out.append(arena, e.id);
    return out.toOwnedSlice(arena);
}
