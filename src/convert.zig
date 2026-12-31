//! Turns a GoldSrc map into a glTF map as Ousia reads them (Ousia's
//! `doc/MAPS.md`), with the light it came with as an image beside it.

const std = @import("std");
const Bsp = @import("Bsp.zig");
const Shine = @import("Shine.zig");
const Fade = @import("Fade.zig");
const Glb = @import("Glb.zig");
const Lightmap = @import("Lightmap.zig");
const SoundMaterials = @import("SoundMaterials.zig");
const Solid = @import("Solid.zig");
const Wad = @import("Wad.zig");
const brightness = @import("brightness.zig");
const clip = @import("clip.zig");
const entities_format = @import("entities.zig");
const lights = @import("lights.zig");
const miptex = @import("miptex.zig");
const movers = @import("movers.zig");
const png = @import("png.zig");
const polygon = @import("polygon.zig");
const sky = @import("sky.zig");
const space = @import("space.zig");
const Entity = entities_format.Entity;

pub const Error = error{ OutOfMemory, WriteFailed } || Bsp.Error || entities_format.Error || miptex.Error;

/// Added to a map's name for the image of its light.
pub const lightmap_suffix = "_lightmap.png";

pub const Result = struct {
    /// The map, a `.glb` file.
    glb: []const u8,
    /// The image it names as its light, a PNG file.
    lightmap: []const u8,
};

/// A lightmap texel covers this many texels of the face's texture.
const texels_per_light = 16;
/// The most lightmap texels along a face; the game's own limit is about 18.
const face_light_max = 256;

/// How far the middle of a player is above the feet, in units. GoldSrc
/// places players by their middles, Ousia's games by their feet.
const player_middle = 36;
const player_spawns = [_][]const u8{ "info_player_start", "info_player_deathmatch", "info_vip_start" };

/// Light from beyond the map on what moves in it.
const sky_color = [3]f32{ 0.3, 0.36, 0.45 };

/// Smooth enough to mirror, with a soft edge.
const glass_roughness = 0.05;

/// Textures of faces that are solid but not drawn.
const hidden_textures = [_][]const u8{ "sky", "null", "clip" };
/// Textures of faces that are only there for the map's compiler or the game's code.
const dropped_textures = [_][]const u8{ "aaatrigger", "origin", "hint", "skip", "bevel", "solidhint" };

/// Converts the map in `bytes`, named `name`. Textures it does not hold come
/// from `wads`, and what they sound like from `sounds`. Everything is allocated in
/// `arena`; what could not be converted is told in `diagnostics`.
pub fn convert(arena: std.mem.Allocator, bytes: []const u8, name: []const u8, wads: []const Wad, sounds: SoundMaterials, diagnostics: *std.Io.Writer) Error!Result {
    const bsp: Bsp = try .parse(bytes);
    const entities = try entities_format.parse(arena, bsp.entities);
    var converter: Converter = .{ .arena = arena, .bsp = bsp, .wads = wads, .sounds = sounds, .diagnostics = diagnostics, .glb = .{ .arena = arena } };
    try converter.readTextures();

    var parts: std.ArrayList(Part) = .empty;
    try parts.append(arena, .{ .name = "world", .model = bsp.models[0], .look = .{} });
    for (entities) |entity| {
        const index = entity.model() orelse continue;
        const look = Look.of(entity) orelse continue;
        const model = try Bsp.at(bsp.models, index);
        try parts.append(arena, .{
            .name = try std.fmt.allocPrint(arena, "{s}_{d}", .{ entity.class(), index }),
            .model = model,
            .origin = entity.numbers("origin", 3) orelse @splat(0),
            .look = look,
            // Movers are always drawn.
            .mover = if (look.drawn and look.solid) try movers.of(arena, entity, model, entities) else null,
        });
    }
    // Every face needs its place in the lightmap before any vertex is made.
    for (parts.items) |*part| try converter.gatherLight(part);
    for (parts.items) |part| try converter.dimLamps(part);
    const light = try converter.lightmap.finish(arena);
    for (parts.items) |part| try converter.addPart(part);
    try converter.addClip(try clip.find(arena, bsp));

    var sun = false;
    for (entities, 0..) |entity, i| {
        if (i == 0) {
            try converter.addWorldEntity(entity);
            continue;
        }
        if (entity.model()) |index| {
            if (isArea(entity)) try converter.addArea(entity, try Bsp.at(bsp.models, index));
            continue;
        }
        if (!lights.isLight(entity)) {
            try converter.addEntity(entity);
            continue;
        }
        const is_sun = std.mem.eql(u8, entity.class(), "light_environment");
        if (is_sun and sun) continue; // only the first one counts, as in the original
        sun = sun or is_sun;
        try lights.add(&converter.glb, entity, entities);
    }

    if (converter.unlit_faces > 0) try diagnostics.print("{d} faces have lost their light and are black\n", .{converter.unlit_faces});
    return .{
        .glb = try converter.glb.finish(name, .{
            .lighting = "external",
            .lightmap_image = try std.fmt.allocPrint(arena, "{s}" ++ lightmap_suffix, .{name}),
            .sky_color = sky_color,
        }),
        .lightmap = try png.encode(arena, 3, light, converter.lightmap.width),
    };
}

