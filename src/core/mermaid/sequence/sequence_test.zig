const std = @import("std");
const unicode = @import("unicode");
const kit = @import("../kit_test.zig");
const parse = @import("parse.zig");
const seq = @import("seq.zig");
const text = @import("text.zig");
const ink = @import("ink.zig");
const tb_rows = @import("tb_rows.zig");
const tb_columns = @import("tb_columns.zig");
const render = @import("render.zig");

const testing = std.testing;
const expect = testing.expect;
const expectEqual = testing.expectEqual;

const piercing = "participant B as Browser\nparticipant S as Server\nparticipant D as Database\nB->>S: POST /login\nactivate S\nS->>D: find user\nD-->>S: user row\nalt password ok\nS-->>B: 200 + token\nB-->>S: hehe\nactivate B\nB-->>S: hahaha\ndeactivate B\nB-->>D: aaa\nelse bad password\nS-->>B: 401\nend\ndeactivate S";
const inner_span = "participant A\nparticipant B\nparticipant C\nparticipant D\nA->>B: start\ncritical only B and C\nB->>C: lock\nC-->>B: locked\nend\nB->>D: done";
const wide_self = "participant P as Sender\nparticipant API as Ingest endpoint\nparticipant DB as DataStore\nparticipant W as Worker\nP->>API: Signed request\nAPI->>API: Validate signature and size/schema limits\nAPI->>DB: Transaction: dedupe + minimized record + event + task\nAPI-->>P: Acknowledge\nW->>DB: Lease task\nW->>P: Fetch authoritative current value when needed\nW->>DB: Commit normalized value + Domain event";
const every_kind = "A->B: solid line\nA-->B: dashed line\nA->>B: solid arrow\nA-->>B: dashed arrow\nA-xB: lost solid\nA--xB: lost dashed\nA-)B: async solid\nA--)B: async dashed";
const long_names = "participant FE as Frontend Web Application\nparticipant BE as BackendForFrontendService\nparticipant DB as Primary Database Cluster\nFE->>BE: fetch dashboard\nBE->>DB: query widgets\nDB-->>BE: rows\nBE-->>FE: dashboard json";
const one_wide_label = "participant U as User\nparticipant API\nU->>API: upload a very large file with a long descriptive message\nAPI-->>U: done";
const six = "participant Client\nparticipant Gateway\nparticipant Auth\nparticipant Users\nparticipant Billing\nparticipant Audit\nClient->>Gateway: request\n";
const busy_notes = "participant A\nparticipant B\nparticipant C\nA->>+B: go\nB->>B: think it over\nNote over B: busy here\nNote over A,B: both of them\nNote over B,C: the other two\nNote right of B: right\nNote left of B: left\nB-->>-A: back";
const three = "direction LR\nparticipant A\nparticipant B\nparticipant C\nA->>B: one\nB->>C: two\nC-->>A: three";
const crowded = "direction LR\nparticipant Client\nparticipant Gateway\nparticipant Auth\nClient->>Gateway: request\nGateway->>Auth: verify\nAuth-->>Gateway: ok\nClient->>Auth: done";
const every_kind_lr = "direction LR\nA->B: a\nA-->B: b\nA->>B: c\nA-->>B: d\nA-xB: e\nA--xB: f\nA-)B: g\nA--)B: h\nB->>B: again";

fn src(body: []const u8) []const u8 {
    return std.mem.concat(kit.arena(), u8, &.{ "sequenceDiagram\n", body }) catch unreachable;
}

fn parsed(body: []const u8) !seq.Sequence {
    return parse.parse(kit.arena(), src(body));
}

fn shape(s: seq.Sequence) ![]const u8 {
    const out = try kit.arena().alloc(u8, s.items.len);
    for (s.items, out) |item, *c| c.* = switch (item) {
        .step => |ix| if (s.steps[ix] == .note) 'n' else 'm',
        .side => |side| if (side.operand == 0) '[' else '|',
        .close => ']',
        .engage => '+',
        .release => '-',
    };
    return out;
}

const Stages = struct { s: seq.Sequence, texts: text.Texts, rows: tb_rows.Rows, layout: tb_columns.Layout };

fn stages(body: []const u8, margin: u32) !Stages {
    const s = try parsed(body);
    const texts = try text.Texts.init(kit.arena(), s.texts);
    const rows = try tb_rows.build(kit.arena(), &s, &texts);
    return .{ .s = s, .texts = texts, .rows = rows, .layout = try tb_columns.place(kit.arena(), &s, &texts, &rows, margin) };
}

fn need(body: []const u8) !u32 {
    return (try render.render(kit.arena(), src(body), 0)).too_wide;
}

