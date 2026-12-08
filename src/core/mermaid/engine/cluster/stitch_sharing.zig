const std = @import("std");
const sketch = @import("../sketch.zig");
const sketch_ports = @import("../sketch_ports.zig");
const ledger = @import("../base/ledger.zig");
const bundle_mod = @import("../base/bundle.zig");
const sharing_mod = @import("../base/sharing.zig");
const bridge_bundle_sets = @import("bridge_bundle_sets.zig");
const bridge_claims = @import("bridge_claims.zig");
const stitch_rails = @import("stitch_rails.zig");
const rail_star = @import("../base/rail_star.zig");
const Final = @import("final_scene.zig").Final;

/// `stand_ins` are the names of the part's pre-stitching edges: the joined drawing holds no
/// edge of theirs, so the part's joins about them are left out.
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
        const j = piece.bundles;
        const jid_base: ledger.SelectedBundleId = @intCast(selected.items.len);
        for (j.selected_bundles) |sel| {
            var members: std.ArrayListUnmanaged(ledger.EdgeId) = .empty;
            for (sel.members) |m| if (!piece.names(m)) try members.append(a, m);
            try selected.append(a, .{
                .id = sel.id + jid_base,
                .candidate_bundle = sel.candidate_bundle,
                .members = try members.toOwnedSlice(a),
            });
        }
        for (j.memberships) |m| {
            if (piece.names(m.edge)) continue;
            try memberships.append(a, .{
                .edge = m.edge,
                .source = shiftDisposition(m.source, jid_base),
                .target = shiftDisposition(m.target, jid_base),
            });
        }
        for (j.discharged) |e| if (!piece.names(e)) try discharged.append(a, e);
    }

    return .{
        .selected_bundles = try selected.toOwnedSlice(a),
        .memberships = try memberships.toOwnedSlice(a),
        .discharged = try discharged.toOwnedSlice(a),
    };
}

fn shiftDisposition(d: ?ledger.MembershipDisposition, jid_base: ledger.SelectedBundleId) ?ledger.MembershipDisposition {
    const disp = d orelse return null;
    return switch (disp) {
        .selected => |jid| .{ .selected = jid + jid_base },
        .independent => disp,
    };
}

pub fn finalize(
    arena: std.mem.Allocator,
    fin: Final,
    child_claims: []const []const rail_star.RailClaim,
    inherited_structural: []const bundle_mod.Bundle,
    realized: ledger.RealizedBundles,
) error{OutOfMemory}!sharing_mod.Sharing {
    const outer_sets = try bridge_bundle_sets.rebuildOuterSets(arena, fin);
    const structural = try bundle_mod.concatBundles(arena, inherited_structural, outer_sets);
    const transported = try stitch_rails.transport(arena, fin.sr, child_claims, fin.outer);
    return .{
        .realized = realized,
        .bundles = try withoutPrivateShares(arena, fin, try sketch_ports.rebuildFinalPortShares(arena, structural, fin.paths, fin.rails)),
        .claims = try bridge_claims.rebuild(arena, fin, transported),
    };
}

/// The bundles less every port share a private crossing takes part in: its ink meeting other
/// ink is not licensed.
fn withoutPrivateShares(arena: std.mem.Allocator, fin: Final, bundles: []const bundle_mod.Bundle) error{OutOfMemory}![]const bundle_mod.Bundle {
    var kept: std.ArrayListUnmanaged(bundle_mod.Bundle) = .empty;
    for (bundles) |b| {
        if (b.origin == .port_share and anyPrivate(fin, b.members)) continue;
        try kept.append(arena, b);
    }
    return kept.toOwnedSlice(arena);
}

fn anyPrivate(fin: Final, members: []const sketch.EdgeId) bool {
    for (members) |m| for (fin.paths) |path| {
        if (path.id != m) continue;
        for (fin.sr.crossings) |c| if (c.private and c.id == path.origin) return true;
    };
    return false;
}

pub fn moveSet(
    arena: std.mem.Allocator,
    cs: bundle_mod.Bundle,
    dx: i32,
    dy: i32,
) error{OutOfMemory}!bundle_mod.Bundle {
    var cells: ?[]const bundle_mod.BundleCell = null;
    if (cs.cells) |list| cells = try translateCells(arena, list, dx, dy);
    var pairwise: ?[]const bundle_mod.PairCells = null;
    if (cs.pairwise) |list| {
        const moved = try arena.alloc(bundle_mod.PairCells, list.len);
        for (list, moved) |p, *out| out.* = .{ .a = p.a, .b = p.b, .cells = try translateCells(arena, p.cells, dx, dy) };
        pairwise = moved;
    }
    return .{ .origin = cs.origin, .members = try arena.dupe(sketch.EdgeId, cs.members), .cells = cells, .pairwise = pairwise };
}

fn translateCells(
    arena: std.mem.Allocator,
    cells: []const bundle_mod.BundleCell,
    dx: i32,
    dy: i32,
) error{OutOfMemory}![]const bundle_mod.BundleCell {
    const out = try arena.alloc(bundle_mod.BundleCell, cells.len);
    for (cells, 0..) |c, i| out[i] = .{ .x = c.x + dx, .y = c.y + dy };
    return out;
}