/// Whether a model is drawn and solid, and how much shows through it.
const Look = struct {
    drawn: bool = true,
    solid: bool = true,
    fade: Fade = .{},

    /// How the game has a brush entity, or null for one that is neither.
    fn of(entity: Entity) ?Look {
        const class = entity.class();
        const unfelt = [_][]const u8{ "func_illusionary", "func_water" };
        if (isArea(entity)) return null;
        const fade: Fade = .of(entity);
        const look: Look = .{ .drawn = fade.amount > 0, .solid = !isOneOf(class, &unfelt), .fade = fade };
        return if (look.drawn or look.solid) look else null;
    }
};

/// Whether a brush entity is only a place, to notice who is in it or to climb.
fn isArea(entity: Entity) bool {
    const zones = [_][]const u8{ "func_bomb_target", "func_buyzone", "func_escapezone", "func_hostage_rescue", "func_ladder", "func_vip_safetyzone" };
    return std.mem.startsWith(u8, entity.class(), "trigger_") or isOneOf(entity.class(), &zones);
}

/// The world, or a brush entity.
const Part = struct {
    name: []const u8,
    model: Bsp.Model,
    /// Where its geometry's origin is, in units.
    origin: [3]f32 = @splat(0),
    look: Look,
    mover: ?movers.Mover = null,
    /// Each face's block in the lightmap.
    blocks: []const usize = &.{},
};

/// How a face shows its texture.
const Surface = struct {
    kind: enum {
        /// Not see-through but where the texture has holes.
        solid,
        /// Clear, with its texture faintly on it, and mirroring what is round it.
        glass,
        mixed,
        added,
    } = .solid,
    /// `Fade.amount`, in 255ths.
    amount: u8 = 255,

    fn of(fade: Fade, texture: Texture) Surface {
        const amount: u8 = @round(fade.amount * 255);
        const see_through = texture.kind == .solid or texture.kind == .water;
        if (!see_through) return .{};
        return switch (fade.kind) {
            .none => .{},
            .added => .{ .kind = .added, .amount = amount },
            .mixed => if (amount == 255) .{} else .{ .kind = if (isGlass(texture.name)) .glass else .mixed, .amount = amount },
        };
    }

    /// Its textures' names are all that tells glass from other things in a map.
    fn isGlass(name: []const u8) bool {
        for ([_][]const u8{ "glass", "window" }) |word| {
            if (std.ascii.findIgnoreCase(name, word) != null) return true;
        }
        return false;
    }
};

const Texture = struct {
    name: []const u8,
    width: f32,
    height: f32,
    kind: enum { solid, water, hidden, dropped },
    /// Its materials so far, by how faces show it.
    materials: std.AutoArrayHashMapUnmanaged(Surface, usize) = .empty,
    image: ?usize = null,
    /// As `image`, see-through where it is dark.
    added_image: ?usize = null,
    /// The light on all of its faces that are not see-through.
    shine: Shine = .{},
    /// How many textures, from this one on, stand in for each other at
    /// random (`-0name`, `-1name`, ...).
    variants: []const usize = &.{},
};