fn drawn(body: []const u8, width: u32) ![]const u8 {
    const fit = try render.render(kit.arena(), src(body), width);
    return if (fit == .drawn) fit.drawn else error.TooWide;
}

fn has(haystack: []const u8, needle: []const u8) bool {
    return std.mem.indexOf(u8, haystack, needle) != null;
}

fn expectAll(haystack: []const u8, needles: []const []const u8) !void {
    for (needles) |needle| try expect(has(haystack, needle));
}

fn expectTexts(want: []const []const u8, s: seq.Sequence) !void {
    try expectEqual(want.len, s.texts.len);
    for (want, s.texts) |w, got| try testing.expectEqualStrings(w, got);
}

test "parse simple sequence diagram with a self message and a direction" {
    defer @import("../kit_test.zig").reset();
    const s = try parsed("direction LR\nAlice->>Bob: Hello Bob\nBob-->>Alice: Hi Alice\nAlice->>Alice: Talk to self");
    try expectEqual(.LR, s.direction.?);
    try expectTexts(&.{ "Alice", "Bob", "Hello Bob", "Hi Alice", "Talk to self" }, s);
    try expectEqual(seq.Step{ .message = .{ .from = 0, .to = 1, .kind = .{ .dashed = false, .head = .arrow }, .label = 2 } }, s.steps[0]);
    try expectEqual(seq.Step{ .message = .{ .from = 1, .to = 0, .kind = .{ .dashed = true, .head = .arrow }, .label = 3 } }, s.steps[1]);
    try expectEqual(s.steps[2].message.from, s.steps[2].message.to);
}

test "parse sequence with explicit participants and every arrow type" {
    defer @import("../kit_test.zig").reset();
    const s = try parsed("participant A as Alice\nparticipant B as Bob\nA->>B: Hello");
    try expectTexts(&.{ "Alice", "Bob", "Hello" }, s);
    try testing.expectEqualSlices(seq.TextIx, &.{ 0, 1 }, s.names);
    inline for (.{ .{ "->>", false, .arrow }, .{ "-->>", true, .arrow }, .{ "->", false, .line }, .{ "-->", true, .line }, .{ "-x", false, .cross }, .{ "--x", true, .cross }, .{ "-)", false, .open }, .{ "--)", true, .open } }) |case| {
        try expectEqual(seq.Arrow{ .dashed = case[1], .head = case[2] }, (try parsed("A" ++ case[0] ++ "B: x")).steps[0].message.kind);
    }
}

test "a typed participant is named by its as text, then the alias in its data, then its id; unclosed data costs no later line" {
    defer @import("../kit_test.zig").reset();
    inline for (.{
        .{ "participant M@{ \"type\": \"database\" } as Metadata", "Metadata" },
        .{ "actor M@{ type: queue } as \"Meta data\"", "Meta data" },
        .{ "participant M@{\n  \"type\": \"database\"\n} as Metadata", "Metadata" },
        .{ "participant M@{ \"type\": \"database\", \"alias\": \"Meta, data\" }", "Meta, data" },
        .{ "participant M@{\n  type: database\n  alias: Meta data\n}", "Meta data" },
        .{ "participant M@{ alias: Inner } as Outer", "Outer" },
        .{ "participant M@{ \"type\": \"alias\" }", "M" },
        .{ "participant M@{}", "M" },
        .{ "participant M@{ \"type\": \"database\"", "M" },
    }) |case| try expectTexts(&.{ case[1], "A", "read" }, try parsed(case[0] ++ "\nA->>M: read"));
}

test "parse sequence diagram with notes" {
    defer @import("../kit_test.zig").reset();
    const s = try parsed("Alice->>Bob: Hello\nNote right of Bob: Bob thinks\nBob-->>Alice: Hi\nNote over Alice,Bob: They greet");
    try testing.expectEqualStrings("mnmn", try shape(s));
    try expectEqual(seq.Step{ .note = .{ .position = .right_of, .first = 1, .last = 1, .text = 3 } }, s.steps[1]);
    try expectEqual(seq.Step{ .note = .{ .position = .over, .first = 0, .last = 1, .text = 5 } }, s.steps[3]);
    try expectTexts(&.{ "Alice", "Bob", "Hello", "Bob thinks", "Hi", "They greet" }, s);
}

test "fragments nest as the source nests them, and operands keep declared order" {
    defer @import("../kit_test.zig").reset();
    const s = try parsed("loop every batch\nA->>B: send\nalt room\nB->>C: enqueue\nelse full\nB-->>A: retry\nend\nend");
    try testing.expectEqualStrings("[m[m|m]]", try shape(s));
    try expectEqual(.{ .loop, .alt }, .{ s.frags[0].kind, s.frags[1].kind });
    try expectTexts(&.{ "A", "B", "C", "[every batch]", "send", "[room]", "enqueue", "[full]", "retry" }, s);
    try expectEqual(.{ 3, 7 }, .{ s.frags[0].guards[0].?, s.frags[1].guards[1].? });
}

