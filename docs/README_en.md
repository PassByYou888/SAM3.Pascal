# docs — index

- [`architecture_en.md`](architecture_en.md) — system architecture: how the C++ engine, `sam3_service.exe`, the LingoFuse IPC channel, the Pascal client library and the demo suites fit together (with Mermaid diagrams).
- [`build-cpp_en.md`](build-cpp_en.md) — building the C++ engine and `sam3_service.exe`, model download and deployment layout, environment variables and dependencies.
- [`build-pascal_en.md`](build-pascal_en.md) — dependency closure on the Pascal side, building with Lazarus and Delphi, runtime file staging, running demos with `--auto`.
- [`api_en.md`](api_en.md) — the `Z.Sam3.*` client library API: protocol constants, request/response records, `TSam3_Client` methods, geometry / morphology / post-processing / raster helper units.
- [`module-map_en.md`](module-map_en.md) — unit map: the 6 units in `src/`, the 320 files in `dep/` by family, the demo `Common` units, the `cpp/` tree.
- [`verification_en.md`](verification_en.md) — build verification record: closure export, gate checks, 31/31 Lazarus builds, 30/30 Delphi builds, end-to-end smoke run and screenshot redaction record.
- [`screenshots_en.md`](screenshots_en.md) — index of the 59 screenshots and the redaction note.

Chinese originals carry the same base name without the `_en` suffix. The C++ engine keeps its own documents: `cpp/README.md` (English, build and Python binding), `cpp/MODELS.md` (Chinese, model list and download), `cpp/SAM3CPP_知识库.md` (Chinese, implementation notes and troubleshooting), `cpp/SAM3CPP_CAPABILITY_REPORT.md` (capability and measurement report), `cpp/sam3_service_lf/README.md` (English, service notes).