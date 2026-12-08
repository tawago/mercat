const std = @import("std");
const prim = @import("prim");
const sketch = @import("../sketch.zig");
const sg = @import("../sem_graph.zig");
const ledger = @import("../base/ledger.zig");
const bundle_mod = @import("../base/bundle.zig");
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

const Offset = struct {
    dx: i32 = 0,
    dy: i32 = 0,

    fn rect(self: Offset, r: sketch.Rect) sketch.Rect {
        return .{ .x = r.x + self.dx, .y = r.y + self.dy, .w = r.w, .h = r.h };
    }

    fn point(self: Offset, p: sketch.Point) sketch.Point {
        return .{ .x = p.x + self.dx, .y = p.y + self.dy };
    }
};

const Stitcher = struct {
    arena: std.mem.Allocator,
    sr: split_mod.SplitResult,
    outer: sketch.Sketch,
    children: []const Clustered,
    offsets: []Offset,
    nodes: std.ArrayListUnmanaged(sketch.NodePlacement) = .empty,
    clusters: std.ArrayListUnmanaged(sketch.ClusterFrame) = .empty,
    edges: std.ArrayListUnmanaged(sketch.EdgePath) = .empty,
    rails: std.ArrayListUnmanaged(sketch.Rail) = .empty,
    slots: std.ArrayListUnmanaged(sketch.Slot) = .empty,
    slots_omitted: u32 = 0,
    bundles: std.ArrayListUnmanaged(bundle_mod.Bundle) = .empty,
    piece_joins: std.ArrayListUnmanaged(stitch_sharing.PieceBundles) = .empty,
    child_claims: [][]const rail_star.RailClaim,

    fn init(
        arena: std.mem.Allocator,
        sr: split_mod.SplitResult,
        outer: sketch.Sketch,
        children: []const Clustered,
        scale: u32,
    ) error{OutOfMemory}!Stitcher {
        const offsets = try arena.alloc(Offset, sr.supers.len);
        for (sr.supers, offsets) |super, *off| {
            const pad = superPad(scale, super.synthetic);
            const inset = entryInsetFor(sr, children, super, scale);
            const at = placementOf(outer.nodes, super.outer_node).rect;
            off.* = .{
                .dx = at.x + @as(i32, @intCast(pad.x)) + inset.dxExtra(),
                .dy = at.y + @as(i32, @intCast(pad.y)) + inset.dyExtra(),
            };
        }
        return .{
            .arena = arena,
            .sr = sr,
            .outer = outer,
            .children = children,
            .offsets = offsets,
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
                try self.nodes.append(self.arena, plain);
            }
        }
    }

    fn placeChild(self: *Stitcher, si: usize, stand_in: sketch.NodePlacement) error{OutOfMemory}!void {
        const arena = self.arena;
        const super = self.sr.supers[si];
        const child = self.children[super.child_piece];
        const off = self.offsets[si];

        for (child.sketch.nodes) |cp| {
            var moved = cp;
            moved.rect = off.rect(cp.rect);
            moved.cluster_id = cp.cluster_id orelse super.cluster_id;
            try self.nodes.append(arena, moved);
        }
        for (child.sketch.clusters) |cf| {
            try self.clusters.append(arena, .{
                .id = cf.id,
                .rect = off.rect(cf.rect),
                .parent_id = cf.parent_id orelse super.cluster_id,
                .label = cf.label,
                .depth = cf.depth + 1,
                .direction = cf.direction,
                .synthetic = cf.synthetic,
            });
        }
        try self.clusters.append(arena, .{
            .id = super.cluster_id,
            .rect = stand_in.rect,
            .parent_id = null,
            .label = try flattenLines(arena, stand_in.lines),
            .depth = 0,
            .direction = child.sketch.direction,
            .synthetic = super.synthetic,
        });
    }

    fn copyChildren(self: *Stitcher) error{OutOfMemory}!void {
        const arena = self.arena;
        for (self.sr.supers, self.offsets, self.child_claims) |super, off, *claims| {
            const child = self.children[super.child_piece];
            claims.* = child.sketch.sharing.claims;
            try self.piece_joins.append(arena, .{ .bundles = child.sketch.sharing.realized });
            for (child.sketch.edges) |ce| try self.edges.append(arena, try translateEdge(arena, ce, off));
            for (child.sketch.rails) |cr| try self.rails.append(arena, try translateRail(arena, cr, off));
            for (child.sketch.slots) |sl| try self.slots.append(arena, sl.moved(off.dx, off.dy));
            self.slots_omitted += child.sketch.slots_omitted;
            for (child.sketch.sharing.bundles) |cs| {
                if (cs.origin != .port_share) try self.bundles.append(arena, try stitch_sharing.moveSet(arena, cs, off.dx, off.dy));
            }
        }
    }

    fn copyOuter(self: *Stitcher) error{OutOfMemory}!void {
        const arena = self.arena;
        try self.piece_joins.append(arena, .{ .bundles = self.outer.sharing.realized, .stand_ins = try standInNames(arena, self.sr.pieces[0].graph) });
        for (self.outer.edges) |oe| {
            if (self.sr.isSuper(oe.from) or self.sr.isSuper(oe.to)) continue;
            try self.edges.append(arena, try translateEdge(arena, oe, .{}));
        }
        try self.slots.appendSlice(arena, self.outer.slots);
        self.slots_omitted += self.outer.slots_omitted;
        for (self.outer.rails) |orail| {
            if (try self.survivingRail(orail)) |kept| try self.rails.append(arena, kept);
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
        const junction = rail.stem[rail.stem.len - 1];
        var min_x: i32 = junction.x;
        var max_x: i32 = junction.x;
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
        const node_slice = try self.nodes.toOwnedSlice(arena);
        const cluster_slice = try self.clusters.toOwnedSlice(arena);
        const bridge_start = self.edges.items.len;
        try self.edges.appendSlice(arena, try bridges.route(arena, self.sr.crossings, node_slice, cluster_slice, self.rails.items, self.edges.items, self.outer.direction, bridge_build));

        const edge_slice = try self.edges.toOwnedSlice(arena);
        const final_bridges = edge_slice[bridge_start..];
        const bridge_joins = if (merge_joins)
            try bridge_plan.plan(arena, self.sr.crossings, final_bridges)
        else
            ledger.RealizedBundles{};
        if (merge_joins) try self.piece_joins.append(arena, .{ .bundles = bridge_joins });
        for (try bundle_plan.bundlesFromPlan(arena, bridge_joins)) |cs| try self.bundles.append(arena, cs);
        const bar_slice = try self.rails.toOwnedSlice(arena);
        const fin: Final = .{
            .sr = self.sr,
            .outer = self.outer,
            .paths = edge_slice,
            .bridges = final_bridges,
            .rails = bar_slice,
            .placements = node_slice,
        };
        const realized = if (merge_joins) try stitch_sharing.merge(arena, self.piece_joins.items) else ledger.RealizedBundles{};
        const sharing = try stitch_sharing.finalize(arena, fin, self.child_claims, try self.bundles.toOwnedSlice(arena), realized);

        const merged: sketch.Sketch = .{
            .bbox = self.outer.bbox,
            .direction = self.outer.direction,
            .nodes = node_slice,
            .clusters = cluster_slice,
            .edges = edge_slice,
            .rails = bar_slice,
            .sharing = sharing,
            .edge_colours = self.outer.edge_colours,
            .end_labels = self.sr.end_labels,
            .end_side = self.sr.end_side,
            .slots = try self.slots.toOwnedSlice(arena),
            .slots_omitted = self.slots_omitted,
            .diagnostics = self.outer.diagnostics,
            .budget = self.outer.budget,
            .molecules = self.outer.molecules,
        };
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

/// The names the part's pre-stitching edges bear; the joined drawing holds no such edge.
fn standInNames(arena: std.mem.Allocator, graph: sg.SemGraph) error{OutOfMemory}![]const sketch.EdgeId {
    var out: std.ArrayListUnmanaged(sketch.EdgeId) = .empty;
    for (graph.edges) |e| if (e.isStandIn()) try out.append(arena, e.id);
    return out.toOwnedSlice(arena);
}

fn translateEdge(arena: std.mem.Allocator, e: sketch.EdgePath, off: Offset) error{OutOfMemory}!sketch.EdgePath {
    const poly = try arena.alloc(sketch.Point, e.polyline.len);
    for (e.polyline, poly) |pt, *out| out.* = off.point(pt);
    var out = e;
    out.polyline = poly;
    out.label_left_of_run = false;
    return out;
}

fn translateRail(arena: std.mem.Allocator, rail: sketch.Rail, off: Offset) error{OutOfMemory}!sketch.Rail {
    const stem = try arena.alloc(sketch.Point, rail.stem.len);
    for (rail.stem, stem) |pt, *out| out.* = off.point(pt);
    const taps = try arena.alloc(sketch.Tap, rail.taps.len);
    for (rail.taps, taps) |tap, *out| {
        out.* = tap;
        out.at = off.point(tap.at);
        out.landing = off.point(tap.landing);
    }
    var out = rail;
    out.stem = stem;
    out.taps = taps;
    out.crossbar = .{ off.point(rail.crossbar[0]), off.point(rail.crossbar[1]) };
    return out;
}