test "a rect's end never closes its parent, a stray end is ignored, and end of input closes every fragment" {
    defer @import("../kit_test.zig").reset();
    const s = try parsed("end\nopt maybe\nrect rgb(0, 0, 0)\nA->>B: inside\nend\nA->>B: still inside\npar one\nA->>B: x\nand two\nelse not a divider here\nA->>C: y");
    try testing.expectEqualStrings("[mm[m|m]]", try shape(s));
    try expectEqual(.par, s.frags[1].kind);
}

test "the plus shorthand activates the receiver and the minus shorthand deactivates the sender, after the message" {
    defer @import("../kit_test.zig").reset();
    const s = try parsed("A->>+B: call\nB-->>-A: back\nA-)B: async\nA--)B: async dashed");
    try testing.expectEqualStrings("m+m-mm", try shape(s));
    try testing.expectEqualSlices(seq.Bar, &.{.{ .part = 1, .first = 0, .depth = 1, .joined = false, .engage = 1, .release = 3 }}, s.bars);
    try expectEqual(2, s.names.len);
}

test "the plus shorthand activates its own message; nested bars of one participant rank by depth" {
    defer @import("../kit_test.zig").reset();
    const s = try parsed("C->>+S: request\nS->>+S: validate\nS-->>-S: valid\nS-->>-C: response");
    try testing.expectEqualStrings("m+m+m-m-", try shape(s));
    try testing.expectEqualSlices(seq.Bar, &.{ .{ .part = 1, .first = 0, .depth = 1, .joined = false, .engage = 1, .release = 7 }, .{ .part = 1, .first = 1, .depth = 2, .joined = false, .engage = 3, .release = 5 } }, s.bars);
}

test "an activation starts at the message after which the source declares it and ends at the message before its deactivate" {
    defer @import("../kit_test.zig").reset();
    const s = try parsed("A->>B: one\nactivate B\nB->>C: two\nC-->>B: three\ndeactivate B\nB-->>A: four");
    try testing.expectEqualStrings("m+mm-m", try shape(s));
    try testing.expectEqualSlices(seq.Bar, &.{.{ .part = 1, .first = 0, .depth = 1, .joined = false, .engage = 1, .release = 4 }}, s.bars);
}

test "an unmatched deactivate is ignored and an unclosed bar ends at the last step" {
    defer @import("../kit_test.zig").reset();
    const s = try parsed("A->>B: one\ndeactivate A\nactivate B\nB->>A: two\nNote over A: end");
    try testing.expectEqualStrings("m+mn-", try shape(s));
    try testing.expectEqualSlices(seq.Bar, &.{.{ .part = 1, .first = 0, .depth = 1, .joined = false, .engage = 1, .release = 4 }}, s.bars);
}

test "a fragment spans exactly the participants its messages touch, nested fragments included" {
    defer @import("../kit_test.zig").reset();
    const s = try parsed("participant A\nparticipant B\nparticipant C\nparticipant D\nA->>B: start\nloop outer\nB->>B: think\nalt inner\nB->>C: lock\nelse other\nC-->>B: locked\nend\nend\nB->>D: done");
    try testing.expectEqualStrings("m[m[m|m]]m", try shape(s));
    try expectEqual(.{ 1, 2, 0 }, .{ s.frags[0].lo, s.frags[0].hi, s.frags[1].parent.? });
    try testing.expectEqualStrings("[other]", s.texts[s.frags[1].guards[1].?]);
}

test "the flip comes after the top-down degradations and never happens with activations, fragments or notes" {
    defer @import("../kit_test.zig").reset();
    try testing.expectEqualSlices(render.Rung, &.{ .top_down, .left_right }, render.rungs(&try parsed("A->>B: x")));
    try testing.expectEqualSlices(render.Rung, &.{.left_right}, render.rungs(&try parsed("direction LR\nA->>B: x")));
    try testing.expectEqualSlices(render.Rung, &.{.top_down}, render.rungs(&try parsed("direction TD\nA->>B: x")));
    inline for (.{ "", "direction TB\n", "direction TD\n", "direction BT\n", "direction RL\n", "direction LR\n" }) |direction| {
        inline for (.{ "activate A", "loop\nend", "Note over A: n" }) |top_down_only| {
            try testing.expectEqualSlices(render.Rung, &.{.top_down}, render.rungs(&try parsed(direction ++ "A->>B: x\n" ++ top_down_only)));
        }
    }
}