const Converter = struct {
    arena: std.mem.Allocator,
    bsp: Bsp,
    wads: []const Wad,
    sounds: SoundMaterials,
    diagnostics: *std.Io.Writer,
    glb: Glb,
    /// One per texture of the map; null for those left out of it.
    textures: []?Texture = &.{},
    lightmap: Lightmap = .{},
    unlit_faces: usize = 0,

    fn readTextures(converter: *Converter) Error!void {
        converter.textures = try converter.arena.alloc(?Texture, converter.bsp.textureCount());
        for (converter.textures, 0..) |*texture, i| {
            texture.* = null;
            const about = try miptex.info(try converter.bsp.texture(i) orelse continue);
            texture.* = .{
                .name = about.name,
                .width = @floatFromInt(about.width),
                .height = @floatFromInt(about.height),
                .kind = if (isOneOf(about.name, &hidden_textures))
                    .hidden
                else if (isOneOf(about.name, &dropped_textures))
                    .dropped
                else if (std.mem.startsWith(u8, about.name, "!"))
                    .water
                else
                    .solid,
            };
        }
        for (converter.textures) |*texture| {
            if (texture.*) |*t| t.variants = try converter.findVariants(t.name);
        }
    }

    /// The textures that take turns with the one of `name`, in their order.
    fn findVariants(converter: *Converter, name: []const u8) Error![]const usize {
        if (name.len < 3 or name[0] != '-') return &.{};
        var found: std.ArrayList(usize) = .empty;
        for ('0'..'9' + 1) |digit| {
            for (converter.textures, 0..) |texture, i| {
                const other = (texture orelse continue).name;
                if (other.len < 3 or other[0] != '-' or other[1] != digit or !std.ascii.eqlIgnoreCase(other[2..], name[2..])) continue;
                try found.append(converter.arena, i);
                break;
            }
        }
        return found.items;
    }

    fn textureOf(converter: *Converter, placement: Bsp.TexturePlacement) Error!?*Texture {
        if (placement.texture >= converter.textures.len) return error.BadMap;
        return if (converter.textures[placement.texture]) |*texture| texture else null;
    }

    /// Puts the light of `part`'s faces in the lightmap.
    fn gatherLight(converter: *Converter, part: *Part) Error!void {
        const faces = try converter.bsp.modelFaces(part.model);
        const blocks = try converter.arena.alloc(usize, faces.len);
        for (blocks, faces) |*block, face| {
            const light = try converter.faceLight(face, part.look.fade);
            block.* = try converter.lightmap.add(converter.arena, light orelse evenly(255));
            const texture = try converter.textureOf(try Bsp.at(converter.bsp.texture_placements, face.texture_placement)) orelse continue;
            if (light) |lit| if (Surface.of(part.look.fade, texture.*).kind == .solid) {
                texture.shine.add(lit.texels, try converter.bsp.faceNormal(face));
            };
        }
        part.blocks = blocks;
    }

    /// Takes the light off the lamps of `part`, once all faces are gathered: they shine by themselves (`materialOf`).
    fn dimLamps(converter: *Converter, part: Part) Error!void {
        for (try converter.bsp.modelFaces(part.model), part.blocks) |face, block| {
            const texture = try converter.textureOf(try Bsp.at(converter.bsp.texture_placements, face.texture_placement)) orelse continue;
            if (texture.kind != .solid or Surface.of(part.look.fade, texture.*).kind != .solid) continue;
            if (texture.shine.ofLamp(texture.name) != null) converter.lightmap.blocks.items[block] = evenly(0);
        }
    }

    /// The light on `face`, or null for one the game draws at full brightness.
    fn faceLight(converter: *Converter, face: Bsp.Face, fade: Fade) Error!?Lightmap.Block {
        const placement = try Bsp.at(converter.bsp.texture_placements, face.texture_placement);
        const texture = try converter.textureOf(placement) orelse return null;
        if (texture.kind != .solid) return null;
        // Glass is lit, unlike in the game, so it does not glow in the dark.
        if (fade.kind != .none and Surface.of(fade, texture.*).kind != .glass) return null;
        if (converter.bsp.lighting.len == 0) return null;
        const corners = try converter.bsp.faceCorners(converter.arena, face);
        const extent: LightExtent = try .of(corners, placement);
        const count = @as(usize, extent.width) * extent.height;
        const style_count = std.mem.findScalar(u8, &face.styles, Bsp.no_style) orelse face.styles.len;
        const end = @as(u64, face.light_offset) + count * 3 * style_count;
        if (face.light_offset == Bsp.no_light or style_count == 0) return evenly(0);
        if (end > converter.bsp.lighting.len) {
            converter.unlit_faces += 1;
            return evenly(0);
        }
        const styles = std.mem.bytesAsSlice([3]u8, converter.bsp.lighting[face.light_offset..@intCast(end)]);
        const texels = try converter.arena.alloc([3]u8, count);
        for (texels, 0..) |*texel, i| for (texel, 0..) |*out, channel| {
            var sum: u32 = 0;
            for (0..style_count) |style| sum += styles[style * count + i][channel];
            out.* = brightness.light(sum);
        };
        return .{ .width = extent.width, .height = extent.height, .texels = texels };
    }

    /// Adds `part` as one node if it is a mover, and else as up to three: what
    /// is solid, water, and what is solid but not drawn.
    fn addPart(converter: *Converter, part: Part) Error!void {
        const Group = std.AutoArrayHashMapUnmanaged(usize, Glb.Triangles);
        var shown: Group = .empty;
        var water: Group = .empty;
        var hidden: Group = .empty;
        for (try converter.bsp.modelFaces(part.model), part.blocks) |face, block| {
            const placement = try Bsp.at(converter.bsp.texture_placements, face.texture_placement);
            const base = try converter.textureOf(placement) orelse continue;
            const corners = try converter.bsp.faceCorners(converter.arena, face);
            const extent: LightExtent = try .of(corners, placement);
            const texture = if (base.variants.len == 0) base else &converter.textures[base.variants[extent.pick(base.*, base.variants.len)]].?;
            const group = switch (texture.kind) {
                .dropped => continue,
                .hidden => &hidden,
                .water => &water,
                .solid => if (part.look.drawn) &shown else &hidden,
            };
            const material = try converter.materialOf(texture, .of(part.look.fade, texture.*));
            const entry = try group.getOrPutValue(converter.arena, material, .{ .material = material });
            try converter.addFace(entry.value_ptr, face, corners, placement, texture.*, extent, block);
        }
        if (part.mover) |mover| if (shown.count() > 0) {
            // What it does not draw would stay behind.
            for (water.values()) |triangles| try shown.put(converter.arena, triangles.material, triangles);
            return converter.addMesh(part, "", mover.start, shown.values(), mover.properties);
        };
        try converter.addGroup(part, "", shown.values(), if (part.look.solid) null else "no_collision");
        try converter.addGroup(part, "_water", water.values(), "no_collision");
        if (part.look.solid) try converter.addGroup(part, "_hidden", hidden.values(), "no_render");
    }

    fn addGroup(converter: *Converter, part: Part, suffix: []const u8, triangles: []const Glb.Triangles, property: ?[]const u8) Error!void {
        if (triangles.len == 0) return;
        var extras: std.json.ObjectMap = .empty;
        if (property) |key| try extras.put(converter.arena, key, .{ .bool = true });
        try converter.addMesh(part, suffix, @splat(0), triangles, if (property != null) extras else null);
    }

    /// Adds a mesh of `part`, `moved` units from its place.
    fn addMesh(converter: *Converter, part: Part, suffix: []const u8, moved: [3]f32, triangles: []const Glb.Triangles, extras: ?std.json.ObjectMap) Error!void {
        const name = try std.fmt.allocPrint(converter.arena, "{s}{s}", .{ part.name, suffix });
        const at = [3]f32{ part.origin[0] + moved[0], part.origin[1] + moved[1], part.origin[2] + moved[2] };
        try converter.glb.addNode(.{
            .name = name,
            .translation = space.point(at),
            .mesh = try converter.glb.addMesh(name, triangles),
            .extras = if (extras) |object| .{ .object = object } else null,
        });
    }

    fn addFace(
        converter: *Converter,
        triangles: *Glb.Triangles,
        face: Bsp.Face,
        corners: []const [3]f32,
        placement: Bsp.TexturePlacement,
        texture: Texture,
        extent: LightExtent,
        block: usize,
    ) Error!void {
        const arena = converter.arena;
        const normal = try converter.bsp.faceNormal(face);
        const first: u32 = @intCast(triangles.positions.items.len);
        const fan = polygon.fan(corners);
        const middle = polygon.middle(corners);
        const lit = converter.lightmap.blocks.items[block].width > 1;
        for (0..corners.len + @intFromBool(fan == .middle)) |i| {
            const corner = if (i < corners.len) corners[i] else middle;
            const texel = texelAt(placement, corner);
            try triangles.positions.append(arena, space.point(corner));
            try triangles.normals.append(arena, space.direction(normal));
            try triangles.uvs.append(arena, .{ texel[0] / texture.width, texel[1] / texture.height });
            try triangles.lightmap_uvs.append(arena, converter.lightmap.uv(block, if (lit) extent.lightAt(texel) else .{ 0, 0 }));
        }
        const count: u32 = @intCast(corners.len);
        const forward = polygon.isCounterClockwise(corners, normal);
        const center: u32, const start: u32, const triangle_count: u32 = switch (fan) {
            .corner => |corner| .{ @intCast(corner), @intCast(corner + 1), count - 2 },
            .middle => .{ count, 0, count },
        };
        for (0..triangle_count) |i| {
            const a = first + (start + @as(u32, @intCast(i))) % count;
            const b = first + (start + @as(u32, @intCast(i)) + 1) % count;
            try triangles.indices.appendSlice(arena, &if (forward) .{ first + center, a, b } else .{ first + center, b, a });
        }
    }

    /// Adds the invisible walls that stop only players.
    fn addClip(converter: *Converter, solids: []const Solid) Error!void {
        if (solids.len == 0) return;
        const arena = converter.arena;
        var material: Glb.json.Material = .{ .name = "clip" };
        var extras: std.json.ObjectMap = .empty;
        try extras.put(arena, "substance", .{ .string = "none" });
        material.extras = .{ .object = extras };
        var triangles: Glb.Triangles = .{ .material = try converter.glb.addMaterial(material) };
        for (solids) |solid| for (solid.faces) |face| {
            const first: u32 = @intCast(triangles.positions.items.len);
            const normal: @Vector(3, f32) = @floatCast(face.plane.normal);
            for (face.corners) |corner| {
                const position: @Vector(3, f32) = @floatCast(corner);
                try triangles.positions.append(arena, space.point(position));
                try triangles.normals.append(arena, space.direction(normal));
                try triangles.uvs.append(arena, .{ 0, 0 });
                try triangles.lightmap_uvs.append(arena, .{ 0, 0 });
            }
            for (2..face.corners.len) |i| try triangles.indices.appendSlice(arena, &.{ first, first + @as(u32, @intCast(i)) - 1, first + @as(u32, @intCast(i)) });
        };
        var properties: std.json.ObjectMap = .empty;
        try properties.put(arena, "no_render", .{ .bool = true });
        try properties.put(arena, "players_only", .{ .bool = true });
        try converter.glb.addNode(.{
            .name = "world_clip",
            .translation = @splat(0),
            .mesh = try converter.glb.addMesh("world_clip", &.{triangles}),
            .extras = .{ .object = properties },
        });
    }

    fn materialOf(converter: *Converter, texture: *Texture, surface: Surface) Error!usize {
        const made = try texture.materials.getOrPut(converter.arena, surface);
        if (made.found_existing) return made.value_ptr.*;
        var material: Glb.json.Material = .{ .name = switch (surface.kind) {
            .solid => texture.name,
            else => |kind| try std.fmt.allocPrint(converter.arena, "{s}_{t}_{d}", .{ texture.name, kind, surface.amount }),
        } };
        var extras: std.json.ObjectMap = .empty;
        // Sound goes on into the sky and through a fence, and players do not.
        const heard = texture.kind != .hidden and !miptex.hasHoles(texture.name);
        try extras.put(converter.arena, "substance", .{ .string = if (heard) converter.sounds.of(texture.name) else "none" });
        material.extras = .{ .object = extras };
        if (texture.kind != .hidden) if (try converter.imageOf(texture, surface.kind == .added)) |image| {
            material.pbrMetallicRoughness.baseColorTexture = .{ .index = image };
            if (miptex.hasHoles(texture.name)) material.alphaMode = .MASK;
            if (texture.kind == .solid and surface.kind == .solid) if (texture.shine.ofLamp(texture.name)) |color| {
                material.emissiveTexture = .{ .index = image };
                material.emissiveFactor = color;
            };
        } else {
            try converter.diagnostics.print("texture {s} is in none of the map's wad files\n", .{texture.name});
        };
        const amount = @as(f32, @floatFromInt(surface.amount)) / 255;
        switch (surface.kind) {
            .solid => {},
            .glass => {
                material.pbrMetallicRoughness.roughnessFactor = glass_roughness;
                material.extensions = .{
                    .KHR_materials_specular = .{ .specularFactor = 1 },
                    .KHR_materials_transmission = .{ .transmissionFactor = 1 - amount },
                };
            },
            .mixed, .added => {
                material.alphaMode = .BLEND;
                material.pbrMetallicRoughness.baseColorFactor = .{ 1, 1, 1, amount };
            },
        }
        made.value_ptr.* = try converter.glb.addMaterial(material);
        return made.value_ptr.*;
    }

    /// The image of `texture`, or null if its texels are nowhere. glTF cannot
    /// add light, so with `added` it is see-through where it is dark instead.
    fn imageOf(converter: *Converter, texture: *Texture, added: bool) Error!?usize {
        const made = if (added) &texture.added_image else &texture.image;
        if (made.* == null) {
            const image = try miptex.decode(converter.arena, try converter.findTexels(texture.name) orelse return null);
            if (added) for (image.texels) |*texel| {
                texel.* = seeThroughWhereDark(texel.*);
            };
            made.* = try converter.glb.addImage(texture.name, try png.encode(converter.arena, 4, image.texels, image.width));
        }
        return made.*;
    }

    /// The texture `name` with its texels: the map's own, or a `.wad` file's.
    fn findTexels(converter: *Converter, name: []const u8) Error!?[]const u8 {
        for (0..converter.textures.len) |i| {
            const bytes = try converter.bsp.texture(i) orelse continue;
            const about = try miptex.info(bytes);
            if (about.has_texels and std.mem.eql(u8, about.name, name)) return bytes;
        }
        for (converter.wads) |wad| if (wad.find(name)) |bytes| return bytes;
        return null;
    }

    /// Adds the map's own keys, such as its title, and the name of its sky.
    fn addWorldEntity(converter: *Converter, entity: Entity) Error!void {
        var pairs: std.ArrayList(Entity.Pair) = .empty;
        for (entity.pairs) |pair| {
            // Paths on the mapper's own computer, and what is given below.
            if (!isOneOf(pair.key, &.{ "wad", "skyname" })) try pairs.append(converter.arena, pair);
        }
        try pairs.append(converter.arena, .{ .key = "skyname", .value = try sky.nameOf(converter.arena, entity) });
        try converter.addEntity(.{ .pairs = pairs.items });
    }

    /// Adds `entity` with its own class and keys, for the game to read.
    fn addEntity(converter: *Converter, entity: Entity) Error!void {
        const class = entity.class();
        if (class.len == 0) return;
        var origin = entity.numbers("origin", 3) orelse [3]f32{ 0, 0, 0 };
        if (isOneOf(class, &player_spawns)) origin[2] -= player_middle;
        try converter.addEmpty(entity, origin, try converter.keysOf(entity));
    }

    /// Adds `entity`, a place shaped as `model`, as the box round it: an empty
    /// in the middle of its floor, with its `size` in metres in Blender's axes, which are GoldSrc's.
    fn addArea(converter: *Converter, entity: Entity, model: Bsp.Model) Error!void {
        var origin = entity.numbers("origin", 3) orelse [3]f32{ 0, 0, 0 };
        var size: std.json.Array = .init(converter.arena);
        for (&origin, model.low, model.high, 0..) |*at, low, high, axis| {
            at.* += if (axis == 2) low else (low + high) / 2;
            try size.append(.{ .float = (high - low) * space.metres_per_unit });
        }
        var extras = try converter.keysOf(entity);
        _ = extras.orderedRemove("model");
        try extras.put(converter.arena, "size", .{ .array = size });
        try converter.addEmpty(entity, origin, extras);
    }

    fn keysOf(converter: *Converter, entity: Entity) Error!std.json.ObjectMap {
        var extras: std.json.ObjectMap = .empty;
        try extras.put(converter.arena, "class", .{ .string = entity.class() });
        for (entity.pairs) |pair| {
            if (!std.mem.eql(u8, pair.key, "classname")) try extras.put(converter.arena, pair.key, .{ .string = pair.value });
        }
        return extras;
    }

    fn addEmpty(converter: *Converter, entity: Entity, origin: [3]f32, extras: std.json.ObjectMap) Error!void {
        const class = entity.class();
        try converter.glb.addNode(.{
            .name = class,
            .translation = space.point(origin),
            .rotation = space.facing(entity.yaw()),
            .extras = .{ .object = extras },
        });
    }
};

