const std = @import("std");

pub const Fit = union(enum) { drawn: []const u8, too_wide: u32 };

pub fn firstFit(rungs: anytype, painter: anytype, max_width: u32) !Fit {
    std.debug.assert(rungs.len > 0);
    var narrowest: u32 = std.math.maxInt(u32);
    for (rungs) |rung| {
        switch (try painter.draw(rung, max_width)) {
            .drawn => |text| return .{ .drawn = text },
            .too_wide => |width| narrowest = @min(narrowest, width),
        }
    }
    return .{ .too_wide = narrowest };
}

test "the first rung that draws wins; when none does, the narrowest width any rung needed" {
    const Painter = struct {
        calls: *u32,

        pub fn draw(self: @This(), need: u32, max_width: u32) !Fit {
            self.calls.* += 1;
            return if (need <= max_width) .{ .drawn = "ok" } else .{ .too_wide = need };
        }
    };
    var calls: u32 = 0;
    try std.testing.expectEqualStrings("ok", (try firstFit(&[_]u32{ 90, 50, 40, 30 }, Painter{ .calls = &calls }, 60)).drawn);
    try std.testing.expectEqual(2, calls);
    try std.testing.expectEqual(Fit{ .too_wide = 70 }, try firstFit(&[_]u32{ 90, 70, 80 }, Painter{ .calls = &calls }, 60));
    try std.testing.expectEqual(5, calls);
}