test "an illegal overwrite fails the drawing, and a cell off the canvas is its own failure" {
    defer @import("../kit_test.zig").reset();
    var grid = try ink.Ink.init(kit.arena(), 4, 1);
    try grid.put(1, 0, '┆', .lifeline);
    try grid.put(1, 0, '─', .stroke);
    try testing.expectError(error.InkConflict, grid.text(0, 0, .of("ab"), .label));
    try testing.expectError(error.OffCanvas, grid.put(4, 0, 'x', .label));
}

fn joined(texts: *const text.Texts, t: u32, sep: u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (texts.of(t), 0..) |line, i| {
        if (i > 0) try out.append(kit.arena(), sep);
        try out.appendSlice(kit.arena(), line.bytes);
    }
    return out.items;
}

test "a break splits the widest line at the space nearest its middle, the left one on a tie" {
    defer @import("../kit_test.zig").reset();
    var texts = try text.Texts.init(kit.arena(), &.{ "upload a very large file", "ab cd ef", "one<br>two words here", "nospace" });
    for ([_][]const u8{ "upload a very|large file", "ab|cd ef", "one|two words|here", "nospace" }, 0..) |want, t| {
        try expectEqual(t < 3, try texts.breakOnce(@intCast(t)));
        try testing.expectEqualStrings(want, try joined(&texts, @intCast(t), '|'));
    }
}

test "breaks repeat until the widest line has no space, and no word is ever split" {
    defer @import("../kit_test.zig").reset();
    var texts = try text.Texts.init(kit.arena(), &.{"Commit normalized value + Domain event"});
    while (try texts.breakOnce(0)) {}
    try expectEqual(10, texts.widest(0));
    try testing.expectEqualStrings("Commit normalized value + Domain event", try joined(&texts, 0, ' '));
}

test "an empty text has no lines; br tags force lines; widths are display columns" {
    defer @import("../kit_test.zig").reset();
    const texts = try text.Texts.init(kit.arena(), &.{ "", "a<br/>b", "日本 語" });
    try expectEqual(.{ 0, 2, 7 }, .{ texts.count(0), texts.count(1), texts.widest(2) });
}

const row_claims = [_]struct { []const u8, []const u8, []const u8, []const [2]u32 }{
    .{ "steps are label rows then the message line, contiguous, with one bare row after the boxes and after the last step", "A->>B: one\nB-->>A: two<br>lines\nA->>B", "BBB.lsllss.", &.{} },
    .{ "an activation runs from the line row of the message before its activate to the row added where its deactivate stands; a deactivate declared after end closes its bar below the bottom side, one declared inside closes it inside", piercing, "BBB.lslsls.[lslslstls|ls]t.", &.{ .{ 5, 25 }, .{ 15, 18 } } },
    .{ "a fragment top that follows a step gets one bare row above it", "A->>B: x\nloop\nA->>B: y\nend", "BBB.ls.[ls].", &.{} },
    .{ "an unlabeled message before an activate gets no extra row: the top sits on its line row", "A->>+B\nB-->>-A", "BBB.sst.", &.{.{ 4, 6 }} },
    .{ "an activate followed by a note starts on a row of its own under the message line", "A->>B: go\nactivate A\nactivate B\nNote over A,B: both\ndeactivate A\ndeactivate B", "BBB.ls.nnnt.", &.{ .{ 6, 10 }, .{ 6, 10 } } },
    .{ "an activate after another bar's deactivate starts on that bar's bottom row", "A->>B: go\nactivate B\nA->>B: more\ndeactivate B\nactivate C\nB->>C: on\ndeactivate C", "BBB.lslstlst.", &.{ .{ 5, 8 }, .{ 8, 11 } } },
    .{ "an activate before another bar's deactivate starts on the message line", "A->>B: go\nactivate B\nA->>B: more\nactivate C\ndeactivate B\nB->>C: on\ndeactivate C", "BBB.lslstlst.", &.{ .{ 5, 8 }, .{ 7, 11 } } },
    .{ "an activation with no step still takes two rows, after a message and after a fragment's top side", "A->>B: hi\nactivate B\ndeactivate B\nloop\nactivate A\ndeactivate A\nA->>B: again\nend", "BBB.lst.[ttls].", &.{ .{ 9, 10 }, .{ 5, 6 } } },
    .{ "a broken guard continues on the rows just below its side, and nested sides never share a row", "loop every single<br>minute\nopt maybe\nA->>B: ping\nend\nend", "BBB.[g[ls]].", &.{} },
    .{ "an activate before any message starts under one bare lifeline row", "activate A\nA->>B: hi\ndeactivate A", "BBB..lst.", &.{.{ 4, 7 }} },
    .{ "a nested bar starts under the message line and its outer bar ends below it", "activate S\nS->>C: a\nactivate S\nS->>C: b\ndeactivate S\ndeactivate S", "BBB..ls.lstt.", &.{ .{ 4, 11 }, .{ 7, 10 } } },
    .{ "overlapping bars share their top and bottom rows", "C->>S: request\nactivate S\nactivate S\nS-->>C: response\ndeactivate S\ndeactivate S", "BBB.lslst.", &.{ .{ 5, 8 }, .{ 5, 8 } } },
    .{ "an activate after a note before a fragment side starts on a row of its own inside the operand", "loop L\nNote over A: n\nactivate A\nend\nA->>B: y\ndeactivate A", "BBB.[nnn.]lst.", &.{.{ 8, 12 }} },
    .{ "an activate after a self-message starts on a row of its own under the return row", "A->>A: think\nactivate A\nA->>B: then\ndeactivate A", "BBB.lsr.lst.", &.{.{ 7, 10 }} },
    .{ "an activate after a message whose line passes its lifeline starts on the row under that line", "participant A\nparticipant B\nparticipant C\nC->>A: past B\nactivate B\nA->>B: next\ndeactivate B", "BBB.ls.lst.", &.{.{ 6, 9 }} },
};

