//! A map's light entities as glTF lights. They are only for lighting the map
//! again: the light the map came with is its lightmap. How bright they come
//! out is close to the original, not equal, as GoldSrc measures light its own way.

const std = @import("std");
const Entity = @import("entities.zig").Entity;
const Glb = @import("Glb.zig");
const space = @import("space.zig");

/// Blender reads and writes a light's strength in lumens, this many to the watt.
const watts_to_lumens = 683;

/// What `_light` is when an entity does not say.
const strength_default = 200;
/// The distance at which a lamp's strength is what its light measures, m.
const lamp_distance = 2.5;
/// A strength of 255 as light falling on a surface, W/m^2. Measured on the
/// maps CS 1.6 comes with: a sun of 70 lights what faces it just fully white.
const full_light = 255.0 / 70.0 * std.math.pi;

const Kind = enum { light, light_spot, light_environment };

/// Whether `entity` is a light, which `add` takes.
pub fn isLight(entity: Entity) bool {
    return std.meta.stringToEnum(Kind, entity.class()) != null;
}

/// Adds the light `entity` is. `entities` are the map's, for finding what a
/// spotlight points at.
pub fn add(glb: *Glb, entity: Entity, entities: []const Entity) error{OutOfMemory}!void {
    const kind = std.meta.stringToEnum(Kind, entity.class()).?;
    const origin = entity.numbers("origin", 3) orelse [3]f32{ 0, 0, 0 };
    const color, const strength = colorOf(entity);
    // W/m^2 for the sun, W/sr for lamps, whose light thins out with distance.
    const watts = strength / 255 * full_light * if (kind == .light_environment) 1 else @as(f32, lamp_distance * lamp_distance);
    try glb.addLight(.{
        .name = entity.class(),
        .type = switch (kind) {
            .light => .point,
            .light_spot => .spot,
            .light_environment => .directional,
        },
        .color = color,
        .intensity = watts * watts_to_lumens,
        .spot = if (kind == .light_spot) cone(entity) else null,
    }, space.point(origin), space.shining(space.direction(aim(entity, origin, entities))));
}

/// The linear colour and strength in `_light`: "red green blue strength", or a strength alone.
/// The colour has no gamma, which the maps' own lightmaps show.
fn colorOf(entity: Entity) struct { [3]f32, f32 } {
    const text = entity.get("_light") orelse return .{ @splat(1), entity.number("light") orelse strength_default };
    const values = entity.numbers("_light", 4) orelse return .{ @splat(1), strength_default };
    var words = std.mem.tokenizeAny(u8, text, " \t");
    var count: usize = 0;
    while (words.next() != null) count += 1;
    if (count == 1) return .{ @splat(1), @max(values[0], 0) };
    var color: [3]f32 = undefined;
    for (&color, values[0..3]) |*out, value| out.* = std.math.clamp(value / 255, 0, 1);
    return .{ color, if (count >= 4) @max(values[3], 0) else strength_default };
}

fn cone(entity: Entity) @FieldType(Glb.json.Light, "spot") {
    const inner = std.math.clamp(entity.number("_cone") orelse 10, 0, 89);
    const outer = std.math.clamp(entity.number("_cone2") orelse inner, inner, 90);
    return .{ .innerConeAngle = std.math.degreesToRadians(inner), .outerConeAngle = std.math.degreesToRadians(@max(outer, inner + 0.5)) };
}

/// The way a light shines, in GoldSrc's axes: at its target, or by its angles.
fn aim(entity: Entity, origin: [3]f32, entities: []const Entity) [3]f32 {
    if (entity.get("target")) |target| for (entities) |other| {
        if (!std.mem.eql(u8, other.get("targetname") orelse continue, target)) continue;
        const to = other.numbers("origin", 3) orelse continue;
        const offset = [3]f32{ to[0] - origin[0], to[1] - origin[1], to[2] - origin[2] };
        const length = @sqrt(offset[0] * offset[0] + offset[1] * offset[1] + offset[2] * offset[2]);
        if (length > 0) return .{ offset[0] / length, offset[1] / length, offset[2] / length };
    };
    // Below the horizon is negative here, unlike in the angles of everything else.
    const pitch = std.math.degreesToRadians(entity.number("pitch") orelse (entity.numbers("angles", 3) orelse [3]f32{ 0, 0, 0 })[0]);
    const yaw = std.math.degreesToRadians(entity.yaw());
    return .{ @cos(pitch) * @cos(yaw), @cos(pitch) * @sin(yaw), @sin(pitch) };
}

const testing = std.testing;

test "a light's colour and strength, in each way they are written" {
    const pair = struct {
        fn of(value: []const u8) Entity {
            return .{ .pairs = &.{.{ .key = "_light", .value = value }} };
        }
    };
    const color, const strength = colorOf(pair.of("255 0 255 70"));
    try testing.expectEqual([3]f32{ 1, 0, 1 }, color);
    try testing.expectEqual(70, strength);
    try testing.expectEqual(300, colorOf(pair.of("300"))[1]);
    try testing.expectEqual(strength_default, colorOf(pair.of("255 255 255"))[1]);
    try testing.expectEqual(strength_default, colorOf(.{ .pairs = &.{} })[1]);
}

test "a sun with a pitch below the horizon shines down" {
    const sun: Entity = .{ .pairs = &.{ .{ .key = "angle", .value = "90" }, .{ .key = "pitch", .value = "-60" } } };
    const to = aim(sun, @splat(0), &.{});
    try testing.expectApproxEqAbs(0, to[0], 1e-6);
    try testing.expectApproxEqAbs(0.5, to[1], 1e-6);
    try testing.expect(to[2] < -0.86);
}
