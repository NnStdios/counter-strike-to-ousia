//! How much of a brush entity the game lets through, its keys `rendermode`
//! and `renderamt`.

const std = @import("std");
const Entity = @import("entities.zig").Entity;

const Fade = @This();

pub const Kind = enum {
    /// Drawn as it is, lit by the map.
    none,
    /// Mixed with what is behind it. Not lit: as bright as its texture.
    mixed,
    /// Added to what is behind it, so black is not seen: light beams and glows. Not lit.
    added,
};

kind: Kind = .none,
/// 1 hides what is behind it.
amount: f32 = 1,

/// How the game draws `entity`; an amount of 0 is not drawn at all.
pub fn of(entity: Entity) Fade {
    const mode = entity.number("rendermode") orelse 0;
    const amount = std.math.clamp((entity.number("renderamt") orelse 0) / 255, 0, 1);
    return switch (@as(i32, @trunc(std.math.clamp(mode, 0, 5)))) {
        0 => .{},
        // "Solid": there with its holes, or not at all.
        4 => .{ .amount = if (amount > 0) 1 else 0 },
        3, 5 => .{ .kind = .added, .amount = amount },
        else => .{ .kind = .mixed, .amount = amount },
    };
}
