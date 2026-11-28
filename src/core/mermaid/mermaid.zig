//! The mermaid API: one call renders any diagram source mercat draws.

const std = @import("std");
const detect = @import("detect.zig");
const flowchart = @import("flowchart/entry.zig");
const sequence = @import("sequence/render.zig");
const class = @import("class/render.zig");
const er = @import("er/render.zig");
const state = @import("state/render.zig");

pub const SubgraphEdges = @import("prim").SubgraphEdges;
pub const ColourRun = @import("prim").ColourRun;

pub const Options = struct {
    max_width: u32 = 120,
    subgraph_edges: SubgraphEdges = .bridge,
};

pub const Result = union(enum) {
    /// The drawing and its colour ranges, both allocated with the caller's allocator.
    drawn: struct { text: []const u8, runs: []const ColourRun = &.{} },
    /// Nothing drawn: the caller shows the source, under a `<PARSE ERROR: banner>` line when a
    /// banner is set (only flowchart failures carry one).
    not_drawn: struct { banner: ?[]const u8 = null },
};

pub fn render(allocator: std.mem.Allocator, source: []const u8, options: Options) Result {
    const kind = detect.Kind.fromSource(source);
    const fit = switch (kind) {
        .flowchart => return renderFlowchart(allocator, source, options),
        .sequence => sequence.render(allocator, source, options.max_width),
        .class_diagram => return renderClass(allocator, source, options),
        .er => er.render(allocator, source, options.max_width),
        .state => state.render(allocator, source, options.max_width),
        .unsupported => return .{ .not_drawn = .{} },
    } catch |err| {
        std.log.warn("mermaid: {s} diagram not drawn: {s}", .{ kindName(kind), @errorName(err) });
        return .{ .not_drawn = .{} };
    };
    return switch (fit) {
        .drawn => |text| .{ .drawn = .{ .text = text } },
        .too_wide => |width| blk: {
            std.log.warn("mermaid: {s} diagram not drawn: width {d} > budget {d}", .{ kindName(kind), width, options.max_width });
            break :blk .{ .not_drawn = .{} };
        },
    };
}

fn kindName(kind: detect.Kind) []const u8 {
    return switch (kind) {
        .sequence => "sequence",
        .er => "er",
        .state => "state",
        .flowchart, .class_diagram, .unsupported => unreachable,
    };
}

fn renderFlowchart(allocator: std.mem.Allocator, source: []const u8, options: Options) Result {
    const result = flowchart.render(allocator, source, pipelineOptions(options)) catch return .{ .not_drawn = .{} };
    return fromResult(result);
}

fn renderClass(allocator: std.mem.Allocator, source: []const u8, options: Options) Result {
    const result = class.render(allocator, source, pipelineOptions(options)) catch |err| {
        std.log.warn("mermaid: class diagram not drawn: {s}", .{@errorName(err)});
        return .{ .not_drawn = .{} };
    };
    return fromResult(result);
}

fn pipelineOptions(options: Options) flowchart.RenderOptions {
    return .{ .max_width = options.max_width, .subgraph_edges = options.subgraph_edges };
}

fn fromResult(result: flowchart.RenderResult) Result {
    if (result.is_fallback) return .{ .not_drawn = .{ .banner = result.fallback_reason } };
    return .{ .drawn = .{ .text = result.output, .runs = result.runs } };
}

test "each kind over the budget reports its measured width, draws at that width, and draws nothing when empty" {
    const allocator = std.testing.allocator;
    const Fit = @import("shared/ladder.zig").Fit;
    const cases = .{
        .{ er.render, "erDiagram\n    CUSTOMER ||--o{ ORDER : places\n    ORDER ||--|{ LINE_ITEM : contains\n", "erDiagram\n" },
        .{ state.render, "stateDiagram-v2\n    [*] --> Idle\n    Idle --> Running : start\n    Running --> Idle : stop\n    Running --> [*]\n", "stateDiagram-v2\n" },
        .{ sequence.render, "sequenceDiagram\n    participant B as Browser\n    B->>S: POST /login with a long body\n    activate S\n    alt ok\n        S-->>B: 200 + token\n    end\n    deactivate S\n", "sequenceDiagram\n" },
    };
    inline for (cases) |case| {
        const render_kind = case[0];
        const width = (try render_kind(allocator, case[1], 0)).too_wide;
        try std.testing.expect(width > 0);
        try std.testing.expectEqual(Fit{ .too_wide = width }, try render_kind(allocator, case[1], width - 1));
        const fitted = try render_kind(allocator, case[1], width);
        defer allocator.free(fitted.drawn);
        try std.testing.expect(fitted.drawn.len > 0);
        try std.testing.expectEqualStrings("", (try render_kind(allocator, case[2], 0)).drawn);
    }
}