/// The part of a face's texture its lightmap covers, in lightmap texels.
const LightExtent = struct {
    left: i32,
    top: i32,
    width: u32,
    height: u32,

    fn of(corners: []const [3]f32, placement: Bsp.TexturePlacement) Bsp.Error!LightExtent {
        var low: [2]f32 = @splat(std.math.inf(f32));
        var high: [2]f32 = @splat(-std.math.inf(f32));
        for (corners) |corner| for (&low, &high, texelAt(placement, corner)) |*least, *most, texel| {
            least.* = @min(least.*, texel);
            most.* = @max(most.*, texel);
        };
        var first: [2]i32 = undefined;
        var size: [2]u32 = undefined;
        for (&first, &size, low, high) |*start, *len, least, most| {
            const from = @floor(least / texels_per_light);
            const to = @ceil(most / texels_per_light);
            if (!(@abs(from) < 1e9) or !(to - from < 1e6)) return error.BadMap;
            start.* = @intFromFloat(from);
            len.* = @as(u32, @intFromFloat(to - from)) + 1;
        }
        if (placement.flags == 0 and (size[0] > face_light_max or size[1] > face_light_max)) return error.BadMap;
        return .{ .left = first[0], .top = first[1], .width = size[0], .height = size[1] };
    }

    /// Where a texel of the texture is in the lightmap; whole numbers are the middles of its texels.
    fn lightAt(extent: LightExtent, texel: [2]f32) [2]f32 {
        return .{
            texel[0] / texels_per_light - @as(f32, @floatFromInt(extent.left)),
            texel[1] / texels_per_light - @as(f32, @floatFromInt(extent.top)),
        };
    }

    /// Which of `count` stand-in textures a face with this extent shows: the
    /// same for the whole square of texture it is in, and no pattern across them.
    fn pick(extent: LightExtent, texture: Texture, count: usize) usize {
        const column = @divFloor(extent.left * texels_per_light, @as(i32, @intFromFloat(texture.width)));
        const row = @divFloor(extent.top * texels_per_light, @as(i32, @intFromFloat(texture.height)));
        return @intCast(std.hash.Wyhash.hash(0, std.mem.asBytes(&[2]i32{ column, row })) % count);
    }
};