test "rows: B box, . bare, l label, s message line, r self return, t bar tail, n note, [ | ] fragment sides, g guard continuation; bars as top and bottom rows" {
    defer @import("../kit_test.zig").reset();
    for (row_claims) |claim| {
        errdefer std.debug.print("row claim failed: {s}\n", .{claim[0]});
        const st = try stages(claim[1], 3);
        try testing.expectEqualStrings(claim[2], @ptrCast(st.rows.kinds));
        try testing.expectEqualSlices([2]u32, claim[3], st.rows.bars);
    }
}

test "a gap is its widest label plus the comfort margin on each side, and no wider" {
    defer @import("../kit_test.zig").reset();
    for ([_]u32{ 3, 2, 1 }) |m| {
        const st = try stages("participant A\nparticipant B\nA->>B: a label wider than the boxes", m);
        try expectEqual(1 + st.texts.widest(st.s.steps[0].message.label) + 2 * @as(i32, @intCast(m)), st.layout.x[1] - st.layout.x[0]);
    }
}

test "a label starts one comfort margin right of its gap's left participant ink" {
    defer @import("../kit_test.zig").reset();
    const l = (try stages(piercing, 3)).layout;
    try expectEqual(.{ l.x[0] + 4, l.x[1] + 1 + 1 + 3, l.x[0] + 4, l.x[0] + 1 + 1 + 3 }, .{ l.label_col[0], l.label_col[1], l.label_col[4], l.label_col[5] });
}

test "a label crossing several gaps takes the one with the most room, a tie going to the gap nearest the sender" {
    defer @import("../kit_test.zig").reset();
    const tie = (try stages("participant A\nparticipant B\nparticipant C\nA->>C: x\nC->>A: y", 3)).layout;
    try expectEqual(.{ 1, 2 }, .{ tie.label_gap[0], tie.label_gap[1] });
    const room = (try stages("participant A\nparticipant B\nparticipant C\nB->>C: a much wider label here\nA->>C: z", 3)).layout;
    try expectEqual(2, room.label_gap[1]);
}

test "a label's room is read with every other label in place" {
    defer @import("../kit_test.zig").reset();
    const l = (try stages("participant A\nparticipant B\nparticipant C\nparticipant D\nD->>B: a wider label\nA->>D: y", 3)).layout;
    try expectEqual(.{ 3, 3 }, .{ l.label_gap[0], l.label_gap[1] });
}

test "a gap fits half of each neighbouring box plus the columns between the boxes" {
    defer @import("../kit_test.zig").reset();
    const st = try stages("participant L as A rather long name\nparticipant R as Another long one\nL->>R: x", 3);
    try expectEqual(tb_columns.halves(st.texts.widest(0))[1] + 1 + tb_columns.box_gap + tb_columns.halves(st.texts.widest(1))[0], st.layout.x[1] - st.layout.x[0]);
}

test "a guard widens its gap first" {
    defer @import("../kit_test.zig").reset();
    const st = try stages("participant A\nparticipant B\nalt a guard far wider than any label\nA->>B: x\nend", 3);
    try expectEqual(1 + st.texts.widest(st.s.frags[0].guards[0].?) + 6, st.layout.x[1] - st.layout.x[0]);
    try expectEqual(st.layout.x[0] + 4, st.layout.guard_col[0][0]);
}

