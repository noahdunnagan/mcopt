Ultra-Apple @VERSION@

A Minecraft performance mod for Apple Silicon Macs. Sodium is optional. VERY MUCH ALPHA: expect bugs, and back up your
worlds.

You need
- An Apple Silicon Mac (M1 or newer) on macOS 26 or later
- Java 25 (the official launcher and Prism download it for 26.3; nothing to install)
- Minecraft: Java Edition 26.3
- Fabric Loader 0.19.5 or newer for 26.3

Install
1. Install Fabric for Minecraft 26.3: https://fabricmc.net/use/installer/
   (or in Prism Launcher: new instance, version 26.3, loader Fabric)
2. Put Ultra-Apple-@VERSION@.jar in your mods folder.
   Official launcher: ~/Library/Application Support/minecraft/mods
   (in Finder: Go > Go to Folder, paste that path; create the mods folder if it's missing)
   In Prism: Edit the instance > Mods > Add file.
3. Start Minecraft with the Fabric profile.

Sodium is optional and does not by itself disable Ultra-Apple's Metal renderer. For shader packs, install Iris with its required
matching Sodium version, or Vitrail with matching Sodium and Fabric API. Ultra-Apple selects OpenGL when Iris is present and
prefers Vulkan when Vitrail is present. If both shader mods are installed, Iris is chosen by default; set
mcopt.compat.backend=vulkan in
config/mcopt.properties to choose Vitrail. For another OpenGL-only mod, set mcopt.compat.backend=opengl (the older
mcopt.compat.opengl=true setting also works). Iris and Distant Horizons configured for OpenGL select that backend
automatically. Without a shader mod or compatibility setting, Ultra-Apple uses its Metal renderer by default. The mod itself does
not require Fabric API; Vitrail and some other mods do.
Ultra-Apple disables its Metal renderer for shader mods but keeps backend-independent optimizations. Iris uses OpenGL; Vitrail
uses Vulkan. Shader packs do not currently run on Ultra-Apple's native Metal renderer.
Put the shader pack .zip in the instance's shaderpacks folder, then select it in Iris's Shader Packs page or Vitrail's
page in Video Settings. Restart Minecraft after changing mcopt.compat.backend.
Distant Horizons runs on the Metal renderer next to Ultra-Apple's own terrain. With DH set to its OpenGL renderer, Ultra-Apple
switches its renderer off for it.

The jar is a mod, not an app: double-clicking it only shows these install steps.

For the most fps: Options > Video Settings, VSync off and Max Framerate Unlimited.
Shows an fps counter in the top-left corner (hidden with F1 or F3; fn + F1 or fn + F3 on a Mac keyboard).

On a computer the mod can't run on (not an Apple Silicon Mac, or macOS older than 26), the game stops at launch
and says what's missing; remove the Ultra-Apple jar from the mods folder to play there.
To check it's working: press F3 (fn + F3 on a Mac keyboard); the bottom right says Metal 3 (Ultra-Apple).

The first launch writes config/mcopt.properties in your game folder (in Prism, the instance's minecraft/config
folder); profile=none there turns the perf profile off.
To switch Ultra-Apple's renderer off, add mcopt.metal=false to that file (or launch with -Dmcopt.metal=false).

Licence: Apache-2.0 (LICENSE, NOTICE).