/// The texel of the texture under `position`. Rounded once, as the original
/// compiler did: a lightmap's size hangs on it.
fn texelAt(placement: Bsp.TexturePlacement, position: [3]f32) [2]f32 {
    var texel: [2]f32 = undefined;
    for (&texel, placement.axes) |*out, axis| {
        var sum: f64 = axis[3];
        for (position, axis[0..3]) |p, a| sum += @as(f64, p) * a;
        out.* = @floatCast(sum);
    }
    return texel;
}

/// A block of one light everywhere.
fn evenly(comptime light: u8) Lightmap.Block {
    return .{ .width = 1, .height = 1, .texels = &.{@splat(light)} };
}

/// `texel` as a bright colour that covers less the darker it was.
fn seeThroughWhereDark(texel: [4]u8) [4]u8 {
    const brightest = @max(texel[0], texel[1], texel[2]);
    if (brightest == 0) return @splat(0);
    var out: [4]u8 = .{ 0, 0, 0, @intCast(@as(u32, brightest) * texel[3] / 255) };
    for (out[0..3], texel[0..3]) |*channel, value| channel.* = @intCast(@as(u32, value) * 255 / brightest);
    return out;
}

fn isOneOf(name: []const u8, names: []const []const u8) bool {
    for (names) |other| if (std.ascii.eqlIgnoreCase(name, other)) return true;
    return false;
}

