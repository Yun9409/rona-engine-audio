# rona-engine-audio

Prebuilt Android `arm64-v8a` static 16KB-page-aligned native audio cloning binaries compiled from [`0xShug0/audio.cpp`](https://github.com/0xShug0/audio.cpp) (`v0.9.9`) with the `zonos3` model composite and ARM64 NEON acceleration enabled.

## Packaged Binaries
- `libaudio_cli.so` — standalone static `audiocpp_cli` binary for Android `ProcessBuilder` crash-isolated execution
- `libaudio_server.so` — standalone static `audiocpp_server` binary for persistent localhost HTTP synthesis with speaker embedding cache

## Guarantees
- `BUILD_SHARED_LIBS=OFF`, `GGML_STATIC=ON`, `ANDROID_STL=c++_static` (zero `libggml*.so` or `libc++_shared.so` collisions with `rona-engine-llamacpp` / `rona-engine-sdcpp`)
- Linked with `-Wl,-z,max-page-size=16384 -Wl,-z,common-page-size=16384` and verified via `scripts/verify_elf_16kb.py` (`PT_LOAD` and `PT_GNU_RELRO` 16KB page compatibility)
