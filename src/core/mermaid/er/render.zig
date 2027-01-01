const std = @import("std");
const prim = @import("prim");
const engine = @import("../engine/render.zig");
const parse = @import("parse.zig");
const graph = @import("graph.zig");

pub fn render(allocator: std.mem.Allocator, source: []const u8, options: engine.RenderOptions) !engine.RenderResult {
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const aa = arena.allocator();

    const d = try parse.parse(aa, source);
    if (d.entities.items.len == 0) {
        std.log.warn("mermaid: er diagram declares no entities", .{});
        const reason: ?[]const u8 = if (d.unread.items.len + d.to_groups.items.len == 0) null else "no entity could be read";
        return .{ .output = source, .width = 0, .height = 0, .is_fallback = true, .fallback_reason = reason };
    }
    if (d.styling_ignored > 0) std.log.warn("mermaid: er diagram styling is not drawn ({d} statement(s))", .{d.styling_ignored});

    var lost: std.Io.Writer.Allocating = .init(aa);
    try writeUndrawn(&lost.writer, aa, &d);
    var own = std.mem.tokenizeScalar(u8, lost.written(), '\n');
    while (own.next()) |line| std.log.warn("mermaid: er diagram: {s}", .{line});

    var inner = options;
    inner.lost = &lost.writer;
    var result = try engine.renderGraph(allocator, try graph.build(aa, &d), inner);
    if (result.is_fallback) {
        result.output = source;
        return result;
    }
    const drawing = result.output;
    defer allocator.free(drawing);
    result.output = try withNotes(allocator, aa, drawing, lost.written(), options.max_width);
    return result;
}

/// What the diagram's text says that its drawing will not, one line each.
fn writeUndrawn(w: *std.Io.Writer, aa: std.mem.Allocator, d: *const parse.Diagram) !void {
    for (d.unread.items) |line| try w.print("not understood, not drawn: {s}\n", .{line});
    for (d.to_groups.items) |line| try w.print("a relationship to a subgraph is not drawn: {s}\n", .{line});
    if (d.unclosed) |id| try w.print("the attributes of {s} have no closing '}}'; every line after its '{{' is read as one\n", .{id});
    for (try graph.drawnGroups(aa, d), d.groups.items) |id, g| if (id == null) try w.print("subgraph {s} holds no entity and is not drawn\n", .{g.title});
}

/// The drawing without blank rows around it, then each lost part in brackets beneath.
fn withNotes(allocator: std.mem.Allocator, aa: std.mem.Allocator, drawing: []const u8, lost: []const u8, max_width: u32) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    const first = std.mem.indexOfNone(u8, drawing, " \n") orelse 0;
    const row = if (std.mem.lastIndexOfScalar(u8, drawing[0..first], '\n')) |at| at + 1 else 0;
    try out.appendSlice(allocator, std.mem.trimEnd(u8, drawing[row..], " \n"));
    var notes = std.mem.tokenizeScalar(u8, lost, '\n');
    if (notes.peek() != null) try out.append(allocator, '\n');
    while (notes.next()) |note| {
        for (try prim.wrapToWidth(aa, try std.fmt.allocPrint(aa, "[{s}]", .{note}), max_width)) |line| {
            try out.append(allocator, '\n');
            try out.appendSlice(allocator, line);
        }
    }
    return out.toOwnedSlice(allocator);
}

test {
    _ = @import("parse_test.zig");
    _ = @import("draw_test.zig");
}