const testing = std.testing;
const test_map = @import("test_map.zig");

/// The JSON of the map `options` make, converted.
fn convertTest(arena: std.mem.Allocator, options: test_map.Options, diagnostics: *std.Io.Writer) !std.json.Value {
    const result = try convert(arena, try test_map.build(arena, options), "test", &.{}, .{}, diagnostics);
    const len = std.mem.readInt(u32, result.glb[12..16], .little);
    try testing.expectEqual(result.glb.len, std.mem.readInt(u32, result.glb[8..12], .little));
    return std.json.parseFromSliceLeaky(std.json.Value, arena, result.glb[20..][0..len], .{});
}

fn findNode(root: std.json.Value, name: []const u8) ?std.json.Value {
    for (root.object.get("nodes").?.array.items) |node| {
        if (std.mem.eql(u8, node.object.get("name").?.string, name)) return node;
    }
    return null;
}

fn number(value: std.json.Value) f64 {
    return if (value == .integer) @floatFromInt(value.integer) else value.float;
}

test "a map becomes nodes Ousia knows, with its spawns at their feet" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var messages: std.Io.Writer.Allocating = .init(arena.allocator());
    const root = try convertTest(arena.allocator(), .{ .entities =
        \\{ "classname" "worldspawn" "wad" "c:\\half.wad" "skyname" "Snow" }
        \\{ "classname" "info_player_start" "origin" "40 80 36" "angle" "90" }
        \\{ "classname" "func_illusionary" "model" "*1" "origin" "0 0 40" }
        \\{ "classname" "func_buyzone" "model" "*1" }
        \\{ "classname" "light" "origin" "0 0 100" "_light" "255 255 255 100" }
    }, &messages.writer);
    try testing.expectEqualStrings("", messages.written());

    try testing.expectEqual(null, findNode(root, "world").?.object.get("extras"));
    const see_through = findNode(root, "func_illusionary_1").?;
    try testing.expect(see_through.object.get("extras").?.object.get("no_collision").?.bool);
    try testing.expectApproxEqAbs(1, number(see_through.object.get("translation").?.array.items[1]), 1e-6);
    try testing.expectEqual(null, findNode(root, "func_buyzone_1"));
    const zone = findNode(root, "func_buyzone").?.object;
    const size = zone.get("extras").?.object.get("size").?.array.items;
    const floor = zone.get("translation").?.array.items;
    // Model 1 is a floor of 32 by 32 units, from the origin along X and Y.
    for ([_]f32{ 0.8, 0.8, 0 }, size) |expected, side| try testing.expectApproxEqAbs(expected, number(side), 1e-6);
    for ([_]f32{ 0.4, 0, -0.4 }, floor) |expected, at| try testing.expectApproxEqAbs(expected, number(at), 1e-6);
    try testing.expect(findNode(root, "light").?.object.get("extensions") != null);

    const world = findNode(root, "worldspawn").?.object.get("extras").?.object;
    try testing.expectEqualStrings("snow", world.get("skyname").?.string);
    try testing.expectEqual(null, world.get("wad"));

    const spawn = findNode(root, "info_player_start").?.object;
    try testing.expectEqualStrings("info_player_start", spawn.get("extras").?.object.get("class").?.string);
    const at = spawn.get("translation").?.array.items;
    try testing.expectApproxEqAbs(1, number(at[0]), 1e-6);
    try testing.expectApproxEqAbs(0, number(at[1]), 1e-6);
    try testing.expectApproxEqAbs(-2, number(at[2]), 1e-6);

    const scene = root.object.get("scenes").?.array.items[0].object.get("extras").?.object;
    try testing.expectEqualStrings("external", scene.get("lighting").?.string);
    try testing.expectEqualStrings("test_lightmap.png", scene.get("lightmap_image").?.string);
}

