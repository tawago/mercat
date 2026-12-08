const std = @import("std");
pub const LaneClaim = struct { lo: u32, hi: u32, base: i32 };

pub const Assignment = struct {
    lane_of: []u32,
    lane_pos: []i32,

    pub fn posOf(self: Assignment, i: usize) i32 {
        return self.lane_pos[self.lane_of[i]];
    }

    pub fn deinit(self: *Assignment, a: std.mem.Allocator) void {
        a.free(self.lane_of);
        a.free(self.lane_pos);
    }
};

pub fn assign(a: std.mem.Allocator, claims: []const LaneClaim, stack_gap: i32) error{OutOfMemory}!Assignment {
    const lane_of = try a.alloc(u32, claims.len);
    errdefer a.free(lane_of);
    var bases: std.ArrayListUnmanaged(i32) = .empty;
    defer bases.deinit(a);
    for (claims, 0..) |c, i| {
        var lane: u32 = 0;
        while (lane < bases.items.len) : (lane += 1) {
            const taken = for (claims[0..i], lane_of[0..i]) |m, held| {
                if (held == lane and c.hi >= m.lo and c.lo <= m.hi) break true;
            } else false;
            if (!taken) break;
        }
        if (lane == bases.items.len) try bases.append(a, c.base);
        bases.items[lane] = @max(bases.items[lane], c.base);
        lane_of[i] = lane;
    }
    const lane_pos = try a.alloc(i32, bases.items.len);
    for (bases.items, lane_pos, 0..) |base, *pos, lane| pos.* = if (lane > 0 and base <= lane_pos[lane - 1]) lane_pos[lane - 1] + stack_gap else base;
    return .{ .lane_of = lane_of, .lane_pos = lane_pos };
}
