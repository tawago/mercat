const std = @import("std");
const sg = @import("../sem_graph.zig");

/// The names a cluster-free part holds, in the order the part lays them out.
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

/// One past the largest node name of `nodes`: the length of a dense map keyed by name.
pub fn nameSpan(nodes: []const sg.Node) usize {
    var span: usize = 0;
    for (nodes) |n| span = @max(span, @as(usize, n.id) + 1);
    return span;
}
