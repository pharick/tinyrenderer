# tinyrenderer

A software rasterizer written in [Odin](https://odin-lang.org), following the
[tinyrenderer tutorial](https://haqr.eu/tinyrenderer/) by Dmitry V. Sokolov.
No GPU APIs: every pixel is computed on the CPU and then shown in a native window
(macOS, Windows or Linux).

## Features

- OBJ model loading and TGA texture loading
- Triangle rasterization with a z-buffer and perspective-correct interpolation
- Programmable vertex/fragment shader interface
- Phong lighting with diffuse, specular and glow maps
- Tangent-space normal mapping
- Shadow mapping for a directional light
- Orbit camera controlled with the mouse

## Building

Requires the [Odin compiler](https://odin-lang.org/docs/install/). The window layer for each OS lives in
`src/platform/`: AppKit on macOS, Win32 on Windows, and X11 on Linux (it also runs on Wayland through
XWayland). On Linux, install the X11 development headers first, e.g. `sudo apt install libx11-dev`.

macOS and Linux:

```sh
./build.sh          # debug build with address sanitizer
./build.sh release  # optimized build
```

Windows (debug build without the address sanitizer, or `release`):

```bat
build.bat
build.bat release
```

Run it from the repository root, so the `assets/` paths resolve:

```sh
./build/tinyrenderer        # build\tinyrenderer.exe on Windows
```

TGA textures are git-ignored. Put the `diablo3_pose_*.tga` maps from the
[original tutorial's repository](https://github.com/ssloy/tinyrenderer) into `assets/`.

## Controls

- Left mouse drag: orbit around the model
- Scroll: zoom in and out

When the window closes, the last frame is saved as `output.tga`, along with the depth buffer
(`zbuff.tga`) and the shadow map (`shadow.tga`).
