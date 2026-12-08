# Third-party components and notices

The Apache-2.0 license in the repository root applies to the first-party WVU Bioinstrumentation Studio project; the root `NOTICE` gives its copyright line. The installers place copies of both (`LICENSE.txt`, `NOTICE.txt`) in the application's `resources\licenses` folder. The license and NOTICE do not change, replace, or grant licenses for third-party software.

The Windows distribution bundles or uses components including Tauri, Rust crates, Svelte, Vite, uPlot, WebView2 installation support, Arduino CLI, and the Arduino UNO R4/Renesas core and toolchain. The macOS app (planned for 1.2.0; see the [macOS support plan](MACOS_SUPPORT_PLAN.md)) bundles the same components except WebView2, which macOS replaces with its own WebKit, and carries its own Arduino runtime (below).

The Node dependency lockfile and Rust lockfile identify the exact frontend and Rust dependencies used to build the application. Their upstream licenses remain applicable. The distribution uses WebView2 installation support according to Microsoft's applicable terms.

## Offline Arduino runtime

The Arduino runtime is packaged separately as `src-tauri/resources/arduino-runtime.zip` for release builds. Runtime **revision 4** (from version 1.1.0) holds:

| Component | Version | License | Path in the runtime |
| --- | --- | --- | --- |
| Arduino CLI | 1.6.0 | GPL-3.0-only | `arduino-cli.exe` (license `arduino-cli-LICENSE.txt`) |
| Arduino serial-discovery, mdns-discovery, serial-monitor | 1.5.2, 1.1.0, 0.15.0 | GPL-3.0-only | `data/packages/builtin/tools/…` |
| Arduino dfu-discovery (with dfu-util 0.11 files and libusb 1.0.26) | 0.1.2 | GPL-3.0-only (GPL-2.0-or-later, LGPL-2.1-or-later parts) | `data/packages/builtin/tools/dfu-discovery/0.1.2/` |
| Exuberant Ctags, Arduino build | 5.8-arduino12 | GPL-2.0-or-later | `data/packages/builtin/tools/ctags/5.8-arduino12/` |
| GNU Arm Embedded Toolchain (GCC 7.2.1, Binutils, Newlib, GDB) with statically linked GMP, MPFR, MPC, isl, libiconv, Expat, zlib | 7-2017q4 | GPL-3.0-or-later and others (`share/doc/gcc-arm-none-eabi/license.txt`) | `data/packages/arduino/tools/arm-none-eabi-gcc/7-2017q4/` |
| Arduino UNO R4 core (ArduinoCore-renesas, with ArduinoCore-API 1.5.2) | 1.6.0 | MIT, LGPL-2.1-or-later and others | `data/packages/arduino/hardware/renesas_uno/1.6.0/` |
| BOSSA uploader (bossac), Arduino build | 1.9.1-arduino5 | BSD-3-Clause | `data/packages/arduino/tools/bossac/1.9.1-arduino5/` |

The archive root also carries the Arduino CLI release's own `LICENSE.txt` as `arduino-cli-LICENSE.txt` (GPLv3) and the GNU `GPL-2.0.txt` and `LGPL-2.1.txt`; the other upstream license and notice files stay in place inside the archive. OpenOCD 0.11.0-arduino2 and dfu-util 0.11.0-arduino5, which revision 3 (versions 1.0.0 to 1.0.2, Arduino CLI `1.5.2-rc.1`) carried, were removed in revision 4: the UNO R4 WiFi uploads with bossac and never uses them.

The installed application includes `src-tauri/resources/licenses/BUNDLED_COMPONENTS.txt`, which gives each component's version, license, path and upstream source, and the upstream BOSSA license (`bossac-LICENSE.txt`), because the Arduino BOSSA package does not carry that license file. `release/arduino-runtime-entries.json` pins the license files and their SHA-256 values; `release/arduino-runtime-4.inventory.txt` lists every license file in the archive.

### macOS runtime

