//! The schema a class diagram source declares: classes with their features, and relations.

const std = @import("std");
const prim = @import("prim");

pub const Direction = prim.Direction;

/// The decoration written at one end of a relation.
pub const Mark = enum {
    none,
    triangle,
    diamond_filled,
    diamond_hollow,
    arrow,
    circle,

    pub fn structural(self: Mark) bool {
        return switch (self) {
            .triangle, .diamond_filled, .diamond_hollow => true,
            .none, .arrow, .circle => false,
        };
    }
};

pub const Line = enum { solid, dashed };

/// What a one-way relation asserts, fixed by its line and its one decoration.
pub const RelationKind = enum {
    generalization,
    realization,
    composition,
    aggregation,
    association,
    dependency,
    link,
    dashed_link,
    lollipop,
};

pub const Class = struct {
    /// Identity: the name as relations write it, generic parameter and backticks removed.
    id: []const u8,
    /// The name compartment's text: the declared label, else the name with its generic parameter.
    name: []const u8,
    stereotypes: std.ArrayList([]const u8) = .empty,
    attributes: std.ArrayList([]const u8) = .empty,
    operations: std.ArrayList([]const u8) = .empty,
    /// The innermost namespace the class is first declared in, by index.
    namespace: ?usize = null,
    labelled: bool = false,
};

pub const Relation = struct {
    left: []const u8,
    right: []const u8,
    left_mark: Mark,
    right_mark: Mark,
    line: Line,
    label: ?[]const u8 = null,
    left_multiplicity: ?[]const u8 = null,
    right_multiplicity: ?[]const u8 = null,
    /// The right class name begins with an `o` glued to the line (`A--oB`), read as the name.
    glued_o: bool = false,
};

pub const Note = struct {
    /// The class the note is attached to; null for a diagram-wide note.
    target: ?[]const u8,
    text: []const u8,
    /// The namespace open where the note is written, by index.
    namespace: ?usize = null,
    /// How many classes the source has named where the note is written; null reads as all of them.
    after_classes: ?usize = null,
};

pub const Namespace = struct {
    name: []const u8,
    parent: ?usize,
};

pub const Diagram = struct {
    direction: ?Direction = null,
    classes: std.ArrayList(Class) = .empty,
    relations: std.ArrayList(Relation) = .empty,
    notes: std.ArrayList(Note) = .empty,
    namespaces: std.ArrayList(Namespace) = .empty,
    /// Styling statements (`classDef`, `cssClass`, `style`, `:::`) read and not worn.
    styling_ignored: u32 = 0,
    /// The class whose body is still open at the end of the source.
    unclosed: ?[]const u8 = null,
    /// An `accDescr {` block still open at the end of the source.
    unclosed_descr: bool = false,
    /// Lines that match no statement.
    skipped: u32 = 0,

    pub fn find(self: *const Diagram, id: []const u8) ?usize {
        for (self.classes.items, 0..) |c, i| if (std.mem.eql(u8, c.id, id)) return i;
        return null;
    }

    /// The class `id`, created at the end of declaration order when first mentioned. A generic
    /// name written later replaces the bare one; a declared label is never replaced.
    pub fn ensure(self: *Diagram, arena: std.mem.Allocator, id: []const u8, name: []const u8) !*Class {
        if (self.find(id)) |i| {
            const c = &self.classes.items[i];
            if (!c.labelled and std.mem.eql(u8, c.name, c.id)) c.name = name;
            return c;
        }
        try self.classes.append(arena, .{ .id = id, .name = name });
        return &self.classes.items[self.classes.items.len - 1];
    }
};
