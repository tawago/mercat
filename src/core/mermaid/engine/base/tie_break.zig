const std = @import("std");
const ledger = @import("ledger.zig");

const Order = std.math.Order;

// test: "edge kind and arrow ordinals are pinned"
pub fn edgeKindOrdinal(kind: anytype) u8 {
    return @intFromEnum(kind);
}

pub fn arrowEndOrdinal(arrow: anytype) u8 {
    return @intFromEnum(arrow);
}

pub fn nodeKeyOrder(a: []const u8, b: []const u8) Order {
    return std.mem.order(u8, a, b);
}

pub fn labelOrder(a: ?[]const u8, b: ?[]const u8) Order {
    const av = a orelse return if (b == null) .eq else .lt;
    return std.mem.order(u8, av, b orelse return .gt);
}

pub const EdgeKey = struct { from: []const u8, to: []const u8, kind: u8, arrow_from: u8, arrow_to: u8, label: ?[]const u8 };

pub fn edgeKeyOrder(a: EdgeKey, b: EdgeKey) Order {
    return first(&.{ nodeKeyOrder(a.from, b.from), nodeKeyOrder(a.to, b.to), styleOrder(a, b) });
}

pub const AttachmentKey = struct { opposite: []const u8, endpoint_side: ledger.EndpointSide, kind: u8, arrow_from: u8, arrow_to: u8, label: ?[]const u8 };

pub fn attachmentKeyOrder(a: AttachmentKey, b: AttachmentKey) Order {
    return first(&.{ nodeKeyOrder(a.opposite, b.opposite), std.math.order(@intFromEnum(a.endpoint_side), @intFromEnum(b.endpoint_side)), styleOrder(a, b) });
}

fn styleOrder(a: anytype, b: @TypeOf(a)) Order {
    return first(&.{ std.math.order(a.kind, b.kind), std.math.order(a.arrow_from, b.arrow_from), std.math.order(a.arrow_to, b.arrow_to), labelOrder(a.label, b.label) });
}

fn first(orders: []const Order) Order {
    for (orders) |o| if (o != .eq) return o;
    return .eq;
}
