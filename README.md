# counter-strike-to-ousia

Converts Counter-Strike 1.6 and Half-Life maps (`.bsp` version 30) to maps for the [Ousia](https://github.com/nnstdios/ousia) engine, as a `.glb` that Blender opens too. It needs neither engine nor game to build, only Zig 0.17.

```sh
zig build run -- <Half-Life>/cstrike/maps/de_dust2.bsp converted
```

writes `converted/de_dust2.glb`, `converted/de_dust2_lightmap.png`, and the map's sky, `converted/skies/des.hdr`, which other maps may share. Run it on the map in the game's own folder, as the textures and the sky are found from there. A map converted before is kept, as you may have changed it: add `--overwrite` to lose those changes.

Your own copy of the game is the source. The maps, textures, and sounds are Valve's, or their makers': do not share or commit what this writes without their leave.

## What comes over

| In the map | In the `.glb` |
|---|---|
| Its shape | One mesh for the world and one for each brush entity, at 1 unit = 2.5 cm: a player is 0.8 by 1.8 m and jumps and gaps are what they were |
| Textures | From the map or its `.wad` files, as bright as the game shows them at its default settings. Names starting with `{` have holes, and `-0` to `-9` take turns at random |
| See-through things | What is faded or adds its light in the game is see-through here too. Glass, told by `glass` or `window` in its texture's name, is real glass |
| What things sound like | Metal, wood, tile, glass, gravel, carpet, or concrete, by the texture's name, from the game's own `sound/materials.txt` |
| Light | The map's own, as one lightmap image. Styles that flicker or switch are at their normal brightness |
| Lamps and the sun | Lights, unused until you light the map again (below). Their strength is close, not equal |
| Textures that shine | The compiler lit all faces of a lamp's texture fully and alike, which nothing else is, so such a texture glows by itself (`emissiveTexture`). Ousia finds the light it gave the map by that |
| The sky's pictures | One image all round, as a Radiance `.hdr`, as bright as the game shows them. The entity `worldspawn` names it in `skyname` |
| Sky and other hidden surfaces | Solid and not drawn, in meshes ending in `_hidden` |
| Invisible walls (`clip`) | The mesh `world_clip`, which stops players and nothing else. A compiled map keeps only where a player fits, not these walls, so they are worked back out of that: the shapes differ from the maker's, but they stop you in the same places |
| Water | Drawn and not solid, in meshes ending in `_water` |
| Breakables and doors | Ousia's movers: shots break them after the damage they stood in the game, and walking into a door or using it opens it, away from the player, at its own speed and as long. One with a name waits for what is linked to it, as in the game. Not yet: what only the bomb breaks, and doors that turn about a level axis; both are solid and stay put |
| Buttons | Movers too, pressed with a use or a touch as in the game |
| Links between them | The keys `target`, `targetname`, `killtarget`, and `delay`, as they are, for the game to follow. Not yet: `master` |
| Areas: every `trigger_`, buy zones, bomb sites, rescue zones, and ladders | An empty in the middle of the floor of the box round it, with its `class`, keys, and `size` in metres |
| Every other entity | An empty with its `class` and keys, for the game to read. Player spawns are at the feet |

Not yet: decals. The few ladders that stand at an angle to the map's axes are the upright box round them.

## Changing a map

Open the `.glb` in Blender, change it, and export it as Ousia's `doc/MAPS.md` says. The light is a picture of how the map was: move a wall or a lamp and its old shadows stay. To light the map again, set the scene's custom property `lighting` from `external` to `bake`; Ousia then uses the lamps and the sun.

## Code

`src/main.zig` finds the files; `src/convert.zig` turns a map (`Bsp.zig`, `Wad.zig`, `miptex.zig`, `entities.zig`, `movers.zig`, `Fade.zig`, `SoundMaterials.zig`, `Shine.zig`, `clip.zig`, `Solid.zig`) into a glTF (`Glb.zig`, `Lightmap.zig`, `png.zig`, `lights.zig`); `src/sky.zig` turns the sky's six pictures (`tga.zig`) into one. `zig build test` runs the tests, on small maps made by `src/test_map.zig`.

# ☦

```
   Ὤ
 Ὁ   Ν
Ι̅Ϲ̅ │ Χ̅Ϲ̅
───┼───
ΝΙ │ ΚΑ
   ☦
```

Εἰς δόξαν τοῦ Θεοῦ<br>
*To the glory of God*

Τῇ Ὑπεραγίᾳ Θεοτόκῳ δόξα<br>
*Glory to the Most Holy Theotokos*

Δόξα τῷ Θεῷ πάντων ἕνεκεν<br>
*Glory to God for all things*

ΑΜΗΝ

☦