test "a breakable is a mover, and one that cannot break is a wall" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var messages: std.Io.Writer.Allocating = .init(arena.allocator());
    const root = try convertTest(arena.allocator(), .{ .entities =
        \\{ "classname" "worldspawn" }
        \\{ "classname" "func_breakable" "model" "*1" "health" "15" }
    }, &messages.writer);
    const extras = findNode(root, "func_breakable_1").?.object.get("extras").?.object;
    try testing.expectEqualStrings("breakable", extras.get("class").?.string);
    try testing.expectEqual(15, number(extras.get("health").?));
    const wall = try convertTest(arena.allocator(), .{ .entities =
        \\{ "classname" "worldspawn" }
        \\{ "classname" "func_breakable" "model" "*1" "spawnflags" "1" }
    }, &messages.writer);
    try testing.expectEqual(null, findNode(wall, "func_breakable_1").?.object.get("extras"));
}

test "a texture that shines glows, and its lightmap leaves that to it" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var messages: std.Io.Writer.Allocating = .init(arena.allocator());
    for ([_]u8{ 255, 100 }) |light| {
        const root = try convertTest(arena.allocator(), .{ .texture_name = "~lamp", .light = light }, &messages.writer);
        const material = root.object.get("materials").?.array.items[0].object;
        try testing.expectEqual(light == 255, material.get("emissiveTexture") != null);
        try testing.expectEqual(light == 255, material.get("emissiveFactor") != null);
    }
}

