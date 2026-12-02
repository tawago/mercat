const std = @import("std");
const sketch = @import("../sketch.zig");
const rail_star = @import("../base/rail_star.zig");
const split_mod = @import("split.zig");
const edge_ends = @import("edge_ends.zig");
const Final = @import("final_scene.zig").Final;

/// The claims the parts made, by where they came from: the outer part's claims may name
/// pre-stitching edges.
pub const Transported = struct {
    children: []const rail_star.RailClaim,
    outer: []const rail_star.RailClaim,
};

pub fn transport(
    arena: std.mem.Allocator,
    sr: split_mod.SplitResult,
    child_claims: []const []const rail_star.RailClaim,
    outer: sketch.Sketch,
) error{OutOfMemory}!Transported {
    var children: std.ArrayListUnmanaged(rail_star.RailClaim) = .empty;
    for (child_claims) |claims| for (claims) |claim| try appendClaim(arena, &children, claim, null);
    var outer_claims: std.ArrayListUnmanaged(rail_star.RailClaim) = .empty;
    for (outer.sharing.claims) |claim| try appendClaim(arena, &outer_claims, claim, .{ .sr = sr, .outer = outer });
    return .{ .children = try children.toOwnedSlice(arena), .outer = try outer_claims.toOwnedSlice(arena) };
}

const OuterPending = struct {
    sr: split_mod.SplitResult,
    outer: sketch.Sketch,
};

fn appendClaim(
    arena: std.mem.Allocator,
    out: *std.ArrayListUnmanaged(rail_star.RailClaim),
    claim: rail_star.RailClaim,
    pending: ?OuterPending,
) error{OutOfMemory}!void {
    const members = try arena.alloc(rail_star.RailClaimMember, claim.members.len);
    for (claim.members, members) |member, *copy| {
        copy.* = member;
        const outer = pending orelse continue;
        const dropped = droppedEnds(outer.sr, outer.outer, member.edge);
        inline for ([2]rail_star.Endpoint{ .source, .target }) |end| {
            const i = end.index();
            if (member.endpoints[i]) |n| if (outer.sr.isSuper(n)) {
                copy.endpoints[i] = null;
            };
            if (member.sites[i]) |site| if (outer.sr.isSuper(site.node)) {
                copy.sites[i] = null;
            };
            if (dropped[i]) {
                copy.endpoints[i] = null;
                copy.sites[i] = null;
            }
        }
    }
    try out.append(arena, .{
        .id = @intCast(out.items.len + 1),
        .polarity = claim.polarity,
        .members = members,
    });
}

fn droppedEnds(sr: split_mod.SplitResult, outer: sketch.Sketch, edge: sketch.EdgeId) [2]bool {
    const ends = edge_ends.find(outer.edges, outer.rails, edge) orelse return .{ false, false };
    return .{ sr.isSuper(ends.from), sr.isSuper(ends.to) };
}

pub fn finalMember(fin: Final, edge: sketch.EdgeId, pivot_end: rail_star.Endpoint) ?rail_star.RailClaimMember {
    for (fin.paths) |path| {
        if (path.id != edge) continue;
        const ends = edge_ends.ofPath(path);
        return .{
            .edge = edge,
            .endpoints = .{ ends.from, ends.to },
            .sites = .{ siteFromPort(path.port_from, path.from), siteFromPort(path.port_to, path.to) },
            .arrows = ends.arrows,
            .kind = ends.kind,
            .pivot_end = pivot_end,
        };
    }
    for (fin.rails) |rail| {
        for (rail.taps) |tap| {
            if (tap.edge != edge or rail.stem.len == 0) continue;
            const ends = edge_ends.ofTap(rail, tap);
            const fan_in = edge_ends.isFanIn(rail);
            return .{
                .edge = edge,
                .endpoints = .{ ends.from, ends.to },
                .sites = .{
                    siteFromPoint(fin.placements, ends.from, if (fan_in) tap.landing else rail.stem[0]),
                    siteFromPoint(fin.placements, ends.to, if (fan_in) rail.stem[0] else tap.landing),
                },
                .arrows = ends.arrows,
                .kind = ends.kind,
                .pivot_end = pivot_end,
            };
        }
    }
    return null;
}

fn siteFromPort(port: sketch.Port, node: sketch.NodeId) ?rail_star.AttachmentSite {
    if (port.node != node) return null;
    return .{ .node = node, .side = port.side, .offset = port.offset };
}

fn siteFromPoint(placements: []const sketch.NodePlacement, node: sketch.NodeId, point: sketch.Point) ?rail_star.AttachmentSite {
    for (placements) |placement| {
        if (placement.id != node) continue;
        const rect = placement.rect;
        if (point.y == rect.y and point.x >= rect.x and point.x < rect.right())
            return .{ .node = node, .side = .north, .offset = @intCast(point.x - rect.x) };
        if (point.y == rect.bottom() - 1 and point.x >= rect.x and point.x < rect.right())
            return .{ .node = node, .side = .south, .offset = @intCast(point.x - rect.x) };
        if (point.x == rect.x and point.y >= rect.y and point.y < rect.bottom())
            return .{ .node = node, .side = .west, .offset = @intCast(point.y - rect.y) };
        if (point.x == rect.right() - 1 and point.y >= rect.y and point.y < rect.bottom())
            return .{ .node = node, .side = .east, .offset = @intCast(point.y - rect.y) };
        return null;
    }
    return null;
}

test "stitch rails:" {
    _ = @import("stitch_rails_test.zig");
}