The macOS app carries `src-tauri/resources/arduino-runtime-macos.zip` (installed as `resources/arduino-runtime.zip` inside the app), **macOS runtime revision 1**, platform `macos-x86_64`. It holds the same components and versions as Windows revision 4, in Arduino's x86_64 macOS builds, shipped unchanged (none rebuilt, re-signed or merged): `arduino-cli` and the tools without `.exe`, with the same license files at the same paths, except the compiler's `share/doc/gcc-arm-none-eabi/license.txt`, which is Arm's macOS text. openocd and dfu-util are removed before packaging, as on Windows. Differences in what the programs contain:

- The GNU Arm toolchain links GMP, MPFR, MPC, isl, Expat and zlib statically, as on Windows, but not GNU libiconv: the macOS programs use macOS's own libiconv. GDB also links GMP and MPFR. cc1, cc1plus and lto1 contain GCC's own in-tree zlib 1.2.11, part of GCC's source.
- Arduino CLI and serial-discovery are built with cgo; they and dfu-discovery link only macOS system libraries and frameworks (dfu-discovery links libusb 1.0.26 statically, as on Windows).
- The core's `drivers/dpinst-*.exe` are Windows programs; they are in the macOS runtime only because Arduino's core package carries them, and macOS never runs them.

The app includes `src-tauri/resources/licenses/BUNDLED_COMPONENTS-macos.txt`, installed as `BUNDLED_COMPONENTS.txt` (`src-tauri/tauri.macos.conf.json` maps it), and the same `bossac-LICENSE.txt`. `release/arduino-runtime-entries-macos.json` pins the license files; `release/arduino-runtime-macos-1.inventory.txt` lists them with every Mach-O file's architecture and signature.

## Corresponding source

Every release that carries the runtime publishes `WVU-Bioinstrumentation-Studio-<version>-third-party-sources.zip` and its `.sha256` beside its installers; for version 1.1.0 that is `WVU-Bioinstrumentation-Studio-1.1.0-third-party-sources.zip`, attached to the GitHub release. `scripts/build_third_party_sources.ps1` builds it from `release/third-party-sources.json`; it holds the source of every GPL and LGPL component (with the Go modules of the Go programs, vendored, and the toolchain's statically linked host libraries), the BOSSA license, the GNU license texts, `SHA256SUMS.txt`, and a `README.txt` with clear build directions and a written offer valid for at least three years. Requests go through the repository's "Request corresponding source" issue form.

The macOS app's bundle is `WVU-Bioinstrumentation-Studio-<version>-macOS-third-party-sources.zip`, published beside the disk image and the Windows bundle. `scripts/build_third_party_sources.ps1` builds it, on macOS or Windows, from `release/third-party-sources-macos.json`: the same source tarballs and vendored Go modules as the Windows bundle (the programs come from the same tags), with macOS build directions, the macOS download URLs and build information, and no GNU libiconv, which the macOS programs do not contain.

`release/third-party-sources-runtime3.json` describes the bundle for 1.0.0 to 1.0.2. For the OpenOCD and dfu-util builds in that runtime, Arduino has not published the exact source and the maintainers do not hold it: that bundle contains the closest upstream releases and Arduino's build scripts and sources as found, says so, and states that requests for the exact build sources are forwarded to Arduino and anything received is published. That bundle, `WVU-Bioinstrumentation-Studio-1.0.x-third-party-sources.zip`, and its `.sha256` are attached to the GitHub releases v1.0.0, v1.0.1, and v1.0.2.

## Before publishing

Before publishing or updating a public distribution, maintainers must verify the exact Arduino CLI license copy, the component-specific BOSSA notice, and the retained upstream notices for the core, compiler, discovery tools, and WebView2 redistribution artifact. Run `scripts/audit_bundled_runtime_notices.ps1`; it fails when a reviewed license file or required runtime entry is absent or changed, when the archive holds a tool folder without a reviewed notice, or when `BUNDLED_COMPONENTS.txt` does not name the bundled versions. For the macOS runtime run it with `-ArchivePath src-tauri/resources/arduino-runtime-macos.zip -EntriesPath release/arduino-runtime-entries-macos.json -NoticeFile BUNDLED_COMPONENTS-macos.txt`; it then also requires the notice to name the platform and no Windows programs. Run `scripts/check_third_party_sources.ps1` (it covers both platforms), and publish each platform's source bundle with its installers. This document does not grant or infer third-party licenses.
