# Credits & Licensing

**Hypostasis** is licensed under **GPL-2.0-or-later** (see [LICENSE](LICENSE) and [docs/licensing.md](docs/licensing.md)).
No Apple firmware, IPSWs, or boot ROMs (`AVPBooter*`, `AVPSEPBooter*`) are included in this repository.

## Upstream & Reference Projects

| Project | Authors / Maintainers | License | Role in Hypostasis |
| --- | --- | --- | --- |
| [Leviidev/Henge](https://github.com/Leviidev/Henge) | Leviidev & contributors | GPL-2.0-or-later | Core ARM64→ARM64 JIT engine, software MMU, Metal PVG replay, iOS app foundation |
| [MakrSas/Monolith](https://github.com/MakrSas/Monolith) | MakrSas & contributors | GPL-2.0-or-later | Clean-room APFS tooling, GXF/SEP & non-Mac Apple guest integration |
| [theccraft-git/SiliconShift](https://github.com/theccraft-git/SiliconShift) | theccraft-git & contributors | GPL-2.0-or-later | Direct upstream base repository (`d400d01`) |
| [the6u6/HengeA12-AI-made](https://github.com/the6u6/HengeA12-AI-made) | the6u6 & contributors | GPL-2.0-or-later | Donor patches for A13 (Armv8.4: `FRINTTS`, `SB`) and tight 3–4 GB RAM budgets (planned in Task 4) |
| [Lakr233/vphone-cli](https://github.com/Lakr233/vphone-cli) | Lakr233 & contributors | See `third_party/vphone-patcher` | Modern cloudOS/vphone guest pipeline (optional, guarded behind `HYPOSTASIS_WITH_VPHONE`) |
| [Leviidev/Husk](https://github.com/Leviidev/Husk) | Leviidev & contributors | GPL-2.0-or-later | `libslirp`, `glib`, `libintl`, `pcre2`, `libhusk_rppairing.a`, `StikJIT` (MPL-2.0) |
| [AppleHax/Inferno](https://git.chefkiss.dev/AppleHax/Inferno) | ChefKiss / Visual Ehrmanntraut & team | GPL-3.0 / AGPL-3.0 | **Hardware documentation / reference only — NO code copied** (license separation) |

Per-file provenance for third-party libraries (`usbmuxd`, `idevicerestore`, `libirecovery`, `libimobiledevice`, `libplist`, `libzip`, `mbedtls`, `tcg-apple-jit.h`, `StikJIT`, `idevice`) is documented in [docs/licensing.md](docs/licensing.md).
