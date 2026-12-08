const std = @import("std");
const Allocator = std.mem.Allocator;
const parse = @import("parse.zig");
const seq = @import("seq.zig");
const ladder = @import("../shared/ladder.zig");
const top_down = @import("tb.zig");
const left_right = @import("lr.zig");

pub const Rung = enum { top_down, left_right };

pub fn rungs(s: *const seq.Sequence) []const Rung {
    for (s.steps) |step| if (step == .note) return &.{.top_down};
    if (s.bars.len > 0 or s.frags.len > 0) return &.{.top_down};
    const direction = s.direction orelse return &.{ .top_down, .left_right };
    return if (direction == .LR) &.{.left_right} else &.{.top_down};
}

pub fn render(allocator: Allocator, source: []const u8, max_width: u32) !ladder.Fit {
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const sequence = try parse.parse(arena.allocator(), source);
    if (sequence.names.len == 0) return .{ .drawn = "" };
    return ladder.firstFit(rungs(&sequence), Painter{ .allocator = allocator, .sequence = &sequence }, max_width);
}

const Painter = struct {
    allocator: Allocator,
    sequence: *const seq.Sequence,

    pub fn draw(self: Painter, rung: Rung, max_width: u32) !ladder.Fit {
        return switch (rung) {
            .top_down => top_down.render(self.allocator, self.sequence, max_width),
            .left_right => left_right.render(self.allocator, self.sequence, max_width),
        };
    }
};

test {
    _ = @import("sequence_test.zig");
}