test "a note left of the first participant widens the left pad instead of leaving the canvas" {
    defer @import("../kit_test.zig").reset();
    const l = (try stages("Note left of A: starts here\nA->>B: hello", 3)).layout;
    try expectEqual(0, l.steps[0].left);
    try expect(l.steps[0].right < l.x[0] - 1);
}

test "a label's gap is chosen again after a note over several participants widens a gap" {
    defer @import("../kit_test.zig").reset();
    const l = (try stages("participant A\nparticipant B\nparticipant C\nB->>C: a wider label\nNote over A,B: a note much wider than every label here\nA->>C: z", 3)).layout;
    try expect(l.x[1] - l.x[0] > l.x[2] - l.x[1]);
    try expectEqual(1, l.label_gap[2]);
}

test "a boundary keeps one empty column from each participant it does not enclose, widening the gap between them; it is wide enough on the left for its kind and three columns past its last enclosed lifeline" {
    defer @import("../kit_test.zig").reset();
    const l = (try stages(inner_span, 3)).layout;
    try expectEqual(.{ l.x[0] + 2, l.x[2] + 4 }, .{ l.frames[0].left, l.frames[0].right });
    try expect(l.frames[0].left <= l.x[1] - @as(i32, "critical".len + 4) and l.frames[0].right + 1 < l.x[3]);
    const tight = (try stages("participant A\nparticipant B\nparticipant C\nopt a guard on B alone\nB->>B: think\nend\nB->>C: y", 3)).layout;
    try expectEqual(tight.x[2] - 2, tight.frames[0].right);
}

test "nested boundary sits one cell inside its parent on every side" {
    defer @import("../kit_test.zig").reset();
    const st = try stages("participant C\nparticipant S\ncritical every batch\nalt room\nC->>S: send\nend\nend", 3);
    try expectEqual(.{ st.layout.frames[0].left + 1, st.layout.frames[0].right - 1 }, .{ st.layout.frames[1].left, st.layout.frames[1].right });
    try expect(st.rows.frames[1].sides[0] > st.rows.frames[0].sides[0] and st.rows.frames[1].bottom < st.rows.frames[0].bottom);
}

const pinned =
    \\  ╭─────────╮           ╭────────╮      ╭──────────╮
    \\  │ Browser │           │ Server │      │ Database │
    \\  ╰─────────╯           ╰────────╯      ╰──────────╯
    \\       ┆                     ┆                ┆
    \\       ┆   POST /login       ┆                ┆
    \\       ┆───────────────────►┌─┐               ┆
    \\       ┆                    │ │   find user   ┆
    \\       ┆                    │ │──────────────►┆
    \\       ┆                    │ │   user row    ┆
    \\       ┆                    │ │◄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┆
    \\       ┆                    │ │               ┆
    \\┌─ alt ─── [password ok] ─────────────────────────┐
    \\│      ┆   200 + token      │ │               ┆   │
    \\│      ┆◄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄│ │               ┆   │
    \\│      ┆   hehe             │ │               ┆   │
    \\│     ┌─┐┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄►│ │               ┆   │
    \\│     │ │   hahaha          │ │               ┆   │
    \\│     │ │┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄►│ │               ┆   │
    \\│     └─┘                   │ │               ┆   │
    \\│      ┆   aaa              │ │               ┆   │
    \\│      ┆┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄│┄│┄┄┄┄┄┄┄┄┄┄┄┄┄┄►┆   │
    \\├┄┄┄┄┄┄┄┄┄ [bad password] ┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┤
    \\│      ┆   401              │ │               ┆   │
    \\│      ┆◄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄│ │               ┆   │
    \\└─────────────────────────────────────────────────┘
    \\       ┆                    └─┘               ┆
    \\       ┆                     ┆                ┆
    \\
;

test "an alternative whose messages pierce an activation draws as pinned, and wider budgets do not stretch it: steps read down in declared order, a message passing an activation keeps its sides, a boundary keeps the lifeline and activation cells on its row and they resume below" {
    defer @import("../kit_test.zig").reset();
    for ([_]u32{ 80, 120 }) |width| try testing.expectEqualStrings(pinned, try drawn(piercing, width));
}

fn block(haystack: []const u8, comptime rows: []const []const u8) !bool {
    const grid = try kit.Grid.of(haystack);
    var want: [rows.len][]const u21 = undefined;
    for (rows, &want) |row, *cells| cells.* = (try kit.Grid.of(row)).rows[0];
    for (grid.rows, 0..) |line, y| for (0..line.len) |x| {
        var hit = true;
        for (want, 0..) |cells, dy| for (cells, 0..) |cell, dx| {
            hit = hit and grid.at(x + dx, y + dy) == cell;
        };
        if (hit) return true;
    };
    return false;
}

