const std = @import("std");
const sg = @import("../sem_graph.zig");

pub const PartIndex = struct {
    names: []const sg.NodeId = &.{},

    pub fn slotOf(self: PartIndex, name: sg.NodeId) ?u32 {
        const i = std.mem.indexOfScalar(sg.NodeId, self.names, name) orelse return null;
        return @intCast(i);
    }

    pub fn holds(self: PartIndex, name: sg.NodeId) bool {
        return self.slotOf(name) != null;
    }
};

pub fn nameSpan(nodes: []const sg.Node) usize {
    var span: usize = 0;
    for (nodes) |n| span = @max(span, @as(usize, n.id) + 1);
    return span;
}
