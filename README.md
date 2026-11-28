# Ultra-Apple

> [!NOTE]
> Ultra-Apple no longer requires Sodium 🎉

A Minecraft performance mod for Apple Silicon Macs. Since 0.3.0-alpha.1 it draws the world with its own Metal renderer.
**Very much alpha:** expect bugs, and back up your worlds.

## Requirements

- An Apple Silicon Mac on macOS 26 or later
- Java 25 (the official launcher and Prism download it for 26.3; nothing to install)
- Minecraft 26.3 with Fabric Loader 0.19.5 or newer

## Install

1. Install Fabric for Minecraft 26.3: https://fabricmc.net/use/installer/ (or in Prism Launcher: new instance, 26.3,
   loader Fabric).
2. Download the Ultra-Apple jar from [Releases](../../releases).
3. Put it in `~/Library/Application Support/minecraft/mods`. Create the `mods` folder if it's missing
   (Finder: Go > Go to Folder). In Prism: Edit the instance > Mods > Add file.
4. Start Minecraft with the Fabric profile.

Sodium is optional and does not by itself disable Ultra-Apple's Metal renderer. For shader packs, install Iris with its required
matching Sodium version, or Vitrail with matching Sodium and Fabric API. Ultra-Apple selects OpenGL when Iris is present and
prefers Vulkan when Vitrail is present. If both shader mods are installed, Iris is chosen by default; set
`mcopt.compat.backend=vulkan` in
`config/mcopt.properties` to choose Vitrail. For another OpenGL-only mod, set `mcopt.compat.backend=opengl` (the older
`mcopt.compat.opengl=true` setting also works). Iris and Distant Horizons configured for OpenGL select that backend
automatically. Without a shader mod or compatibility setting, Ultra-Apple uses its Metal renderer by default. The mod itself does
not require Fabric API; Vitrail and some other mods do.

To check it's working: press F3 (fn + F3 on a Mac keyboard); the bottom right says `Metal 3 (Ultra-Apple)`.

Shows an fps counter in the top-left corner (hidden with F1 or F3; fn + F1 or fn + F3 on a Mac keyboard).

## Shader packs

1. For OpenGL, install [Iris](https://modrinth.com/mod/iris) with its required matching [Sodium](https://modrinth.com/mod/sodium).
   For Vulkan, install [Vitrail](https://modrinth.com/mod/vitrail-shaders), matching Sodium, and [Fabric API](https://modrinth.com/mod/fabric-api).
   Use versions built for Minecraft 26.3.
2. Put the shader pack `.zip` in the instance's `shaderpacks` folder.
3. Select it in Iris's Shader Packs page or Vitrail's page in Video Settings.

Ultra-Apple detects Iris and Vitrail at startup and chooses the backend each one needs. If both are installed, Iris is selected
by default; set `mcopt.compat.backend=vulkan` in `config/mcopt.properties` to use Vitrail. Restart Minecraft after changing
that setting. Shader packs currently use Minecraft's OpenGL or Vulkan renderer, so Ultra-Apple's native Metal renderer is off
while they are active.

## Settings

- The perf profile is on by default.
- `profile=none` in `~/Library/Application Support/minecraft/config/mcopt.properties` (in Prism, the instance's
  `minecraft/config` folder) turns it off. The first launch writes that file.
- Far terrain is an experimental opt-in: `mcopt.lod=true` in the same file, for Macs with 10 or more GPU cores.

## Numbers

fps spinning / flying, same test world, 1920x1080, render distance 16, VSync off, at least two runs each:

| Mac | vanilla | Sodium 0.9.3 | 0.2.0-alpha.3 | 0.3.0-alpha.1 |
|---|---|---|---|---|
| Mac mini M4 (10-core GPU, 16 GB) | 156 / 146 | 275-281 / 253-267 | 1202-1223 / 1068-1074 | 1209-1211 / 1068-1069 |
| MacBook Neo (A18 Pro, 5-core GPU, 8 GB) | 79-81 / 69-72 | 133-146 / 85-91 | 514-579 / 422-449 | 591-638 / 477-504 |
| Mac mini M6 (12-core GPU, 16 GB) | 297-328 / 283-291 | 454-460 / 406-413 | 1988-1991 / 1738-1742 | 2020-2022 / 1690-1704 |

The mini and Neo cells ran on 6c133ecc, whose only difference from 9865a0a3 is vGroup, which is gated off on those GPUs. The Neo's vanilla and Sodium cells come from the da566d00 run. This build differs from 9865a0a3 only in code that runs when Distant Horizons is installed.

For the most fps: Options > Video Settings, VSync off and Max Framerate Unlimited. The numbers above are with VSync off.

## Known issues

- Iris needs Minecraft's OpenGL backend; Vitrail needs Vulkan. Ultra-Apple disables its Metal renderer for either route while
  keeping backend-independent optimizations. Set `mcopt.compat.backend=opengl` or `vulkan` to choose manually. The Iris
  route uses only OpenGL so Minecraft cannot silently fall back to Vulkan after OpenGL fails. The Vitrail route tries
  Vulkan first and keeps Minecraft's OpenGL fallback. `mcopt.metal=false` alone disables Ultra-Apple's renderer but leaves
  Minecraft's backend order unchanged. `mcopt.metal=true` overrides automatic compatibility selection.
- Iris and Vitrail shader packs use Minecraft's OpenGL or Vulkan path; shader packs do not currently run on Ultra-Apple's native
  Metal renderer.
- Distant Horizons runs on the Metal renderer next to Ultra-Apple's own terrain. With DH set to its OpenGL renderer, Ultra-Apple
  switches its renderer off for it.
- Far terrain is experimental. On Macs with fewer than 10 GPU cores, it costs most of the fps.

## Plans

- Far terrain on by default, with tiers for smaller Macs
- Native Metal shader-pack support
- Faster world generation (native noise, bit-exact)
- More exact server-tick and chunk optimizations, held for later alphas
- Faster startup
- Wider hardware testing

## Licence and credits

[Apache License 2.0](LICENSE). Keep the [NOTICE](NOTICE) file with any copy, and credit the Ultra-Apple contributors.
