//! Converts a Counter-Strike 1.6 map to a glTF map for Ousia.

const std = @import("std");
const Wad = @import("Wad.zig");
const convert = @import("convert.zig");
const entities = @import("entities.zig");
const Bsp = @import("Bsp.zig");

const usage =
    \\usage: counter-strike-to-ousia <map.bsp> [<output folder>] [--overwrite]
    \\
    \\  Writes <map>.glb and the light the map came with, <map>_lightmap.png, to the
    \\  output folder, or where you are. A map that is there already is kept, as you
    \\  may have changed it, unless you add --overwrite.
    \\
    \\  Run it on the map in the game's own folder: its textures are found from there.
    \\
;

const Arguments = struct { map: []const u8, output: []const u8 = ".", overwrite: bool = false };

/// Far over any map or texture file.
const file_size_max = 1 << 30;

pub fn main(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();
    const args = parseArguments((try init.minimal.args.toSlice(arena))[1..]) orelse {
        std.debug.print("{s}", .{usage});
        return 2;
    };
    run(arena, init.io, args) catch |err| {
        const reason = switch (err) {
            error.AlreadyThere => "it was converted before; add --overwrite to lose any changes made to it since",
            error.FileNotFound => "there is no such file",
            error.UnsupportedMap => "it is not a Counter-Strike 1.6 or Half-Life map",
            error.BadMap, error.BadEntities, error.BadTexture => "the file is damaged",
            else => @errorName(err),
        };
        std.debug.print("{s}: {s}\n", .{ args.map, reason });
        return 1;
    };
    return 0;
}

fn parseArguments(args: []const [:0]const u8) ?Arguments {
    var parsed: Arguments = .{ .map = "" };
    var paths: usize = 0;
    for (args) |arg| {
        if (std.mem.eql(u8, arg, "--overwrite")) {
            parsed.overwrite = true;
        } else if (std.mem.startsWith(u8, arg, "--")) {
            return null;
        } else {
            switch (paths) {
                0 => parsed.map = arg,
                1 => parsed.output = arg,
                else => return null,
            }
            paths += 1;
        }
    }
    return if (paths > 0) parsed else null;
}

fn run(arena: std.mem.Allocator, io: std.Io, args: Arguments) !void {
    const cwd: std.Io.Dir = .cwd();
    const name = std.Io.Dir.path.stem(args.map);
    const glb_path = try std.fmt.allocPrint(arena, "{s}.glb", .{name});
    const lightmap_path = try std.fmt.allocPrint(arena, "{s}" ++ convert.lightmap_suffix, .{name});
    const bytes = try cwd.readFileAlloc(io, args.map, arena, .limited(file_size_max));
    var output = try cwd.createDirPathOpen(io, args.output, .{});
    defer output.close(io);
    if (!args.overwrite) for ([_][]const u8{ glb_path, lightmap_path }) |path| {
        if (output.access(io, path, .{})) |_| return error.AlreadyThere else |err| if (err != error.FileNotFound) return err;
    };

    var diagnostics: std.Io.Writer.Allocating = .init(arena);
    const wads = try readWads(arena, io, args.map, bytes, &diagnostics.writer);
    const result = try convert.convert(arena, bytes, name, wads, &diagnostics.writer);
    try output.writeFile(io, .{ .sub_path = lightmap_path, .data = result.lightmap });
    try output.writeFile(io, .{ .sub_path = glb_path, .data = result.glb });
    std.debug.print("{s}wrote {s} and {s}\n", .{ diagnostics.written(), glb_path, lightmap_path });
}

/// The `.wad` files the map in `bytes` names, from the folders the game at `map_path` keeps them in.
fn readWads(arena: std.mem.Allocator, io: std.Io, map_path: []const u8, bytes: []const u8, diagnostics: *std.Io.Writer) ![]const Wad {
    const parsed = try entities.parse(arena, (try Bsp.parse(bytes)).entities);
    if (parsed.len == 0) return &.{};
    const maps = std.Io.Dir.path.dirname(map_path) orelse ".";
    var wads: std.ArrayList(Wad) = .empty;
    var names = std.mem.tokenizeScalar(u8, parsed[0].get("wad") orelse "", ';');
    while (names.next()) |path| {
        // The path is one on the mapper's own computer; only the file's name matters.
        const name = path[if (std.mem.findLastAny(u8, path, "/\\")) |slash| slash + 1 else 0..];
        const found = for ([_][]const u8{ ".", "..", "../../cstrike", "../../valve" }) |folder| {
            const full = try std.Io.Dir.path.join(arena, &.{ maps, folder });
            if (try readIgnoringCase(arena, io, full, name)) |file| break file;
        } else continue; // most maps name files they use nothing of
        try wads.append(arena, Wad.parse(found) catch {
            try diagnostics.print("{s} is damaged and was left out\n", .{name});
            continue;
        });
    }
    return wads.items;
}

/// The file `name` in `folder`, whatever the case of its name, or null.
fn readIgnoringCase(arena: std.mem.Allocator, io: std.Io, folder: []const u8, name: []const u8) !?[]const u8 {
    var dir = std.Io.Dir.cwd().openDir(io, folder, .{ .iterate = true }) catch return null;
    defer dir.close(io);
    var files = dir.iterate();
    while (try files.next(io)) |file| {
        if (std.ascii.eqlIgnoreCase(file.name, name)) return try dir.readFileAlloc(io, file.name, arena, .limited(file_size_max));
    }
    return null;
}

test {
    _ = Bsp;
    _ = convert;
    _ = entities;
    _ = Wad;
    _ = @import("Lightmap.zig");
    _ = @import("brightness.zig");
    _ = @import("lights.zig");
    _ = @import("miptex.zig");
    _ = @import("movers.zig");
    _ = @import("png.zig");
    _ = @import("polygon.zig");
    _ = @import("space.zig");
}

test "arguments in any order" {
    const parsed = parseArguments(&.{ "--overwrite", "a.bsp", "out" }).?;
    try std.testing.expect(parsed.overwrite);
    try std.testing.expectEqualStrings("a.bsp", parsed.map);
    try std.testing.expectEqualStrings("out", parsed.output);
    try std.testing.expectEqual(null, parseArguments(&.{}));
    try std.testing.expectEqual(null, parseArguments(&.{ "a.bsp", "--other" }));
}
