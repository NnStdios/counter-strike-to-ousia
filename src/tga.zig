//! Reads Targa images with their colours in full, as the game's sky pictures are.

const std = @import("std");

pub const Error = error{ BadPicture, OutOfMemory };

pub const Picture = struct {
    width: u32,
    height: u32,
    /// sRGB, from the top left.
    texels: []const [3]u8,
};

const header_len = 18;
const full_color = 2;
const full_color_packed = 10;
/// Of the descriptor: rows go down and not up.
const from_top = 0x20;
/// Of a packed run's first byte: one texel repeated.
const repeated = 0x80;

/// Decodes `bytes`; the texels are the caller's.
pub fn decode(allocator: std.mem.Allocator, bytes: []const u8) Error!Picture {
    if (bytes.len < header_len) return error.BadPicture;
    const kind = bytes[2];
    const width: u32 = std.mem.readInt(u16, bytes[12..14], .little);
    const height: u32 = std.mem.readInt(u16, bytes[14..16], .little);
    const size: usize = switch (bytes[16]) {
        24 => 3,
        32 => 4,
        else => return error.BadPicture,
    };
    // A palette or any other kind has no place in a sky.
    if (bytes[1] != 0 or (kind != full_color and kind != full_color_packed) or width == 0 or height == 0) return error.BadPicture;
    var rest = bytes[header_len..];
    if (rest.len < bytes[0]) return error.BadPicture;
    rest = rest[bytes[0]..];
    // The least each texel takes, so that a damaged size asks for no memory.
    const count = @as(usize, width) * height;
    if (kind == full_color and rest.len / size < count) return error.BadPicture;
    if (kind == full_color_packed and rest.len < count / 128) return error.BadPicture;

    const texels = try allocator.alloc([3]u8, count);
    errdefer allocator.free(texels);
    var i: usize = 0;
    while (i < count) {
        var run: usize = count;
        var step = size;
        if (kind == full_color_packed) {
            if (rest.len == 0) return error.BadPicture;
            run = @min(@as(usize, rest[0] & ~@as(u8, repeated)) + 1, count - i);
            if (rest[0] & repeated != 0) step = 0;
            rest = rest[1..];
        }
        if (rest.len < if (step == 0) size else run * size) return error.BadPicture;
        for (0..run) |k| {
            const texel = rest[k * step ..];
            const row = (i + k) / width;
            const from_left = (i + k) % width;
            texels[(if (bytes[17] & from_top != 0) row else height - 1 - row) * width + from_left] = .{ texel[2], texel[1], texel[0] };
        }
        rest = rest[if (step == 0) size else run * size..];
        i += run;
    }
    return .{ .width = width, .height = height, .texels = texels };
}

const testing = std.testing;

/// A header for a picture 2 by 2.
fn header(kind: u8, descriptor: u8) [header_len]u8 {
    return .{ 0, 0, kind, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2, 0, 2, 0, 24, descriptor };
}

test "rows from either end, and packed runs, give the same picture" {
    const red = [3]u8{ 0, 0, 255 };
    const blue = [3]u8{ 255, 0, 0 };
    const up = header(full_color, 0) ++ blue ++ blue ++ red ++ blue;
    const down = header(full_color, from_top) ++ red ++ blue ++ blue ++ blue;
    const squeezed = header(full_color_packed, from_top) ++ [1]u8{0} ++ red ++ [1]u8{repeated | 2} ++ blue;
    for ([_][]const u8{ &up, &down, &squeezed }) |bytes| {
        const picture = try decode(testing.allocator, bytes);
        defer testing.allocator.free(picture.texels);
        try testing.expectEqualSlices([3]u8, &.{ .{ 255, 0, 0 }, .{ 0, 0, 255 }, .{ 0, 0, 255 }, .{ 0, 0, 255 } }, picture.texels);
        for (0..bytes.len) |len| try testing.expectError(error.BadPicture, decode(testing.allocator, bytes[0..len]));
    }
}
