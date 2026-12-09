# macOS support plan

**Status: Step 1 done; Steps 2 and 3 implemented on branch `macos-support` (2026-12-08), not yet merged or tested on Windows. Step 4 done: runtime built, hardware-tested and license-reviewed. Step 5 done: universal ad-hoc-signed app and DMG, release script, Gatekeeper trial. Step 6 done: macOS CI job. Step 7 done: user, developer and release documentation. Steps 8 and 9 not started.** Written on **2026-12-07** against `master` at `281cbd3` (1.1.0 prepared, not released), from a read of the source, runs of the portable PowerShell checks on an Apple Silicon MacBook, and upstream download pages. File and function references below were checked on that date; line numbers drift, so search by function name.

Statements marked **Uncertain** could not be confirmed from upstream sources or local tests. Statements marked **Check** are things to confirm while doing the step.

Contents:

1. [Purpose, decisions and principles](#1-purpose-decisions-and-principles)
2. [Step 0: prerequisites](#2-step-0-prerequisites)
3. [Step 1: feasibility checks](#3-step-1-feasibility-checks)
4. [Step 2: backend platform work](#4-step-2-backend-platform-work)
5. [Step 3: frontend](#5-step-3-frontend)
6. [Step 4: the macOS Arduino runtime](#6-step-4-the-macos-arduino-runtime)
7. [Step 5: packaging and unsigned distribution](#7-step-5-packaging-and-unsigned-distribution)
8. [Step 6: continuous integration](#8-step-6-continuous-integration)
9. [Step 7: documentation](#9-step-7-documentation)
10. [Step 8: hardware testing on macOS](#10-step-8-hardware-testing-on-macos)
11. [Step 9: release and course rollout](#11-step-9-release-and-course-rollout)
12. [Open risks](#12-open-risks)

## 1. Purpose, decisions and principles

### Purpose

The application runs only on Windows x64 (NSIS and MSI installers). Students with MacBooks cannot use it on their own computers. This plan lists every step needed to ship a macOS version and to verify it on hardware.

### Decisions (maintainer, 2026-12-07)

- **Full application on macOS**, including **Restore WVU Firmware** and **Verify Firmware**, with Mac Arduino tools bundled. Mac students do not depend on a Windows lab PC to fix a board.
- **One universal app** for Apple Silicon and Intel Macs.
- **No Apple Developer account and no cost** (decided 2026-12-08). The app is distributed **unsigned by Apple**: ad-hoc signed only, not notarized. Students open it the first time through **System Settings → Privacy & Security → Open Anyway**. Signing and notarization can be added to a later release without other changes (see [Open risks](#12-open-risks)).
- **Timing.** Start after 1.1.0 is released and after Step 1 (Tauri 2.12) of the [Dependency upgrade plan](DEPENDENCY_UPGRADE_PLAN.md), so the platform work is not done against a Tauri version about to change. Ship as **1.2.0** for Windows and macOS from one tagged commit.

### Principles

- **Windows behavior and data locations do not change.** Every macOS change goes behind `cfg(target_os = "macos")` / `cfg(not(windows))`, or into a shared helper whose Windows branch is today's code, moved without edits. 1.0.x and 1.1 catalogs, calibrations, logs and the extracted runtime stay where they are on Windows.
- **All [AGENTS.md](../AGENTS.md) invariants apply on both platforms:** raw BMEG samples authoritative and independent of plotting; `Timed` / `UntilStopped`; storage protection, protocol integrity checks, serial-fault cleanup and the seven-second no-data safeguard; D4/D5/D6 active HIGH and safe LOW, RED and IR never HIGH together; native RA4M1 USB with the pinned-core shim; absolute deadlines, measured timestamps, bounded queues, nonblocking transmit; recovery enablement independent of firmware readiness; Verify never uploads; failed operations release serial ownership and busy state; Tauri argument names aligned with the frontend.
- **Firmware does not change for macOS.** The reference sketch, its SHA-256 and build ID `0x00010007` are host-independent (`firmware/reference_unor4wifi/reference_unor4wifi.ino` is pinned to LF line endings). A board restored on either platform is the same board.
- **The macOS Arduino runtime is pinned, inventoried and license-audited** like the Windows one: exact versions, SHA-256 per download, an inventory file, notices and a source bundle. Never "latest".
- **Teaching use only, not a medical device**: keep this language in every new text, installer and release note.

## 2. Step 0: prerequisites

1. **No Apple account is needed.** The app is ad-hoc signed during the build (`codesign --sign -`), which needs no certificate; Apple Silicon Macs refuse to run arm64 code without at least that. Consequences for students, documented in Step 7 and tested in Step 8:
   - The first time they open each new version, macOS refuses it ("cannot verify that it is free of malware"). They open **System Settings → Privacy & Security**, click **Open Anyway** and confirm with their password. Since macOS 15 the Control-click → Open shortcut no longer bypasses this.
   - Macs managed by an organization may forbid apps from unidentified developers. Students' own Macs allow the Open Anyway route.
   - The release publishes the DMG's SHA-256 (`<dmg>.sha256`, as the Windows ZIP has one), so a student can check the DMG before overriding the warning.
2. **Scope change.** When the work starts, the maintainer updates the "Windows teaching software" statements in [AGENTS.md](../AGENTS.md), the [README](../README.md) and [SECURITY.md](../SECURITY.md) (Step 7 lists the rest).
3. **Minimum macOS version.** Proposed: macOS 13 Ventura. **Check** in Step 1 that Tauri 2, arduino-cli 1.6.0 and the core's tools support it.
4. **Test hardware.** The Apple Silicon MacBook lent by IT, an **Intel Mac** (borrow from IT) for the Intel half of the universal app, UNO R4 WiFi boards, a USB-C to USB-C cable, a common USB-C hub, an exFAT USB stick, and the logic analyzer used for the Windows timing checks.

## 3. Step 1: feasibility checks

No product code in this step. The result is a one-page note added to this plan.

1. **Arduino tools for macOS.** From Arduino's package index, list the darwin builds of arduino-cli `1.6.0`, `arduino:renesas_uno` `1.6.0` and each tool it depends on (`arm-none-eabi-gcc` `7-2017q4`, `bossac` `1.9.1-arduino5`, `ctags`, `serial-discovery`, `mdns-discovery`, `dfu-discovery`, `serial-monitor`), with host architecture, URL and SHA-256.
   - Expected: arduino-cli has native arm64 and x86_64 builds. Arm published `gcc-arm-none-eabi 7-2017-q4` for macOS as **x86_64 only**, so on Apple Silicon the compiler needs **Rosetta 2**. **Uncertain:** whether `bossac` and `ctags` are also x86_64 only.
2. **Compile and upload by hand** on the Apple Silicon Mac with a scratch arduino-cli install outside the repository (a test board, not a course board): compile the reference sketch after applying the native-USB `SerialUSB::write_raw` shim (the text is in `apply_native_usb_core_compatibility_patch`, `src-tauri/src/arduino_runtime.rs`), upload through the double-reset flow, and confirm the board returns as PID `0x006D`. Record whether Rosetta was needed and the compile time.
3. **Serial enumeration.** The `serialport` 4.9 crate lists both `IOCalloutDevice` (`/dev/cu.*`) and `IODialinDevice` (`/dev/tty.*`) for each USB device (confirmed in its `posix/enumerate.rs`). **Check** that `arduino-cli board list --format json` reports only `cu.*`.
4. **The interface with the Simulator.** Run `npm run tauri dev` on macOS with the placeholder runtime and list what breaks. Expected from the code: app data locations, Show in folder, the startup-failure dialog, fonts and Cmd+Q (Step 2).
5. **Gatekeeper trial.** Build an ad-hoc-signed test app that contains a zip of the Step 1 tools, put it in a DMG, download it through a browser (so it is quarantined) onto a Mac that has never run it, and open it on the minimum and the latest supported macOS:
   - Record the exact Open Anyway steps and texts for the student instructions, from an administrator and from a standard account.
   - **Uncertain:** whether tools the app extracts from the zip itself run without their own Gatekeeper prompt. Files written by an app normally carry no quarantine attribute, so they are expected to run; confirm it.
   - Record each tool's existing code signature (`codesign -dv`): arm64 binaries need at least an ad-hoc signature to run on Apple Silicon. Arduino's own signatures are kept when valid.

**Exit criterion.** The note records each tool's architecture and SHA-256, the Rosetta requirement, the enumeration result, the interface findings and the Gatekeeper result. If the compiler needs Rosetta, keep it as a documented requirement that the app detects (Step 2). Do not rebuild or replace the pinned compiler.

### Step 1 results (2026-12-08)

Run on the IT-lent MacBook Pro (Apple Silicon, macOS 27.2.1, Rosetta 2 already installed) with arduino-cli in an isolated scratch configuration, a course UNO R4 WiFi, and the current source in development mode. Items 1 to 4 are done; item 5 is pending.

**1. Arduino tools for macOS** (Arduino package index; download SHA-256 from the index, arduino-cli from its release checksums):

| Tool | Version | macOS builds | Signature on disk | SHA-256 of the macOS download |
|---|---|---|---|---|
| arduino-cli | 1.6.0 | arm64 and x86_64 (separate) | Developer ID, Arduino (Team `7KT7ZWMCJT`), hardened runtime | arm64 `dc70f037fcbc8e7add892282bed5bab5eac317ff00bf0dd2f21e4a8e1d338a1c`, x86_64 `af6a30cf5f57cc076b45fe55c6fd389440156f70706e7f8d3302a11a9fe32913` |
| `arduino:renesas_uno` core | 1.6.0 | source, any host | n/a | `71aa5d81f9455dbc2e8977b594963494e41466a8ed439a841b9d029b4aa31c8b` |
| arm-none-eabi-gcc | 7-2017q4 | **x86_64 only** | not signed | `89b776c7cf0591c810b5b60067e4dc113b5b71bc50084a536e71b894a97fdccb` |
| bossac | 1.9.1-arduino5 | **x86_64 only** | not signed | `c76eae00874a44265029b452303fb355e9ffa006e7ba214ca7ae01b1416867da` |
| ctags | 5.8-arduino12 | arm64 and x86_64 | ad-hoc | arm64 `bd6c405d7aff6e9af936563869558b701dfc140385551ad88ac21d8640248145`, x86_64 `154b95523cf165d9f1e77df9b58d7b156a4f7ab22c9aecb999cdc00e570d4fb8` |
| serial-discovery | 1.5.2 | arm64 and x86_64 | ad-hoc | arm64 `ab85fcd0f14207d97e9095831ce2ddc45718952b125a617695dd190a6a94272f`, x86_64 `6950b82bdaf27ef43f65fc6a5039693807f49a5777deecfd434b66d8d57bef97` |
| mdns-discovery | 1.1.0 | arm64 and x86_64 | Developer ID, Arduino | arm64 `f6a221b01024f15de3370a6f3a7efe75f3ac745aef4d8cbb623ddbd57b13526c`, x86_64 `6815f6d1fdee1472d2a5cbc52692ee899fcc6a5b340fb07005de390c9578ad20` |
| dfu-discovery | 0.1.2 | arm64 and x86_64 | ad-hoc | arm64 `50e04bf5d5aa2257a8029f9f4b52893e90272cd747c1059277708cb5eb0e5524`, x86_64 `7f22774d925a014d51b6e997e25dc78a721db91b67225263fbcb3de265209f25` |
| serial-monitor | 0.15.0 | arm64 and x86_64 | ad-hoc | arm64 `2b9c5e93f36b07d3a89f7f9a62fa5fe95242042733f39f72eb29b46eea2a4a53`, x86_64 `862d642d5a7de4528b588b2aff7f958477e9a39161a80d30f7241356838f988c` |

dfu-util `0.11.0-arduino5` and openocd `0.11.0-arduino2` are also x86_64 only; the core installs them, and the macOS runtime removes them as the Windows one does. Every arm64 binary already carries a valid signature, so none needs re-signing (Step 4). **Rosetta 2 is required on Apple Silicon** for the compiler and bossac.

**2. Compile and upload by hand.**
- With the native-USB shim applied (the core's `SerialUSB.h` uses LF line endings) and the app's exact arguments (`compile_to`: `build.defines=-DF_CPU=48000000 -DBACKTRACE_SUPPORT -DARDUINO_UNOR4_WIFI`), the reference sketch (`86221c10…`) compiled **offline** (HTTP(S) to a dead proxy, clean build) in about 20 s under Rosetta: 60,112 bytes of flash (22%) and 12,344 bytes of RAM (37%), matching the Windows figures (60,080 to 60,088 bytes of flash vary with the embedded source paths). Two clean compiles gave the same binary.
- Upload with the app's `upload_input` arguments: after a double press of RESET the board appeared as PID `0x1002` on `/dev/cu.usbmodemF412FA68D79C2` within 25 s; arduino-cli did the 1200-bps touch and ran bossac (x86_64, under Rosetta): 15 pages in 3.7 s, 8 s in total. The board returned at once as PID `0x006D` on `/dev/cu.usbmodem1101`, and a PING was answered with HELLO build `0x00010007`, device `0x554E4F34`, valid CRCs (the same before the upload). No tool process was left running.
- **arduino-cli writes outside its configuration** unless told otherwise: on the first run it created `~/Library/Arduino15/inventory.yaml` and a build cache in `~/Library/Caches/arduino` (both removed afterwards). Setting `ARDUINO_BUILD_CACHE_PATH` kept the cache in the scratch folder. Windows behaves the same way (`%LOCALAPPDATA%\arduino\sketches`); see Step 2.
- **Not specific to macOS:** the core's bossac upload pattern (`platform.txt`, `tools.bossac.upload.pattern`) has no `{upload.verify}` placeholder, so the app's `--verify` adds nothing and bossac does not read the flash back, on Windows either. The app's identity check after the upload still runs. Maintainer decision whether to add a read-back.

**3. Serial enumeration.** `serialport` 4.9.0 lists every board twice, `/dev/cu.…` and `/dev/tty.…`, with the same VID, PID and serial number, in both the native (`0x006D`) and upload (`0x1002`) modes. `arduino-cli board list` reports only the `cu` port. The native port's name comes from the USB socket (`usbmodem1101`), so it changes when the board is plugged into another socket; the upload-mode name comes from the ESP32's serial number. This confirms the Step 2 serial-port change.

**4. The interface with the Simulator** (`npm run tauri dev`, placeholder runtime):
- Board card: "Arduino tools need attention. Arduino tools missing…" (expected with the placeholder; boards are listed through arduino-cli, so none appeared).
- **Project folder:** `<current folder>/Documents/BMEG 420L`. Started from `npm`, that was the repository's `src-tauri/Documents/BMEG 420L`; started from Finder it would be `/Documents`, which can't be created. Confirms the app-data row of Step 2.
- A Simulator recording ran smoothly and saved its `.bmeg`, `.csv` and metadata files. No application log was written.
- **Show in folder:** "The file could not be shown in its folder. Show in folder is available only on Windows." Confirmed.
- Copy CSV path worked ("CSV path copied"); the Ctrl+C hint appears only when the clipboard fails.
- **⌘Q during a recording quit at once, with no prompt, and left an unfinished `….bmeg.part` with no metadata or CSV.** This is data loss, not a cosmetic difference: the quitting change in Step 2 is required before any Mac release.

**5. Gatekeeper trial (2026-12-08, Step 5's universal build of 1.1.0, Apple Silicon, macOS 27.2.1, administrator account).** This Mac is managed by WVU (Jamf); Gatekeeper is on (`spctl --status`: assessments enabled).
- **A browser download from this Mac itself is not a valid trial.** Safari did not quarantine a DMG it downloaded from `http://127.0.0.1`, so the app opened with no prompt. Safari does quarantine real internet downloads (`0183;…;Safari;…`). Later trials must download from the internet, or set exactly the attribute Safari writes (`xattr -w com.apple.quarantine "0183;<hex time>;Safari;<UUID>" <dmg>`).
- **With the quarantine attribute,** after dragging the app to Applications, the first open shows **"WVU Bioinstrumentation Studio" Not Opened**: *Apple could not verify "WVU Bioinstrumentation Studio" is free of malware that may harm your Mac or compromise your privacy.* The buttons are **Move to Trash** and **Done**, plus a **?** help button. Students must click **Done**, never Move to Trash. **System Settings → Privacy & Security → Open Anyway**, then a password or Touch ID confirmation, opened the app. macOS then records the approval (the quarantine flags change from `0183` to `01c3`), and later launches open with no prompt. The wording of the confirmation dialog after Open Anyway was not recorded; record it in Step 8.
- **The tools the app unpacks run with no prompt.** The app unpacked its runtime afresh to `~/Library/Application Support/WVU-BMEG/rt`; none of its 74 programs carries a quarantine attribute. The board was found, and **Restore WVU Firmware completed** in 37 s with no macOS prompt: compile 23.7 s (60,120 bytes, under Rosetta), upload with bossac through the bootloader port, verification on `/dev/cu.usbmodem1101`. The job record names the runtime's Arduino CLI 1.6.0, commit `057340b` and sketch `86221c10…`.
- **Still to try (Step 8):** a standard account; macOS 13; an Intel Mac; a Mac that is not managed by WVU. Students' own Macs are unmanaged, and an organization's policy can forbid Open Anyway.

## 4. Step 2: backend platform work

All in `src-tauri/src/`. Group the macOS code in one platform helper module; each Windows branch is today's code, moved unchanged. `windows-sys` stays Windows-only. Likely macOS dependencies: `libc` (`killpg`, `renamex_np`, `statfs`), IOKit power-assertion bindings (or a `caffeinate` child) and `objc2-foundation` for the App Nap opt-out. Keep the dependency set small and pinned.

| Area | What happens on macOS today | Change | Where |
|---|---|---|---|
| **App data folders** | Paths are built from `%LOCALAPPDATA%`, which macOS doesn't have: no application log; lab catalog and calibrations fall back to the temporary folder, which macOS purges; firmware job logs go to a relative folder (`/` when launched from Finder); the default Project folder becomes `/Documents/BMEG 420L` | One helper. Windows keeps today's paths. macOS uses Tauri's `app_local_data_dir`, `app_log_dir` and `document_dir` (default Project folder `~/Documents/BMEG 420L`) | `app_log.rs`, `profiles.rs`, `calibration.rs`, `firmware_workflow.rs`, `project_paths.rs` (`legacy_default_project_folder`, `known_documents_folder`) |
| **Runtime location and path limit** | `RUNTIME_ROOT_LENGTH_LIMIT` (60) and `fits_compiler_limit` apply on every OS, so a username of about 13 or more characters fails with "path too long", and there is no fallback (the `%ProgramData%` fallback is a Windows stub) | Make the limit and the `%ProgramData%` fallback Windows-only. On macOS the runtime lives under the app data folder, with no length limit. Point arduino-cli's build cache (`ARDUINO_BUILD_CACHE_PATH`) and any inventory file inside the app's folders, so the app never writes to `~/Library/Arduino15` or `~/Library/Caches/arduino` (Step 1 result 2) | `arduino_runtime.rs` (`path_length`, `fits_compiler_limit`, `mod platform`) |
| **Runtime extraction** | `extract_archive` writes files with `File::create` and never restores Unix permissions, so the extracted tools aren't executable. The runtime check requires `arduino-cli.exe` | Apply each entry's `unix_mode()`; platform-specific executable names; add a `platform` field to `arduino-runtime-manifest.json` and refuse a runtime built for another platform | `arduino_runtime.rs` (`extract_archive`, runtime validation), `resources/arduino-runtime-manifest.json` |
| **Rosetta** | Not handled | On Apple Silicon, check before any compile that x86_64 tools can run (for example `arch -x86_64 /usr/bin/true`). If they can't, report "Arduino tools need Rosetta" with the install command (`softwareupdate --install-rosetta`), keep Restore's recovery path available, and never start a half-working compile | `arduino_runtime.rs`, `src/lib/messages.ts` |
| **Child processes** | `ProcessTree` kills only arduino-cli; bossac, gcc and discovery tools started by it keep running, hold the output pipe (the 5-second output wait) and survive app exit | Start each command in its own process group (`process_group(0)`) and `killpg` the group on cancel, timeout, end of command and app exit | `arduino_cli.rs` (`ProcessTree`, `mod kill_on_close_job`) |
| **Keep-awake** | `KeepAwakeGuard` does nothing, so the Mac can idle-sleep during a recording; PINGs stop and the firmware's 5-second host-command watchdog ends the recording | Hold an IOKit `PreventUserIdleSystemSleep` assertion for the recording, released on every exit path. Opt out of App Nap during recordings (`NSProcessInfo.beginActivity` with user-initiated and latency-critical options) so a hidden window doesn't throttle the PING and reader threads | `session.rs` (`KeepAwakeGuard`) |
| **Show in folder** | `reveal_recording_file` returns "Show in folder is available only on Windows" | Run `/usr/bin/open -R <file>` | `lib.rs` (`reveal_recording_file`) |
| **Startup-failure dialog** | `MessageBoxW` on Windows; nothing on macOS, so a failed launch is silent | A native alert (`osascript` or `NSAlert`) | `lib.rs` (startup failure path) |
| **Move without replacing** | `move_without_replacing` uses `hard_link` + `remove_file`, which fails on exFAT/FAT32 USB sticks and some SMB shares, so a recording can't be finalized there | `renamex_np(from, to, RENAME_EXCL)` on APFS/HFS+, falling back to an exclusive-create copy, then remove | `recording.rs` (`move_without_replacing`) |
| **Removable-volume check** | `is_on_fixed_local_volume` always returns true, so a missing Project folder on an unplugged USB drive is recreated on the boot disk under `/Volumes/<name>` | Use `statfs` flags (`MNT_LOCAL`, `MNT_REMOVABLE`) and refuse to create folders under `/Volumes/<name>` when that volume isn't mounted | `project_paths.rs` (`is_on_fixed_local_volume`) |
| **Output folder parsing** | `checked_relative_output_folder` treats `\` as a filename character on macOS: `Lab6\Trial1` becomes one folder with a backslash in its name, and `..\outside` is accepted | Split on both `/` and `\`, check each part, build the path with `PathBuf::push`. Keep the stored form identical on both platforms (recording metadata), and keep the Windows reserved-name and character rules so recordings stay portable; reword "reserved by Windows" | `project_paths.rs` (`checked_relative_output_folder` and the join near it), `session.rs` (metadata) |
| **Retry error codes** | Catalog writes retry on raw OS errors 5, 32 and 33 (Windows access denied, sharing and lock violations), which mean EIO, EPIPE and EDOM on macOS | Make those retries Windows-only | `profiles.rs` (retry helpers near `replace_file_once`) |
| **Serial ports** | Each board appears twice (`cu` and `tty`), so `connected_uno_r4_ports` counts two boards and `ensure_single_uno_for_restore` refuses Restore. Port names are compared case-insensitively, like Windows `COMn` | Ignore `/dev/tty.*` everywhere the crate's port list is used; compare port names exactly off Windows | `firmware_workflow.rs` (`connected_uno_r4_ports`, `ensure_single_uno_for_restore`), `session.rs` (`usb_port_identity`, `diagnose_port_enumeration`), `lib.rs` (Start check) |
| **Quitting** | Only `WindowEvent::CloseRequested` is handled. Cmd+Q exits without it, which skips "finish the recording before closing" and "no closing during a firmware restore" | Handle `RunEvent::ExitRequested` with `prevent_exit()` and route it through `handle_close_request` | `lib.rs` (`handle_close_request`, the event loop) |
| **User-facing texts** | "COM port", "COM number", "File Explorer", "Windows account", `%LOCALAPPDATA%` hints | Platform-specific wording | `firmware_workflow.rs`, `lib.rs`, `arduino_runtime.rs` error texts |
| **Runtime smoke example** | `examples/runtime_smoke.rs` isolates the compile by overriding `LOCALAPPDATA`, `APPDATA`, `TEMP` and `TMP`, which macOS ignores; its guard against the real application folders returns early | Isolate with `HOME`, `TMPDIR` and arduino-cli's data and user overrides; make the guard work on macOS | `examples/runtime_smoke.rs` |

Unchanged on macOS: `hidden_command` (no console windows to hide), `windows_subsystem` in `main.rs` (ignored), the `arduino-cli.yaml` writer (quoted `/` paths, offline), the native-USB shim, the `fs2` lock on `.rt.lock`, the USB IDs (VID `0x2341`, PID `0x006D` native, `0x1002` ESP32 bridge), the 921600 baud rate and all serial timeouts, and the timeout logic in `may_defer_ping_failure` (it checks `ErrorKind`, not Windows error numbers).

### Tests

- **Fix the three tests that fail on macOS today:** `project_paths::tests::output_folder_is_relative_and_can_be_nested` and `output_folder_rejects_names_windows_cannot_create` (they pass once parsing splits on `\`), and `session::tests::transient_windows_ping_timeout_with_current_samples_is_deferred` (build the error with `ErrorKind::TimedOut` instead of raw OS error 121).
- **Fix tests that pass on macOS for the wrong reason**, for example `destination_is_created_under_the_project_folder`, which creates a folder literally named `Lab6\Trial1`.
- **Add macOS counterparts for Windows-only tests:** the process-tree tests (with `/bin/sh -c 'sleep 30 & …'`), symlink handling in the Project folder, runtime extraction modes, the keep-awake assertion lifecycle, and the `cu`/`tty` filter.
- Rust tests must pass on both CI jobs (Step 6). `cargo clippy -D warnings` on macOS will flag Windows-only `mut` and imports (for example in `hidden_command`); fix them with `cfg`, not `allow`.

### Step 2 status (2026-12-08)

Implemented on branch `macos-support`, not committed at the time of writing. A new `src-tauri/src/platform.rs` holds the shared differences; every Windows branch is the earlier code.

**Done, with how it was checked on the Apple Silicon MacBook:**

| Change | Check |
|---|---|
| App data under `~/Library/Application Support` (`WVU Bioinstrumentation Studio`, `WVU-BMEG/rt`, the same folder names as Windows); default Project folder `~/Documents/BMEG 420L` | Dev run: the Project folder showed `~/Documents/BMEG 420L`; the log was written in the app data folder |
| Runtime: no length limit or `%ProgramData%` fallback off Windows; `arduino-cli` executable name; Unix permissions kept on extraction; build cache inside the runtime folder; Rosetta check before preparing or repairing | Unit tests (long root used as is, executable bit kept, build-cache line). The Rosetta message is untested: this Mac has Rosetta |
| Arduino CLI commands in their own process group, ended on cancel, timeout, end of command and app exit | Three macOS tests with `/bin/sh` and a background `sleep`; they fail when the process group is removed |
| Keep-awake and App Nap opt-out during recordings (`NSProcessInfo` activity) | `KEEP_AWAKE_ACTIVE` / `KEEP_AWAKE_RELEASED` around each recording in the log; `pmset -g assertions` not yet checked (Step 8) |
| Show in folder with `open -R` | Dev run: Finder opened with the recording selected |
| Native alert when the app cannot start (`osascript`) | Untested (needs a forced startup failure) |
| Moving a finished recording without replacing: exclusive rename, then hard link, then copy | The existing recording test passes through the exclusive rename; the exFAT fallback is untested (Step 8) |
| Removable-volume check: `/Volumes/…` and non-local file systems are not recreated | Untested (Step 8) |
| Output folders: `\` and `/` both separate names; stored form unchanged | Unit tests; dev run: `Lab6\Trial1` created `Lab6/Trial1` |
| Catalog retries on Windows error codes only | Code review |
| Serial ports: `/dev/tty.*` left out everywhere the app lists ports | Unit test; Step 1 showed the duplicates |
| ⌘Q: the application menu's Quit closes the window, so the close guard saves a recording first and refuses during a restore | Dev run: ⌘Q during a Simulator recording saved it completely (stop reason `ApplicationClose`), where Step 1 had left a `.part` file |
| Port wording ("port" instead of "COM port") in two firmware texts; "macOS could not write…" | Code review |
| `runtime_smoke` isolation with `HOME` and `TMPDIR`, and its guard against the real folders | Compiles; runs once a macOS runtime exists (Step 4) |

**Decisions that differ from the table above:**
- App data uses the same folder names as on Windows under `~/Library/Application Support`, not a folder named after the app identifier. A `LOCALAPPDATA` variable still overrides the location on macOS, for development runs.
- Port names keep their case-insensitive comparison: macOS device names never differ only by case, so it is harmless.
- The runtime manifest's platform field moves to Step 4, when a macOS runtime exists to carry it.

**Known gaps:**
- **Quit from the Dock menu, log out, restart and shut down** still end the app at once: tao (Tauri's window library) does not implement `applicationShouldTerminate`, so the app is not asked. A recording running then is left as a `.part` file, as on Windows when the computer shuts down. Fixing it means adding that delegate method; until then, document it for students.
- **Windows is type-checked, not run.** `cargo clippy --all-targets --target x86_64-pc-windows-msvc -- -D warnings` passes on the Mac (with a stand-in for `llvm-rc`, which only the Windows icon resource needs). Before merging, run the Windows CI job and the Windows tests.

**Checks run:** `cargo fmt --check`; `cargo clippy --all-targets --locked -D warnings` for macOS and for `x86_64-pc-windows-msvc`; `cargo test --locked` on macOS (325 passed); `npm run build` and `npm test` (437 passed); `scripts/check_release_consistency.ps1`.

## 5. Step 3: frontend

`src/` has no platform detection today.

- **Platform information.** Add one backend command that returns the platform (and, on macOS, the architecture and Rosetta state), or use `@tauri-apps/plugin-os`. If the plugin is used, its npm major.minor must match the crate, which `scripts/check_release_consistency.ps1` enforces. Keep the command and argument names aligned with the Rust side.
- **Texts:**
  - `src/lib/messages.ts`: "the COM number may have changed"; the `runtime_path_too_long` texts about the "Windows account" (Windows-only after Step 2); a new Rosetta message.
  - `src/lib/components/AdvancedDetails.svelte`: "Windows error" becomes "OS error".
  - `src/routes/+page.svelte` and `RecordingResultCard.svelte`: "File Explorer" becomes "Finder" on macOS.
  - `src/lib/components/CopyButton.svelte`: "Ctrl+C" becomes "⌘C" on macOS.
  - `src/lib/components/SessionCard.svelte`: the `Participant01\Trial03` placeholder uses the platform separator.
- **Logic:**
  - `effectiveRecordingFolder` in `src/lib/project-folder.ts` always joins with `\`; use the platform separator for display. The validation rules mirror `checked_relative_output_folder`; keep them in step with Step 2.
  - `firmwareReadyOnPort` in `src/lib/board-controls.ts` uppercases port names; compare exactly off Windows.
- **Fonts.** Add `-apple-system`/`system-ui` before `"Segoe UI"` and `ui-monospace` before `Consolas` in the font stacks (`+page.svelte`, `studio-form.css`, `RecordingResultCard.svelte`, `CopyButton.svelte`, `BoardPanel.svelte`).
- **Tests.** Most `COM5` and `C:\…` values in tests are opaque fixtures and stay. Add macOS cases only where behavior differs (project folder joins and validation, port comparison, texts). `src/lib/release-config.test.ts` keeps its Windows assertions and gains assertions for the macOS bundle configuration (Step 5).

### Step 3 status (2026-12-08)

Implemented on branch `macos-support`. Windows texts and behavior are unchanged.

- **Platform information** comes from the web view's user agent (`src/lib/platform.ts`), not from a backend command or `@tauri-apps/plugin-os`: it is synchronous, needs no new Tauri command or plugin version to keep aligned, and WKWebView reports `Macintosh` on both Apple Silicon and Intel. Node, happy-dom and jsdom never match, so the tests run with Windows texts on any computer and pass `'macos'` explicitly for macOS cases. The Rosetta state is not needed on the page: the backend reports it as a tool failure.
- **Rosetta message:** a new `rosetta_missing` category (`ArduinoToolsFailureCategory::RosettaMissing` in Rust, `ARDUINO_TOOLS_FAILURE_MESSAGES` in `messages.ts`) gives the install command and offers Repair Arduino tools. The `runtime_path_too_long` texts stay as they are: that failure is Windows-only after Step 2.
- **Texts:** "Finder" instead of "File Explorer" after Show in folder; "⌘C" instead of "Ctrl+C" in the copy fallback; "port name" instead of "COM number" after an upload; "macOS error" instead of "Windows error" in Advanced details; the Output folder placeholder `Participant01/Trial03`.
- **Recording folder preview:** on macOS the Output folder names are joined with `/` whichever separator was typed, as the backend creates them. Validation is unchanged (it already split on both separators and refused rooted paths and `..`).
- **Port comparison** stays case-insensitive, matching the Step 2 decision.
- **Fonts:** `-apple-system`, `BlinkMacSystemFont` and `system-ui` follow `"Segoe UI"`, so Windows keeps Segoe UI. The monospace stacks already started with `ui-monospace`.
- **Not done here:** the `release-config.test.ts` assertions for the macOS bundle configuration wait for Step 5, which creates that configuration.

**Checks run:** `npm run check` (0 errors), `npm run build`, `npm test` (442 passed), `cargo fmt --check`, Clippy `-D warnings` for macOS and the Windows target, `cargo test` on macOS (326 passed), release consistency.

## 6. Step 4: the macOS Arduino runtime

- **Build script.** A macOS path that mirrors `scripts/build_arduino_runtime.ps1` (PowerShell 7 runs on macOS): pinned darwin downloads with SHA-256 from Step 1, core install, the same offline compile proof in an isolated profile, a deterministic ZIP **that records Unix modes**, and an inventory file like `release/arduino-runtime-4.inventory.txt`. The Windows script uses `robocopy`, Authenticode checks and Windows environment variables, so the macOS path needs its own copy and move steps.
- **Code signatures.** Keep Arduino's binaries byte-identical when their signatures are valid. Ad-hoc sign (`codesign --sign -`) only an arm64 Mach-O that has no valid signature, **before** zipping and pinning, since that changes the archive bytes and hash. Record each binary's signature status in the inventory, as the Windows inventory records Authenticode status.
- **Architectures.** Step 1 found separate arm64 and x86_64 builds for arduino-cli and the discovery, ctags and monitor tools, and x86_64-only builds of the compiler and bossac. Simplest: **one archive with the x86_64 builds of every tool**, pinned once; Apple Silicon runs all of them under Rosetta, which it needs for the compiler anyway. The alternative is two archives (native arm64 tools plus the x86_64 compiler and bossac for Apple Silicon; x86_64 for Intel), at the cost of a second pinned hash and the app choosing at run time. Decide before Step 4; merging the separate builds with `lipo` would change Arduino's binaries and their signatures, so don't.
- **Release data:**
  - `release/arduino-runtime-entries.json`: per-platform sections (or a separate macOS file) for required entries, tool folders, license files and removed tools.
  - `release/release-manifest.json`: today `"platform": "windows-x64"` with one archive SHA-256; give each platform its own archive SHA-256.
  - `src-tauri/resources/arduino-runtime-manifest.json`: add the platform (Step 2).
  - Teach `scripts/check_release_consistency.ps1`, `scripts/audit_bundled_runtime_notices.ps1` and `scripts/check_third_party_sources.ps1` about the platforms.
- **Licenses and sources.** Describe the darwin binaries: darwin build hints for the Go tools, and the host libraries statically linked into the darwin gcc build. A macOS notice beside `src-tauri/resources/licenses/BUNDLED_COMPONENTS.txt`, and [Third-party notices](THIRD_PARTY_NOTICES.md). 1.2.0 publishes the source for both platforms with the installers, never later. Leave the frozen `release/third-party-sources-runtime3.json` alone.
- **Windows runtime revision 4 stays byte-identical.** The macOS archive gets its own revision number. Archive the macOS ZIP in the private recovery archive, as for the Windows one.

### Step 4 status (2026-12-08)

**Done.** Built, tested on hardware, and its license and source review is complete (see *License and source review* below). The archive is not in Git, like the Windows one; the reviewed copy is kept outside the repository and belongs in the private recovery archive.

**Decision:** one archive with the **x86_64 build of every tool** (platform `macos-x86_64`). The build runs the x86_64 Arduino CLI, which installs the x86_64 tools; Intel Macs run them natively and Apple Silicon under Rosetta 2, which the compiler and bossac need anyway. No binary is re-signed or merged with `lipo`.

**What was added:**
- `scripts/build_arduino_runtime_macos.ps1`, the macOS counterpart of the unchanged Windows script. Beyond the Windows steps it replaces the compiler's four symbolic links (`lib/libcc1.so` and three plug-in `.so` files, each pointing to its `.0.so`) with copies, checks every Mach-O file (x86_64 code present; any arm64 code validly signed), stores Unix modes in the ZIP (0755 for programs, 0644 otherwise), and runs the offline proofs in a simulated account whose runtime path contains spaces (`<account with spaces>/Library/Application Support/WVU-BMEG/rt`), failing if Arduino CLI writes to `~/Library/Arduino15`, `~/Library/Caches/arduino` or `~/.arduino15`. Hard links in the compiler folder are ordinary files and are zipped as such.
- `RuntimeManifest.platform` (`arduino_runtime.rs`): a runtime must name this build's platform; a manifest without one is a Windows runtime, so the Windows archives (revisions 1 to 4) and their manifests are unchanged, and a Windows archive is refused on a Mac and the other way round.
- `src-tauri/resources/arduino-runtime-manifest-macos.json` (revision 1), `release/arduino-runtime-entries-macos.json`, `release/arduino-runtime-macos-1.inventory.txt`, and `macos_arduino_runtime_archive_sha256` in `release/release-manifest.json` (the Windows `arduino_runtime_archive_sha256` is unchanged).
- `src-tauri/tauri.macos.conf.json`, which Tauri merges on macOS: it installs `resources/arduino-runtime-macos.zip` and its manifest under the Windows resource names, so the Rust code reads the same paths. Step 5 adds the bundle settings to it.
- `scripts/check_release_consistency.ps1` checks the macOS manifest, entries file, Rust platform, pinned SHA-256 against the inventory, and the resource mapping.
- `examples/runtime_smoke.rs` defaults to the macOS archive and manifest on macOS.

**The archive (revision 1):** SHA-256 `49a975afb4137d89ea465873251a5ee41c85af052e6115505b0396de25b546f1`, 198,499,375 bytes, 6,704 entries (749 MB extracted), built on 2026-12-08 on Apple Silicon (macOS 27.2.1, PowerShell 7.7.0, .NET 11.0.0). A second ZIP from the same folder was identical. 61 Mach-O files, all x86_64 only: arduino-cli and mdns-discovery carry Arduino's Developer ID signature (team `7KT7ZWMCJT`), ctags an ad-hoc signature, the other 58 none (x86_64 code may be unsigned). openocd and dfu-util removed after the offline proof passed without them.

**Checks run:**
- Three offline proofs in the build (all tools, without the unused tools, the finished archive): compile 60,200 bytes of flash (22%), 12,344 bytes of RAM (37%), in about 28 s under Rosetta; board details resolve an executable bossac inside the runtime; nothing downloaded or changed; nothing written outside the runtime folder (the macOS `arduino-cli.yaml` keeps the build folder and core cache in `<runtime>/build-cache`).
- `runtime_smoke` with the application's own extractor at a 118-character runtime path with spaces: programs extracted with their execute bits, offline compile passed, nothing written to the simulated `~/Library`.
- **Hardware, dev app on Apple Silicon:** the app extracted the runtime to `~/Library/Application Support/WVU-BMEG/rt`; Restore WVU Firmware compiled (27.8 s, 60,120 bytes), uploaded through the ESP32 bridge (`/dev/cu.usbmodemF412FA68D79C2`, 7.3 s, after a double RESET) and verified the board on `/dev/cu.usbmodem1101` (HELLO build `0x00010007`, device `0x554E4F34`, 3 valid frames, no CRC failures; restore job source hash `86221c10…`). A Hardware recording then ran at 1 kHz (6,860 samples in 6.9 s, stop confirmed). No Arduino tool process was left running, and nothing appeared in `~/Library/Arduino15` or `~/Library/Caches/arduino`.
- `cargo test` (327 passed), Clippy for macOS and the Windows target, `npm test` (442 passed), release consistency (also with a deliberately wrong revision, which it reported).

**License and source review (2026-12-08).** Every Mach-O program was examined (`otool -L`, `nm`, `strings`, `go version -m`, `lipo`, `codesign`), and the result is recorded in machine-checked files:

- **`release/third-party-sources-macos.json`**, the macOS counterpart of `release/third-party-sources.json`. It uses the same source tarballs, tags, commits and vendored Go modules, because the macOS programs come from the same tags. It also records:
  - macOS paths (no `.exe`)
  - the darwin download URLs and SHA-256 values from the signed package index
  - each Go program's darwin build information: arduino-cli and serial-discovery are built with cgo (Windows: arduino-cli without), and the build dates differ by seconds
  - macOS build directions
  - `applies_to` for revision 1, with the new optional fields `runtime_platform` and `installer_platform`
  - openocd and dfu-util as removed components that no macOS runtime has shipped

  The bundle is `WVU-Bioinstrumentation-Studio-1.2.0-macOS-third-party-sources`, published beside the Windows bundle. Separate bundles keep each manifest tied to one pinned runtime; most of their content is the same.
- **Host libraries of the macOS toolchain**, established per program:
  - GMP, MPFR, MPC and isl are statically linked in cc1, cc1plus and lto1.
  - GDB and gdb-py also link GMP and MPFR statically (on Windows only the compilers do), plus Expat.
  - zlib 1.2.8 is in Binutils and GDB.
  - cc1, cc1plus and lto1 also carry zlib 1.2.11. That is GCC's in-tree copy (`zlib/zlib.h` in Arm's `gcc.tar.bz2`), already covered by the GCC source.
  - **GNU libiconv is not linked:** every program imports macOS's `/usr/lib/libiconv.2.dylib`, and Arm's `build-prerequisites.sh` builds libiconv only for MinGW. The macOS manifest therefore has no libiconv component. Its notes say so.
  - **libelf is not linked** (`_elf_begin` in `as` is gas's own function).
  - gdb-py loads macOS's Python 2.7 framework, which current macOS no longer has; the app never runs GDB.
  - Arm's scripts build natively on a Mac (`BUILD=x86_64-apple-darwin10`, package suffix `-mac`), which matches the `-v` output of the shipped compiler.
- **Other programs:**
  - dfu-discovery links libusb 1.0.26 statically, built with osxcross per its `DistTasks.yml` `macOS_64bit` task.
  - arduino-cli, serial-discovery and dfu-discovery are built in the golang-crossbuild darwin images.
  - ctags is built by `.github/workflows/build.yml` at the tag on a macOS runner with clang.
  - bossac is BSD-licensed, so its license alone is enough; the binary reports `1.9.1-arduino2-3-g37600d1`.
  - All of them link only system libraries and frameworks.
- **`src-tauri/resources/licenses/BUNDLED_COMPONENTS-macos.txt`**: paths without `.exe`, the `~/Library` location, Rosetta, the macOS bundle name, DPInst described as Windows files never run on macOS, and no WebView2 section. `tauri.macos.conf.json` installs it as `BUNDLED_COMPONENTS.txt`; the Windows installer's explicit resource list does not include it.
- **Scripts.**
  - `check_third_party_sources.ps1` validates the macOS manifest and checks its coverage of the macOS runtime manifest, entries file and pinned SHA-256 with the same rules as for Windows. It also checks the platform and refuses `.exe` paths. Each new rule was tried against a deliberately broken copy and reported it.
  - `audit_bundled_runtime_notices.ps1` has `-NoticeFile`. For a runtime with a platform, it requires the notice to name the platform and no Windows program apart from DPInst. It also compares the archive's platform with the entries file.
  - `build_third_party_sources.ps1` now runs on macOS:
    - It finds Go by platform.
    - Its default work root is `~/wvu-srcbuild`.
    - It protects the macOS data folders.
    - Its path-containment and tar-escape checks are no longer tied to `\`.
    - With `-Runtime`, it checks `applies_to.runtime_platform`.
    - It takes the README's installer wording from `installer_platform`.
  - `check_release_consistency.ps1` also checks the notice mapping.
  - [Third-party notices](THIRD_PARTY_NOTICES.md) has a macOS runtime section.
- **Source bundle built and verified on this Mac** with go1.27.4 and `-Runtime` against the real revision-1 archive:
  - Every download matched its pin, and every GitHub archive its commit.
  - The five vendor trees matched the Windows pins.
  - All five darwin Go programs report their tag's commit and `vcs.modified=false`. Their linked modules (arduino-cli 73) are all in `vendor/modules.txt` and `go.sum` with the same `h1:` hash.
  - Every bundled path is present.
  - `-VerifyBundle` passed.
  - Two more runs from the final manifest (from a verified download cache) produced identical bundles: SHA-256 `ade5586ff6322cb30f95b5411f44eb28a61c902caead8caf39a219aa91c62f25`, 274,285,020 bytes.

  The bundle and its `.sha256` are kept outside the repository; rebuild them for the release.

**Before the 1.2.0 release** (Step 9): if the version or the macOS runtime changes, update `applies_to` (app version, DMG name, revision, SHA-256) and rebuild the bundle. The Windows manifest still names 1.1.0; if 1.2.0 keeps Windows revision 4, add 1.2.0 to its `app_versions` and publish its bundle again under the 1.2.0 name. [Developer guide](DEVELOPER_GUIDE.md) and [Release checklist](RELEASE_CHECKLIST.md) commands for the macOS manifest and audit belong to Step 7.

**Found on the way (not specific to macOS):** with Cargo 1.100's build-directory layout (`target/debug/build/<crate>/<hash>/out`), tauri-build 2.6.3 copies development resources to `target/debug/build/resources`, while a development run reads `target/debug/resources`. A development build therefore reports "Arduino tools missing" (Step 1 saw this); release bundles are not affected. Workaround used here: a symbolic link `target/debug/resources -> build/resources`. The same guess places `WebView2Loader.dll` on Windows. Check again after the Tauri upgrade (dependency upgrade plan, Step 1).

## 7. Step 5: packaging and unsigned distribution

- **Configuration.** Add `src-tauri/tauri.macos.conf.json` (Tauri merges it on macOS): targets `app` and `dmg`; `bundle.macOS.minimumSystemVersion`; the macOS runtime ZIP in `resources`; `bundle.macOS.signingIdentity` set to `"-"` (ad-hoc); no entitlements unless testing proves one necessary. `tauri.conf.json` keeps its Windows settings unchanged. Regenerate `src-tauri/icons/icon.icns` with every size (`npm run tauri icon`).
- **Universal build.** `rustup target add aarch64-apple-darwin x86_64-apple-darwin`, then `npm run tauri build -- --target universal-apple-darwin`. **Check** that the pinned toolchain in `rust-toolchain.toml` lists both targets.
- **Check the signature, no notarization.** `codesign --verify --deep --strict` must pass on the app inside the DMG (ad-hoc signature intact after bundling and universal merge). There is no notarization or stapling, and no secrets to store.
- **Release script.** A new `scripts/build_mac_release.ps1` that mirrors `scripts/build_student_release.ps1`: clean Git tree, consistency check, runtime hash and entries, notice audit, source bundle (or `-ThirdPartySourcesZip`), `npm ci`, `--locked`, and it stages only artifacts created by that run. Output in `dist/`: `WVU-Bioinstrumentation-Studio-<version>-macOS-universal.dmg`, its `.sha256` (sha256sum format, LF), and a build-info file that records the commit, tool versions, runtime and source-bundle hashes, and that the app is ad-hoc signed and not notarized.
- **Install and uninstall.** Drag to Applications, then open it once through Open Anyway (Step 0). Per-user data in `~/Library/Application Support/WVU Bioinstrumentation Studio` and `WVU-BMEG/rt` (Step 2 kept the Windows folder names), recordings in the Project folder. Uninstall: drag the app to the Trash; data folders listed in the installation guide. No auto-updater, as on Windows.

### Step 5 status (2026-12-08)

**Done, with the release script tested end to end; distribution still waits for 1.2.0** (version bump, Step 8 hardware acceptance, Step 9).

**What was added:**
- **`src-tauri/tauri.macos.conf.json`:**
  - targets `app` and `dmg`
  - `minimumSystemVersion` **13.0**. The bundled tools need macOS 12 or later (mdns-discovery's Mach-O minimum is 12.0, the others 10.7 to 11.0), and 13 is the plan's minimum.
  - `signingIdentity` `"-"` (ad-hoc) with the hardened runtime and no entitlements
  - the macOS runtime, manifest and notice under the Windows resource names

  `tauri.conf.json` is unchanged.
- **Icons:** `src-tauri/icons/icon.icns` already holds every size from 16 to 1024 px (`iconutil -c iconset`), so nothing was regenerated.
- **Universal build:** `npm run tauri -- build --target universal-apple-darwin -- --locked` makes the app and the DMG. It needs both Rust targets for the pinned toolchain (`rustup target add aarch64-apple-darwin x86_64-apple-darwin`). `rust-toolchain.toml` is unchanged, so Windows builds don't download macOS libraries. A clean build takes about 4.5 minutes on this Mac.
- **`scripts/build_mac_release.ps1`**, the macOS counterpart of `scripts/build_student_release.ps1`. Before building it checks:
  - the same release gates on the macOS files: clean tree, consistency check, pinned runtime SHA-256 and entries (platform included), notice audit with `-NoticeFile`, third-party sources, `npm ci`, `cargo --locked`, all tests
  - that both Rust targets are installed

  After building, it checks the app and then the app inside the read-only mounted DMG:
  - one program, the explicit main binary, universal (`arm64 x86_64`)
  - `codesign --verify --deep --strict` passes, with `Signature=adhoc`, the hardened runtime and sealed resources
  - `Info.plist` version, executable, identifier and `LSMinimumSystemVersion`
  - the bundled runtime, manifest and notices equal the reviewed files
  - the DMG holds only the app and an Applications link

  It compiles and bundles the app with `tauri build --bundles app`, then makes the DMG with `tauri bundle --bundles app,dmg` (naming the app too, because `tauri bundle` deletes any bundle it was not asked for). On this WVU-managed Mac, Sophos's on-access scanner can hold the temporary volume that `hdiutil create` mounts for about a minute after a large build, and `hdiutil` then fails with "Resource busy" (even for a one-file image). The script retries only that error, up to 5 times, 60 seconds apart; any other failure stops it at once.

  It stages in `dist/`: `WVU-Bioinstrumentation-Studio-<version>-macOS-universal.dmg` with its `.sha256` (a separate name, so it never collides with the Windows assets on the same release page), the macOS build-info file, and the macOS source bundle.
- `src/lib/release-config.test.ts` tests the macOS bundle settings. `build_third_party_sources.ps1` now deletes Go's read-only module cache on macOS (`Remove-OwnTree`); before this fix, a run without `-KeepRunFolder` or an external `-GoModCache` failed at its final cleanup.

**The built app** (1.1.0, from `057340b` plus these changes): 218 MB, DMG 195 MB (UDZO). `codesign` reports `flags=0x10002(adhoc,runtime)`, `Sealed Resources … files=7`, `Format=app bundle with Mach-O universal (x86_64 arm64)`; `spctl --assess` rejects it, as expected for an app that is not notarized. `LSApplicationCategoryType` is `public.app-category.education`. See Step 1, item 5 for the Gatekeeper trial with this build.

**Release-script test:** passed (exit 0) on 2026-12-08, in a scratch worktree of `057340b` with these changes copied in. The worktree's macOS sources manifest used 1.1.0 names, because the repository is still at version 1.1.0; the committed manifest keeps the 1.2.0 names. The full run, without `-ThirdPartySourcesZip`, rebuilt the source bundle (274,285,017 bytes, SHA-256 `9e49756c…`), passed every gate and the 327 Rust tests, and built the universal app. Both app checks passed, on the built app and on the app in the mounted DMG. It staged `WVU-Bioinstrumentation-Studio-1.1.0-macOS-universal.dmg` (204,726,296 bytes, SHA-256 `e94000d2…`) with its `.sha256`, the build-info file and the source bundle. That run's DMG step worked on the first try. Two earlier runs failed with "Resource busy" and led to the retry, and the retry was tested against a stand-in `npm`: it retries a busy error, stops at once on any other error, and gives up after 5 tries. These test artifacts carry version 1.1.0 and are not for distribution.

**Not done here:** the DMG window keeps Tauri's default layout (app and Applications side by side, no background image). Step 8 checks the build on Intel, macOS 13 and a standard account.

## 8. Step 6: continuous integration

- **macOS job** in `.github/workflows/ci.yml` on `macos-latest` (arm64): release-consistency and third-party checks, `npm ci`, check, build and test, the placeholder runtime ZIP (with `zip`, or `Compress-Archive` in pwsh), and `cargo fmt`, check, test and clippy. Use `src-tauri/Cargo.toml`: the Windows job's `src-tauri\Cargo.toml` fails on macOS when passed to cargo.
- **Intel.** Build the universal target in the macOS job so Intel compile errors show up. Runtime behavior on Intel is tested on the borrowed Intel Mac. **Uncertain:** availability of GitHub's Intel macOS runners by then.
- **Release builds are made locally** by the maintainer, like the Windows release; CI only checks.
- `.github/workflows/audit.yml`: reword the justification for the ignored `zip` advisories ("This Windows-only application…"), unless Step 2 of the dependency upgrade plan (`zip` 9.7) has already removed them.

### Step 6 status (2026-12-09)

**Done; the first GitHub run happens with the next push.**

- **`.github/workflows/ci.yml`** has a second job, `verify-macos`, on `macos-latest`. The Windows job `verify` is unchanged. The new job installs the pinned toolchain plus both Apple Rust targets, then runs the Windows job's checks in the same order:
  - release consistency and third-party sources
  - `npm ci`, check, build and test
  - the placeholder runtime, written as `src-tauri/resources/arduino-runtime-macos.zip`, the name `tauri.macos.conf.json` uses
  - `cargo fmt`, check, test and clippy, with `src-tauri/Cargo.toml`

  It then builds the universal app (`tauri build --target universal-apple-darwin --bundles app`), which compiles the Intel half, and checks that the program is `arm64 x86_64` and that `codesign --verify --deep --strict` passes. It makes no DMG and uploads nothing; the app holds only the placeholder runtime. The repository is public, so macOS runner minutes are free.
- **No Intel runner.** Building the universal app catches Intel compile errors; behavior on Intel waits for the borrowed Intel Mac (Step 8).
- **`.github/workflows/audit.yml`:** `zip` is still 2.4.2, so the six ignores stay. The justification now covers macOS: the archive is inside the app bundle, and extraction keeps only an entry's permission bits (`mode & 0o777`), never SUID, SGID or sticky bits.
- **Tested on this Mac:** every step of the job ran in a fresh worktree of `07582a4`, with no runtime archive, `node_modules` or build output. All steps passed: 445 frontend tests, 327 Rust tests, clippy, and the universal app build and its check. The app check's first version compared `lipo`'s output unsorted (`x86_64 arm64`) and failed; it now sorts, as `build_mac_release.ps1` does.
- **First GitHub runs.** They found two problems that this Mac didn't show:
  - **Windows job:** since Step 4 (`85c3901`) it had failed at the release-consistency step. Windows runners check text files out with CRLF, and the pattern that reads the macOS inventory's SHA-256 didn't allow `\r`. Fixed in `7bddce5`; the Windows job then passed.
  - **macOS job:** two Simulator tests recorded 1,980 or 1,990 samples instead of 2,000, twice in a row. The simulator made a batch only when its thread woke up. On the virtualized runner, macOS woke it late, so the last batches weren't made before the host's timed stop, and the simulator then sent its terminal STATUS at once. Now, as the firmware does with samples taken on its absolute deadlines, the simulator sends every batch already due, within the sample limit, before its terminal STATUS. A 15 ms or 40 ms forced late wake-up reproduced the failure here, and the full suite passes with the fix even at 40 ms. The new test `simulator_sends_samples_already_due_before_its_terminal_status` fails without the fix. This changes the Simulator on both platforms only when its thread wakes late; then a recording keeps samples it used to lose.

## 9. Step 7: documentation

Update when the work lands, not before:

- [README](../README.md): scope sentence, requirements (macOS version, Rosetta on Apple Silicon), port examples.
- [AGENTS.md](../AGENTS.md): scope, invariants per platform (for example "`CREATE_NO_WINDOW` and the Windows GUI subsystem on Windows; process groups and the keep-awake assertion on macOS"), and the macOS release pipeline.
- [SECURITY.md](../SECURITY.md): supported platforms and what to report.
- [Installation](INSTALLATION.md): a new "Install on macOS" section (DMG, the Open Anyway steps with screenshots for the minimum and the latest macOS, checking the DMG's `.sha256`, Rosetta, data locations, uninstall).
- [Student quick start](STUDENT_QUICK_START.md): the first-launch Open Anyway steps, Finder instead of File Explorer, `cu.usbmodem…` port names, the macOS backup location.
- [Troubleshooting](TROUBLESHOOTING.md): "cannot be opened" / "damaged" messages on first launch, Rosetta missing, port busy on macOS, keeping the Mac awake (closing the lid sleeps it), USB-C hubs.
- [Developer Guide](DEVELOPER_GUIDE.md): macOS prerequisites (Xcode Command Line Tools, Node 22, rustup, PowerShell 7), the dev sandbox on macOS (an app-data override instead of `LOCALAPPDATA`), and Safari Web Inspector instead of the WebView2 remote-debugging section.
- [Architecture](ARCHITECTURE.md): the platform module, process groups, the keep-awake assertion.
- [Release checklist](RELEASE_CHECKLIST.md): macOS packaging, the ad-hoc signature check, and the macOS hardware acceptance from Step 8.
- [Third-party notices](THIRD_PARTY_NOTICES.md) and the issue templates in `.github/ISSUE_TEMPLATE/` (operating system and version fields, installer type).

### Step 7 status (2026-12-09)

**Done.** The documents describe the macOS app as built in Steps 2 to 6, as available "from version 1.2.0".

- **Student and instructor guides:**
  - [Installation](INSTALLATION.md) has an "Install on macOS" section: the disk image, the first-launch **Open Anyway** steps with the dialog text from the Step 1 trial (click **Done**, never **Move to Trash**), checking the DMG with `shasum -a 256 -c`, Rosetta on Apple Silicon, data locations, update and uninstall. The shared sections point to it.
  - [Student quick start](STUDENT_QUICK_START.md): the first launch, `/dev/cu.usbmodem…` ports, `/` in Output folders, Finder, and ⌘Q, Dock-quit and lid-close behavior.
  - [Troubleshooting](TROUBLESHOOTING.md): new sections for "The Arduino tools need Rosetta" and "macOS says the app cannot be opened or is damaged", plus Mac paths, USB-C, and the `.bmeg.part` left by quitting from the Dock or shutting down.
  - The [README](../README.md) and [SECURITY.md](../SECURITY.md) name both platforms, the Mac requirements, and the disk image.
- **Maintainer documents:**
  - [AGENTS.md](../AGENTS.md): the scope (Windows and macOS; Windows behavior unchanged), the macOS invariants (process groups, keep-awake, the `/dev/tty.*` filter, the ⌘Q guard), and `build_mac_release.ps1`.
  - [Architecture](ARCHITECTURE.md): a "Windows and macOS" section, process groups, the `NSProcessInfo` keep-awake, the macOS runtime and the Rosetta check, `platform.ts`.
  - [Developer guide](DEVELOPER_GUIDE.md): macOS prerequisites, `/` paths, the sandbox on macOS, Web Inspector instead of the WebView2 DevTools port, the universal build, "macOS runtime" and "macOS release script" sections, and the macOS source manifest in "Changing the application version".
  - [Release checklist](RELEASE_CHECKLIST.md): a "macOS disk image" section (runtime pin, audit, `runtime_smoke`, the release script, checksums, a first launch from a browser download with the quarantine mark, Step 8) and the macOS assets in the release notes and publish steps.
  - Issue templates: an "Operating system and version" field (with Apple Silicon or Intel), the disk image as an installer type, a `/dev/cu.usbmodem…` port example, and the macOS source bundle in the source-request form.
- **Script change:** `scripts/start_dev_sandbox.ps1` now runs on macOS. It checks for `arduino-runtime-macos.zip` and refuses `-RemoteDebuggingPort`, which is WebView2-only. Tested here: the dev app's data, log and runtime extraction all went to the sandbox folder.
- **Unchanged:** [Third-party notices](THIRD_PARTY_NOTICES.md), which Step 4 already covered. The Instructor guide, Hardware, Lab configuration and USB protocol documents describe nothing that differs on a Mac.
- **Not done here:**
  - `scripts/check_environment.ps1` still checks only the Windows prerequisites; the Developer guide says so.
  - No screenshots: the README's are from Windows, and the Open Anyway screens are described in text. The confirmation dialog after **Open Anyway** and the standard-account behavior are still to record in Step 8; the Installation text must then be checked against them.
  - The 1.2.0 changelog and release notes are part of Step 9.

## 10. Step 8: hardware testing on macOS

Mirror [Release checklist: Hardware acceptance](RELEASE_CHECKLIST.md#hardware-acceptance) and the [handoff's hardware checklist](AGENT_HANDOFF.md#hardware-verification-checklist) item for item, with the release macOS build (ad-hoc signed DMG), the real macOS runtime and an Arduino UNO R4 WiFi. Use one application and one serial owner at a time.

**Where to run it.** The full list on **Apple Silicon** (the IT-lent MacBook) and on **Intel**, on the minimum and the latest supported macOS, from a **standard (non-administrator) account**.

**Record per run:** macOS version, architecture, Rosetta state, app build, macOS runtime revision, restore-job source hash, result.

### Substitutions for Windows-specific items

| Windows item | macOS version |
|---|---|
| `powercfg /requests` shows the app's request during a recording | `pmset -g assertions` shows the app's assertion during a recording, and not after Stop |
| `%ProgramData%` fallback on a long profile name | A long username and a home path with a space: the runtime extracts and Restore compiles |
| `COMx` in the expected texts | `/dev/cu.usbmodem…` |
| No external console windows | No Terminal windows and no extra Dock icons for the Arduino tools |

### macOS-only items

1. **First launch from a downloaded DMG** on a Mac that has never run the app, from an administrator and from a standard account: macOS blocks the first open; **Open Anyway** in Privacy & Security opens it; later launches open normally; the student instructions match what the screens say. Never a "damaged" message (that would mean a broken ad-hoc signature). The Arduino tools the app extracts run without further prompts. Repeat after installing a newer version over the old one.
2. **Rosetta not installed** (Apple Silicon): the app explains how to install it before Restore and keeps the recovery path available; after installing Rosetta, Restore works.
3. **Offline restore** on both architectures, network off: the log shows the macOS runtime revision, CLI and core `1.6.0`, and the reference `.ino` SHA-256 from `release/release-manifest.json`.
4. **One board appears once** (no `cu`/`tty` duplicate), and Restore with two boards connected is still refused.
5. **Port busy:** with the Arduino IDE Serial Monitor on macOS holding the port, Verify reports Port busy and a Ready board stays Ready.
6. **Double-reset countdown:** the board leaves as PID `0x006D`, comes back as `0x1002`, then returns as `0x006D`, possibly with a new `cu.usbmodem` name.
7. **Cmd+Q** during a recording finishes the recording as closing the window does; during a Restore, quitting is refused. Afterwards `ps` shows no `arduino-cli`, `bossac` or `arm-none-eabi-*` processes.
8. **Sleep and App Nap:** a 10-minute recording on battery with the display allowed to sleep, and one with the window minimized or hidden: no faults, no missing sequences, rate within 1%.
9. **USB-C:** a direct USB-C to USB-C cable, and through a common USB-C hub or adapter.
10. **Storage:** a Project folder on an exFAT USB stick finalizes recordings; with the stick unplugged, the app does not recreate the folder on the boot disk.
11. **Show in folder** opens Finder with the recording selected.
12. **Cross-platform:** a board restored on macOS is Ready on a Windows 1.2 computer and the reverse; a recording made on macOS opens and plots like the same lab recorded on Windows; Output folders typed with `\` or `/` give the same folder layout.
13. **Timing parity on both architectures:** LED-sequenced and legacy pulse ox at 1000 µs (and legacy at 250 µs), six channels at 1 kHz for 10 minutes, the per-state, settle and skip criteria, the 30-minute hardware-watchdog runs (recording and idle), and D4/D5/D6 safe LOW after Stop, a fault and a killed app process (5-second watchdog), checked with the logic analyzer on D5/D6.

The rest of the list (ECG completeness, Stop reason, unplug mid-recording, clean first Start, firmware rollout, lab migrations, responsive window) runs unchanged.

## 11. Step 9: release and course rollout

- Release **1.2.0** for Windows and macOS from one tagged commit. Shared code changed, so repeat the **Windows** hardware acceptance too.
- Release notes: macOS requirements (minimum version, Rosetta on Apple Silicon), that the DMG is not notarized and needs Open Anyway on first launch, how to check the DMG's `.sha256`, and where Mac data lives.
- Course instructions for Mac students (download, first launch, Rosetta, Restore).
- The firmware rollout rule is unchanged: same build ID on both platforms; update every computer that connects to course boards before restoring boards.

## 12. Open risks

- **Rosetta dependency.** gcc `7-2017q4` has no arm64 macOS build, so Apple Silicon needs Rosetta 2. Apple has announced that Rosetta will be phased out in a future macOS; a later Renesas core with arm64 tools would remove the dependency, but changing the core changes the firmware toolchain and needs its own review.
- **Unsigned distribution.** Apple keeps tightening Gatekeeper (macOS 15 removed the Control-click bypass); a future macOS could make unnotarized apps harder to open. Managed Macs may block them outright. Students may take the warning for a broken app, which adds support questions. If that happens, signing can be added without changing the app: WVU could enroll as an organization under Apple's membership fee waiver for accredited educational institutions (needs WVU's D-U-N-S number and approval), then add notarization to Step 5 and switch the runtime's binaries to Developer ID signatures.
- **Extracted tools and Gatekeeper.** Confirmed on 2026-12-08 (Step 1, item 5): after Open Anyway, the tools the app unpacks carry no quarantine attribute and run with no prompt. Repeat the check on each new macOS release, since Apple may change how files written by an app from an unidentified developer are treated.
- **Intel coverage.** Needs a borrowed Intel Mac; CI may not have Intel runners.
- **WKWebView differences.** Rendering and live-plot performance (uPlot at 1 kHz) are only known after testing on macOS; WebView2-specific debugging tools don't apply.
