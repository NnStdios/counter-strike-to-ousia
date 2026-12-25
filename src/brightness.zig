//! How bright GoldSrc shows textures and light at its default settings
//! (`gamma` 2.5, `texgamma` 2, `lightgamma` 2.5, `brightness` 1). Its files
//! hold neither as shown, so a map would look too dark without this.

const std = @import("std");

const gamma = 2.5;
const texture_gamma = 2.0;
const light_gamma = 2.5;
/// Light below this share, before gamma, is lifted.
const dark = 0.05;
const dark_lifted = 0.125;

/// How strong the engine draws a light style that does not flicker.
const style_strength = 264.0 / 256.0;
/// What it multiplies light by without overbright drawing: 2^(1 / light_gamma).
const light_scale = 1.3195079107728942;

/// A palette's sRGB value to the one shown.
pub const texture: [256]u8 = table: {
    @setEvalBranchQuota(100_000);
    var values: [256]u8 = undefined;
    for (&values, 0..) |*value, i| {
        value.* = @round(255 * std.math.pow(f64, @as(f64, i) / 255, texture_gamma / gamma));
    }
    break :table values;
};

/// The sum of a lightmap texel's styles, 0 to 255 each, to the sRGB value a
/// texture is multiplied by.
pub fn light(sum: u32) u8 {
    const share = @min(1, @as(f32, @floatFromInt(sum)) / 255 * style_strength * light_scale);
    const linear = std.math.pow(f32, share, light_gamma);
    const lifted = if (linear <= dark) linear / dark * dark_lifted else dark_lifted + (linear - dark) / (1 - dark) * (1 - dark_lifted);
    return @round(255 * std.math.pow(f32, lifted, 1.0 / gamma));
}

const testing = std.testing;

test "light keeps its order, black, and white" {
    try testing.expectEqual(0, light(0));
    try testing.expectEqual(255, light(255));
    try testing.expectEqual(255, light(4 * 255));
    for (1..256) |i| try testing.expect(light(@intCast(i)) >= light(@intCast(i - 1)));
    try testing.expectEqual(0, texture[0]);
    try testing.expectEqual(255, texture[255]);
}
