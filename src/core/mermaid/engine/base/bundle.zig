const std = @import("std");

const EdgeId = u32;

pub const BundleOrigin = enum {
    selected_bundle,
    fan_rail,
    port_share,
};

pub const Bundle = struct {
    origin: BundleOrigin,
    members: []const EdgeId,
    cells: ?[]const BundleCell = null,
    pairwise: ?[]const PairCells = null,
};

pub const PairCells = struct {
    a: EdgeId,
    b: EdgeId,
    cells: []const BundleCell,
};

pub const BundleCell = @import("prim").Point;

pub fn concatBundles(allocator: std.mem.Allocator, head: []const Bundle, tail: []const Bundle) error{OutOfMemory}![]const Bundle {
    if (tail.len == 0) return head;
    if (head.len == 0) return tail;
    const out = try allocator.alloc(Bundle, head.len + tail.len);
    @memcpy(out[0..head.len], head);
    @memcpy(out[head.len..], tail);
    return out;
}

pub fn bundleMembersAt(sets: []const Bundle, first: EdgeId, second: EdgeId, at: ?BundleCell) bool {
    for (sets) |set| {
        if (std.mem.indexOfScalar(EdgeId, set.members, first) == null or std.mem.indexOfScalar(EdgeId, set.members, second) == null) continue;
        const here = at orelse return true;
        const cells = if (set.pairwise) |pairs| pairCells(pairs, first, second) else set.cells orelse return true;
        for (cells) |c| if (c.x == here.x and c.y == here.y) return true;
    }
    return false;
}

fn pairCells(pairs: []const PairCells, a: EdgeId, b: EdgeId) []const BundleCell {
    for (pairs) |p| if ((p.a == a and p.b == b) or (p.a == b and p.b == a)) return p.cells;
    return &.{};
}
