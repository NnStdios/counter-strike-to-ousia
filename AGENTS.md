# AGENTS.md

Instructions for AI coding agents working on counter-strike-to-ousia.

- The rules of Ousia's `AGENTS.md` hold here: its hard rules, code style, and testing.
- **What it is:** a small command that turns CS 1.6 maps into glTF maps for Ousia. Other versions of the game get a converter of their own, such as `counter-strike-2-to-ousia`.
- **Keep it simple and on its own.** It has no dependencies and imports neither Ousia nor Agon: a `.glb` as Ousia's `doc/MAPS.md` describes is all that passes between them. Entities keep the names the original game gave them; what they mean is for each game to say.
- **Bring maps over as they are.** Changing them is for Blender.
- **Never commit** maps, textures, or anything made from them. Tests make their own (`src/test_map.zig`).
- The plan is in Agon's `TODO.md`, step 10.2B and those after it.
- Repo and command names have hyphens (`counter-strike-to-ousia`), names in Zig underscores.
