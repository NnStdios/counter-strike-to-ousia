//! The light on all faces of one texture, which tells lamps from the rest: the
//! map's compiler lit what shines fully, and alike all over.

const std = @import("std");

const Shine = @This();

/// sRGB. Of the first face, and null before that.
light: ?[3]u8 = null,
/// Whether all of it is that, everywhere.
is_even: bool = true,
/// The first face's.
normal: [3]f32 = @splat(0),
/// Whether another faces away from that one, as no light from outside gets to both fully.
is_all_round: bool = false,

/// Notes a face that faces along `normal`, unit length, with `texels` of light.
pub fn add(shine: *Shine, texels: []const [3]u8, normal: [3]f32) void {
    if (texels.len == 0) return;
    const light = shine.light orelse first: {
        shine.light = texels[0];
        shine.normal = normal;
        break :first texels[0];
    };
    for (texels) |texel| {
        if (!std.mem.eql(u8, &texel, &light)) shine.is_even = false;
    }
    var along: f32 = 0;
    for (shine.normal, normal) |a, b| along += a * b;
    if (along < -0.5) shine.is_all_round = true;
}

/// The linear colour that `name`, the texture, shines in, or null when it does not.
pub fn ofLamp(shine: Shine, name: []const u8) ?[3]f32 {
    const light = shine.light orelse return null;
    if (!shine.is_even or std.mem.max(u8, &light) < 255) return null;
    // As Valve's lamps are called.
    const is_named_so = std.mem.findScalar(u8, name, '~') != null;
    if (!is_named_so and !shine.is_all_round) return null;
    var color: [3]f32 = undefined;
    for (&color, light) |*channel, value| channel.* = linear(@as(f32, @floatFromInt(value)) / 255);
    return color;
}

fn linear(value: f32) f32 {
    return if (value <= 0.04045) value / 12.92 else std.math.pow(f32, (value + 0.055) / 1.055, 2.4);
}

const testing = std.testing;

test "a lamp is lit fully and alike on all sides, and a floor in the sun is none" {
    const full: [4][3]u8 = @splat(.{ 255, 255, 243 });
    var lamp: Shine = .{};
    lamp.add(&full, .{ 0, 0, 1 });
    try testing.expectEqual(null, lamp.ofLamp("street_lamp"));
    try testing.expect(lamp.ofLamp("+0~lamp") != null);
    lamp.add(&full, .{ 0, 0, -1 });
    const color = lamp.ofLamp("street_lamp").?;
    try testing.expectEqual(1, color[0]);
    try testing.expectApproxEqAbs(0.896, color[2], 0.002);
    lamp.add(&.{ .{ 255, 255, 243 }, .{ 250, 250, 240 } }, .{ 1, 0, 0 });
    try testing.expectEqual(null, lamp.ofLamp("+0~lamp"));
    var dark: Shine = .{};
    dark.add(&.{@splat(0)}, .{ 0, 0, 1 });
    try testing.expectEqual(null, dark.ofLamp("~off"));
}