test "enclosure fidelity: a boundary covers exactly the participants its messages touch" {
    defer @import("../kit_test.zig").reset();
    try expect(try block(try drawn(inner_span, 80), &.{ "  ┆ ┌─ critical ─── [only B and C] ──────┐  ┆", "  ┆ │           ┆   lock             ┆   │  ┆" }));
}

test "every message kind is distinguishable" {
    defer @import("../kit_test.zig").reset();
    try expectAll(try drawn(every_kind, 80), &.{ "──┆", "┄┄┆", "─►┆", "┄►┆", "─×┆", "┄×┆", "─>┆", "┄>┆" });
}

test "names never shortened: a long name breaks at spaces inside its box, a name with no space keeps its full width" {
    defer @import("../kit_test.zig").reset();
    try expectAll(try drawn(long_names, try need(long_names)), &.{ "BackendForFrontendService", "Frontend", "Web", "Application", "Primary", "Database", "Cluster" });
    try expect(has(try drawn(long_names, 200), "Frontend Web Application"));
    try expect(has(try drawn("direction LR\nparticipant S as 日本語サーバ\nparticipant C\nS->>C: hi", 80), "╭──────────────╮\n│ 日本語サーバ │┄"));
}

test "the comfort margin shrinks before any label breaks" {
    defer @import("../kit_test.zig").reset();
    const tight = (try stages(one_wide_label, 1)).layout.width;
    try expect(has(try drawn(one_wide_label, tight), "upload a very large file with a long descriptive message"));
    try expect(!has(try drawn(one_wide_label, tight - 1), "upload a very large file with a long descriptive message"));
    try expect(has(try drawn(one_wide_label, tight - 1), "descriptive"));
}

test "the flip comes only after the top-down degradations, and never with activations, fragments or notes; many participants and few messages flip to left-right, which fits where top-down cannot" {
    defer @import("../kit_test.zig").reset();
    const plain = try stages(six ++ "Gateway->>Auth: verify\nBilling->>Audit: log", 1);
    try expect(plain.layout.width > 60);
    for (plain.s.texts, 0..) |_, t| try expectEqual(null, plain.texts.breakAt(@intCast(t)));
    const flipped = try drawn(six ++ "Gateway->>Auth: verify\nBilling->>Audit: log", 60);
    try expect(!has(flipped, "┆") and has(flipped, "request"));
    const noted = try stages(six ++ "Note over Auth: n\nBilling->>Audit: log", 1);
    try expect(noted.layout.width > 60);
    try expectEqual(noted.layout.width, try need(six ++ "Note over Auth: n\nBilling->>Audit: log"));
    const narrow = try drawn(six ++ "Gateway->>Auth: verify\nAuth-->>Gateway: ok\nGateway->>Billing: charge\nBilling->>Audit: log", 40);
    try expectAll(narrow, &.{ "request", "verify", "ok", "charge", "log" });
    try expect(std.mem.indexOf(u8, narrow, "Client").? < std.mem.indexOf(u8, narrow, "Audit").?);
}

test "nothing is dropped at the narrowest drawing: every label word, name, kind and step stays" {
    defer @import("../kit_test.zig").reset();
    const narrow = try drawn(wide_self, try need(wide_self));
    try expectAll(narrow, &.{ "Signed", "Validate", "signature", "size/schema", "limits", "Transaction:", "dedupe", "minimized", "record", "task", "Acknowledge", "Lease", "authoritative", "needed", "Commit", "normalized", "Domain", "event", "Sender", "Ingest", "endpoint", "DataStore", "Worker" });
    try expectEqual(7, std.mem.count(u8, narrow, "►") + std.mem.count(u8, narrow, "◄"));
}

test "too_wide is exact, fitting is monotonic in the width, and no label lands on an activation, lifeline, boundary, message line or box at any width: the ink overlay refuses it" {
    defer @import("../kit_test.zig").reset();
    for ([_][]const u8{ piercing, wide_self, inner_span, every_kind, long_names, one_wide_label, busy_notes, three, crowded, every_kind_lr }) |body| {
        const narrowest = try need(body);
        try expectEqual(narrowest, (try render.render(testing.allocator, src(body), narrowest - 1)).too_wide);
        var width = narrowest;
        while (width < narrowest + 40) : (width += 1) {
            const out = (try render.render(testing.allocator, src(body), width)).drawn;
            defer testing.allocator.free(out);
            var it = std.mem.splitScalar(u8, out, '\n');
            while (it.next()) |line| try expect(unicode.displayWidth(line) <= width);
        }
    }
}

