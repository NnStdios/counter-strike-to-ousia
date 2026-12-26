//! What textures sound like, from the game's `sound/materials.txt`: a letter
//! and a texture's name on each line.

const std = @import("std");

const SoundMaterials = @This();

/// The game compares no more of a name.
const name_len_max = 12;

const NameContext = struct {
    pub fn hash(_: NameContext, name: []const u8) u64 {
        var hasher: std.hash.Wyhash = .init(0);
        for (name) |letter| hasher.update(&.{std.ascii.toLower(letter)});
        return hasher.final();
    }

    pub fn eql(_: NameContext, a: []const u8, b: []const u8) bool {
        return std.ascii.eqlIgnoreCase(a, b);
    }
};

/// The letter of each texture; names are borrowed from the file.
letters: std.HashMapUnmanaged([]const u8, u8, NameContext, std.hash_map.default_max_load_percentage) = .empty,

/// Reads `text`, which must outlive the result. Lines that say nothing are skipped.
pub fn parse(arena: std.mem.Allocator, text: []const u8) error{OutOfMemory}!SoundMaterials {
    var materials: SoundMaterials = .{};
    var lines = std.mem.tokenizeAny(u8, text, "\r\n");
    while (lines.next()) |line| {
        var words = std.mem.tokenizeAny(u8, line, " \t");
        const letter = words.next() orelse continue;
        const name = words.next() orelse continue;
        if (letter.len != 1) continue;
        try materials.letters.put(arena, shorten(name), std.ascii.toUpper(letter[0]));
    }
    return materials;
}

/// The one of Ousia's acoustic materials nearest to the texture `name`. The game
/// takes what is not in its file for concrete.
pub fn of(materials: SoundMaterials, name: []const u8) []const u8 {
    return switch (materials.letters.get(shorten(plain(name))) orelse 'C') {
        'M', 'V', 'G', 'P' => "metal",
        'W' => "wood",
        'T' => "ceramic",
        'Y' => "glass",
        'D' => "gravel",
        // Snow and grass swallow sound, as a carpet does.
        'N', 'X' => "carpet",
        else => "concrete",
    };
}

/// `name` without the signs before it that tell the game how to draw it.
fn plain(name: []const u8) []const u8 {
    var rest = name;
    if (rest.len > 2 and (rest[0] == '-' or rest[0] == '+')) rest = rest[2..];
    if (rest.len > 1 and std.mem.findScalar(u8, "{!~ ", rest[0]) != null) rest = rest[1..];
    return rest;
}

fn shorten(name: []const u8) []const u8 {
    return name[0..@min(name.len, name_len_max)];
}

const testing = std.testing;

test "textures are found as the game finds them, and others are concrete" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const text = "// 'M' metal\r\n\r\nM\tdrkmtlt_ceil01\r\nw crate\r\nT tile_floor\r\nnonsense\r\nM";
    const materials: SoundMaterials = try .parse(arena.allocator(), text);
    // Only the first 12 letters count.
    try testing.expectEqualStrings("metal", materials.of("DRKMTLT_CEIL05b"));
    try testing.expectEqualStrings("wood", materials.of("-0Crate"));
    try testing.expectEqualStrings("wood", materials.of("+a~crate"));
    try testing.expectEqualStrings("ceramic", materials.of("tile_floor"));
    try testing.expectEqualStrings("concrete", materials.of("tile_wall"));
    try testing.expectEqualStrings("concrete", (SoundMaterials{}).of("-"));
}
