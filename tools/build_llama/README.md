# build_llama

Builds llama.cpp (tag `b13024`) for iOS arm64 into `Vendor/MoryxLlama.xcframework`, which the app links.

```sh
tools/build_llama/build.sh
```

- Run it once after cloning, because `Vendor/` is git-ignored. It needs `uv`, which installs cmake and ninja
  into `tools/build_llama/.work/venv`.
- Metal shaders are embedded as source and compiled at runtime (`GGML_METAL_EMBED_LIBRARY`), so the Metal
  toolchain isn't needed.
- It includes llama.cpp's `common/` library, which has the DSpark speculative driver, plus `shim/`: Moryx's C API
  (`moryx_llama.h`: `mx_load`, `mx_generate`, `mx_free`), whose decode loops are ported from
  `examples/speculative-simple`.