test "the sky is solid and not drawn, and a missing texture is told" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var messages: std.Io.Writer.Allocating = .init(arena.allocator());
    const root = try convertTest(arena.allocator(), .{ .texture_name = "SKY" }, &messages.writer);
    try testing.expectEqual(null, findNode(root, "world"));
    try testing.expect(findNode(root, "world_hidden").?.object.get("extras").?.object.get("no_render").?.bool);
    try testing.expectEqualStrings("", messages.written());
    _ = try convertTest(arena.allocator(), .{ .texture_name = "crate", .has_texels = false }, &messages.writer);
    try testing.expect(std.mem.find(u8, messages.written(), "crate") != null);
}

test "glass, see-through things, and light beams are told apart" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var messages: std.Io.Writer.Allocating = .init(arena.allocator());
    const pane = "{ \"classname\" \"worldspawn\" } { \"classname\" \"func_wall\" \"model\" \"*1\" \"renderamt\" \"51\" \"rendermode\" ";
    const cases = [_]struct { mode: []const u8, texture: []const u8, material: []const u8 }{
        .{ .mode = "\"2\" }", .texture = "GlassBlue1", .material = "GlassBlue1_glass_51" },
        .{ .mode = "\"2\" }", .texture = "smoke", .material = "smoke_mixed_51" },
        .{ .mode = "\"5\" }", .texture = "glass_beam", .material = "glass_beam_added_51" },
    };
    for (cases) |case| {
        const root = try convertTest(arena.allocator(), .{
            .entities = try std.mem.concat(arena.allocator(), u8, &.{ pane, case.mode }),
            .texture_name = case.texture,
        }, &messages.writer);
        // The world's own floor has the same texture and stays solid.
        const materials = root.object.get("materials").?.array.items;
        try testing.expectEqual(2, materials.len);
        try testing.expectEqualStrings(case.texture, materials[0].object.get("name").?.string);
        try testing.expectEqual(null, materials[0].object.get("alphaMode"));
        const material = materials[1].object;
        try testing.expectEqualStrings(case.material, material.get("name").?.string);
        const extensions = material.get("extensions").?.object;
        if (extensions.get("KHR_materials_transmission")) |transmission| {
            try testing.expectApproxEqAbs(0.8, number(transmission.object.get("transmissionFactor").?), 1e-6);
            try testing.expectEqual(null, material.get("alphaMode"));
        } else {
            const factor = material.get("pbrMetallicRoughness").?.object.get("baseColorFactor").?.array.items;
            try testing.expectApproxEqAbs(0.2, number(factor[3]), 1e-6);
            try testing.expectEqualStrings("BLEND", material.get("alphaMode").?.string);
        }
    }
    try testing.expectEqual([4]u8{ 255, 127, 0, 100 }, seeThroughWhereDark(.{ 100, 50, 0, 255 }));
    try testing.expectEqual([4]u8{ 0, 0, 0, 0 }, seeThroughWhereDark(.{ 0, 0, 0, 255 }));
}

test "an invisible wall stops players alone and is not drawn" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var messages: std.Io.Writer.Allocating = .init(arena.allocator());
    var converter: Converter = .{
        .arena = arena.allocator(),
        .bsp = try .parse(try test_map.build(arena.allocator(), .{})),
        .wads = &.{},
        .sounds = .{},
        .diagnostics = &messages.writer,
        .glb = .{ .arena = arena.allocator() },
    };
    try converter.addClip(&.{try .box(arena.allocator(), @splat(0), @splat(32))});
    const extras = converter.glb.nodes.items[0].extras.?.object;
    try testing.expect(extras.get("no_render").?.bool);
    try testing.expect(extras.get("players_only").?.bool);
}

test "light that ends too early leaves a black face, not a failure" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var messages: std.Io.Writer.Allocating = .init(arena.allocator());
    _ = try convertTest(arena.allocator(), .{ .light_len = 10 }, &messages.writer);
    try testing.expect(messages.written().len > 0);
}