test "a note over participants covers their activations: a side sits on a busy lifeline, one column past a bare one" {
    defer @import("../kit_test.zig").reset();
    var width = try need(busy_notes);
    const widest = width + 20;
    while (width < widest) : (width += 1) {
        const out = try drawn(busy_notes, width);
        const g = try kit.Grid.of(out);
        const a = g.find("A").?.x;
        const b = g.find("B").?.x;
        const c = g.find("C").?.x;
        var both = g.find("both").?.y;
        while (g.at(a - 1, both) != '┌') both -= 1;
        try expectEqual(.{ '┐', '│' }, .{ g.at(b, both), g.at(b + 1, both + 1) });
        var other = g.find("other").?.y;
        while (g.at(b, other) != '┌') other -= 1;
        try expectEqual(.{ '┐', '│' }, .{ g.at(c + 1, other), g.at(b - 1, other + 1) });
        try expectAll(out, &.{ "busy", "here", "both", "them", "other", "two", "right", "left", "think", "over" });
    }
}

test "a bar reopened right after it closes joins the old one at a shared cap row" {
    defer @import("../kit_test.zig").reset();
    const out = try drawn("A->>B: one\nactivate B\nB->>A: two\ndeactivate B\nactivate B\nA->>B: three\ndeactivate B", 80);
    try expectEqual(.{ 1, 1, 1 }, .{ std.mem.count(u8, out, "├─┤"), std.mem.count(u8, out, "┌─┐"), std.mem.count(u8, out, "└─┘") });
}

test "a nested bar sits one column right of its parent and covers the parent's right side; one that reopens still covers it" {
    defer @import("../kit_test.zig").reset();
    const nested = try drawn("C->>S: request\nactivate S\nS->>S: validate\nactivate S\nS-->>S: valid\ndeactivate S\nS-->>C: response\ndeactivate S", 80);
    try expect(try block(nested, &.{ "│ │◄─┘", "│┌─┐", "││ │" }) and has(nested, "│└─┘"));
    const reopened = try drawn("activate W\nW->>Q: poll\nactivate W\nW->>Q: ack first\ndeactivate W\nactivate W\nW->>Q: ack second\ndeactivate W\ndeactivate W", 80);
    try expect(has(reopened, "├─┤") and !has(reopened, "││││") and has(reopened, "││ │───"));
}

test "a note side on nested bars sits one column further right per nesting level" {
    defer @import("../kit_test.zig").reset();
    const out = try drawn("A->>B: save\nactivate B\nB->>B: validate\nactivate B\nNote over A,B: one save per request\ndeactivate B\ndeactivate B", 80);
    try expect(try block(out, &.{ "│┌─┐", "──┐│", "t ││" }));
}

test "an empty fragment nested in another takes its parent's participants" {
    defer @import("../kit_test.zig").reset();
    const out = try drawn("participant A\nparticipant B\nparticipant C\nparticipant D\nA->>B: x\nloop outer\nC->>D: y\nopt empty\nend\nend", 80);
    try expect(try block(out, &.{ "│┌─ opt ─── [empty] ──────┐│", "│└────────────────────────┘│" }));
}

test "left-right: a label touches its message line, left of a downward line and right of an upward one, in the gap the line enters last; a gap is as tall as the rows its labels own and the boxes need; neighbouring lines keep no empty column when they point opposite ways, one when the same way" {
    defer @import("../kit_test.zig").reset();
    try testing.expectEqualStrings(
        \\╭───╮
        \\│ A │┄┄┄┄┄┄┄▲┄┄┄┄┄┄
        \\╰───╯    │  ┆three
        \\╭───╮ one│  ┆
        \\│ B │┄┄┄┄▼┄┄┆┄┄┄┄┄┄
        \\╰───╯      │┆
        \\╭───╮   two│┆
        \\│ C │┄┄┄┄┄┄▼┄┄┄┄┄┄┄
        \\╰───╯
        \\
    , try drawn(three, 80));
}

test "left-right: a hemmed label sits centered on its own line, which it interrupts, one line cell before the head" {
    defer @import("../kit_test.zig").reset();
    try expect(try block(try drawn(crowded, 80), &.{ "▼┄┄▲┄│", "  │┆ │", "  │ok│", "  │┆done", "fy│┆ │", "┄┄▼┄┄▼" }));
}

test "left-right: every message kind is distinguishable" {
    defer @import("../kit_test.zig").reset();
    try expect(try block(try drawn(every_kind_lr, 120), &.{ " a│ ┆ │ ┆ │ ┆ │ ┆", "┄┄│┄┆┄▼┄▼┄×┄×┄v┄v┄┄┄▲┄", "                  └─┘again" }));
}
