const std = @import("std");
const kit = @import("kit_test.zig");

pub fn rows(items: anytype, comptime fields: []const u8) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(kit.arena());
    for (items, 0..) |item, i| {
        if (i != 0) try out.writer.writeAll("; ");
        comptime var names = std.mem.tokenizeScalar(u8, fields, ' ');
        comptime var sep: []const u8 = "";
        inline while (comptime names.next()) |name| {
            if (comptime std.mem.eql(u8, name, "|")) {
                sep = "|";
            } else {
                try out.writer.writeAll(sep);
                sep = " ";
                try show(&out.writer, @field(item, name));
            }
        }
    }
    return out.written();
}

pub fn expectRows(want: []const u8, items: anytype, comptime fields: []const u8) !void {
    try std.testing.expectEqualStrings(want, try rows(items, fields));
}

pub fn expectText(want: []const u8, v: anytype) !void {
    var out: std.Io.Writer.Allocating = .init(kit.arena());
    try show(&out.writer, v);
    try std.testing.expectEqualStrings(want, out.written());
}

pub fn show(w: *std.Io.Writer, v: anytype) !void {
    const T = @TypeOf(v);
    switch (@typeInfo(T)) {
        .optional => if (v) |x| try show(w, x) else try w.writeByte('-'),
        .@"enum" => try w.writeAll(@tagName(v)),
        .int, .bool => try w.print("{}", .{v}),
        .pointer => if (T == []const u8) {
            for (v) |c| if (c == '\n') try w.writeAll("↵") else try w.writeByte(c);
        } else {
            try w.writeByte('[');
            for (v, 0..) |x, i| {
                if (i != 0) try w.writeByte(',');
                try show(w, x);
            }
            try w.writeByte(']');
        },
        .@"struct" => |s| if (@hasField(T, "items")) try show(w, v.items) else if (@hasField(T, "r")) {
            try w.print("#{x:0>2}{x:0>2}{x:0>2}", .{ v.r, v.g, v.b });
        } else inline for (s.field_names, 0..) |name, i| {
            if (i != 0) try w.writeByte('/');
            try show(w, @field(v, name));
        },
        else => try w.print("{any}", .{v}),
    }
}
