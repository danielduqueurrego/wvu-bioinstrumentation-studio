<#
.SYNOPSIS
Builds the macOS student distribution: the universal disk image, its
checksum, build information and the macOS third-party source bundle.

.DESCRIPTION
The macOS counterpart of scripts/build_student_release.ps1, run with
PowerShell 7 on a Mac. It makes the same checks (clean Git tree, release
metadata, the pinned runtime archive and its entries, the notices, the
third-party sources, npm ci, cargo --locked, every test) for the macOS files:

- src-tauri/resources/arduino-runtime-macos.zip, pinned by
  macos_arduino_runtime_archive_sha256 in release/release-manifest.json and
  described by src-tauri/resources/arduino-runtime-manifest-macos.json and
  release/arduino-runtime-entries-macos.json;
- src-tauri/resources/licenses/BUNDLED_COMPONENTS-macos.txt;
- release/third-party-sources-macos.json.

It then builds one universal app (Apple Silicon and Intel) with
"tauri build --target universal-apple-darwin", which src-tauri/tauri.macos.conf.json
makes an ad-hoc signed .app, then "tauri bundle" puts it in a DMG (retried when
hdiutil reports "Resource busy", which a virus scanner can cause). The app is not notarized: there is no
Apple Developer account (docs/MACOS_SUPPORT_PLAN.md). Before staging, it checks
the result: both architectures in the main program, a valid ad-hoc signature
over the whole bundle, the minimum macOS version, the version, and that the
bundled runtime, runtime manifest and notices are the reviewed files; then it
mounts the DMG read-only and checks the app inside it the same way.

Output in dist/ (only artifacts from this run):
  WVU-Bioinstrumentation-Studio-<version>-macOS-universal.dmg
  WVU-Bioinstrumentation-Studio-<version>-macOS-universal.dmg.sha256
  WVU-Bioinstrumentation-Studio-<version>-macOS-build-info.txt
  WVU-Bioinstrumentation-Studio-<version>-macOS-third-party-sources.zip and .sha256

Both Rust targets must be installed for the pinned toolchain:
  rustup target add aarch64-apple-darwin x86_64-apple-darwin

.PARAMETER AllowDirty
Build from a working tree with uncommitted changes (an explicitly reviewed
temporary candidate only).

.PARAMETER ThirdPartySourcesZip
A source bundle already built with scripts/build_third_party_sources.ps1 for
this version (WVU-Bioinstrumentation-Studio-<version>-macOS-third-party-sources.zip,
with its .sha256 beside it). It is verified against
release/third-party-sources-macos.json (-VerifyBundle) and copied to dist/.
Without it, the bundle is built into dist/, which needs network access and Go.

.PARAMETER SourcesDownloadCache
Passed to build_third_party_sources.ps1 as -DownloadCache when the bundle is
built here.

.PARAMETER GoExe
Passed to build_third_party_sources.ps1 when the bundle is built here.
Default: go on PATH, else /usr/local/go/bin/go.
#>
#Requires -Version 7.2
[CmdletBinding()]
param(
  [switch]$AllowDirty,
  [string]$ThirdPartySourcesZip,
  [string]$SourcesDownloadCache,
  [string]$GoExe
)

$ErrorActionPreference = 'Stop'
if (-not $IsMacOS) { throw 'build_mac_release.ps1 builds the macOS app and runs only on macOS. On Windows use scripts/build_student_release.ps1.' }

$projectRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$tauriRoot = Join-Path $projectRoot 'src-tauri'
$resourceRoot = Join-Path $tauriRoot 'resources'
$runtimeArchive = Join-Path $resourceRoot 'arduino-runtime-macos.zip'
$manifestPath = Join-Path $resourceRoot 'arduino-runtime-manifest-macos.json'
$releaseManifestPath = Join-Path $projectRoot 'release/release-manifest.json'
$referenceFirmwarePath = Join-Path $projectRoot 'firmware/reference_unor4wifi/reference_unor4wifi.ino'
$tauriConfigPath = Join-Path $tauriRoot 'tauri.conf.json'
$macConfigPath = Join-Path $tauriRoot 'tauri.macos.conf.json'
$noticeName = 'BUNDLED_COMPONENTS-macos.txt'
$componentNoticePath = Join-Path $resourceRoot "licenses/$noticeName"
$bossacLicensePath = Join-Path $resourceRoot 'licenses/bossac-LICENSE.txt'
$licensePath = Join-Path $projectRoot 'LICENSE'
$noticePath = Join-Path $projectRoot 'NOTICE'
$runtimeEntriesPath = Join-Path $projectRoot 'release/arduino-runtime-entries-macos.json'
$sourcesManifestPath = Join-Path $projectRoot 'release/third-party-sources-macos.json'
$minimumSystemVersion = '13.0'
if ($ThirdPartySourcesZip) { $ThirdPartySourcesZip = $PSCmdlet.GetUnresolvedProviderPathFromPSPath($ThirdPartySourcesZip) }
if ($SourcesDownloadCache) { $SourcesDownloadCache = $PSCmdlet.GetUnresolvedProviderPathFromPSPath($SourcesDownloadCache) }
if ($GoExe) { $GoExe = $PSCmdlet.GetUnresolvedProviderPathFromPSPath($GoExe) }
$releaseManifest = Get-Content -LiteralPath $releaseManifestPath -Raw | ConvertFrom-Json
$appVersion = [string]$releaseManifest.app_version
if ($appVersion -notmatch '^\d+\.\d+\.\d+$') {
  throw "Release manifest app_version is not semantic version text: $appVersion"
}
$releaseNotesPath = Join-Path $projectRoot "RELEASE_NOTES_$appVersion.md"
$distParent = Join-Path $projectRoot 'dist'
$dmgName = "WVU-Bioinstrumentation-Studio-$appVersion-macOS-universal.dmg"
$dmgPath = Join-Path $distParent $dmgName
$dmgChecksumPath = "$dmgPath.sha256"
$buildInfoPath = Join-Path $distParent "WVU-Bioinstrumentation-Studio-$appVersion-macOS-build-info.txt"
# Published beside the disk image and the Windows source bundle.
$sourcesBundleName = "WVU-Bioinstrumentation-Studio-$appVersion-macOS-third-party-sources"
$sourcesBundlePath = Join-Path $distParent "$sourcesBundleName.zip"
$sourcesBundleChecksumPath = "$sourcesBundlePath.sha256"
$appName = 'WVU Bioinstrumentation Studio.app'
$mainBinaryName = 'wvu_bioinstrumentation_studio'
$bundleRoot = Join-Path $tauriRoot 'target/universal-apple-darwin/release/bundle'

function Invoke-NativeChecked {
  param(
    [Parameter(Mandatory = $true)][string]$Label,
    [Parameter(Mandatory = $true)][scriptblock]$Action
  )
  & $Action
  if ($LASTEXITCODE -ne 0) {
    throw "$Label failed with exit code $LASTEXITCODE. Release packaging stopped; no artifact from this run will be staged."
  }
}

# Runs a program and returns its standard output and error as one text.
function Invoke-Tool {
  param(
    [Parameter(Mandatory = $true)][string]$Label,
    [Parameter(Mandatory = $true)][string]$FilePath,
    [string[]]$Arguments = @()
  )
  $output = & $FilePath @Arguments 2>&1 | ForEach-Object { "$_" }
  if ($LASTEXITCODE -ne 0) {
    throw "$Label failed with exit code $LASTEXITCODE`: $($output -join "`n")"
  }
  return ($output -join "`n")
}

function Get-Sha256 {
  param([Parameter(Mandatory = $true)][string]$Path)
  return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

# The sha256sum layout, LF line endings, UTF-8 without a BOM, so
# "shasum -a 256 -c" works in the folder that holds the listed files.
function Write-ChecksumFile {
  param(
    [Parameter(Mandatory = $true)][string]$Path,
    [Parameter(Mandatory = $true)][string[]]$Files
  )
  $lines = foreach ($file in $Files) { '{0}  {1}' -f (Get-Sha256 $file), (Split-Path -Leaf $file) }
  [IO.File]::WriteAllText($Path, (($lines -join "`n") + "`n"), [Text.UTF8Encoding]::new($false))
}

# Checks a built app bundle: the program, its signature and the reviewed files.
function Test-AppBundle {
  param(
    [Parameter(Mandatory = $true)][string]$App,
    [Parameter(Mandatory = $true)][string]$Label
  )
  $contents = Join-Path $App 'Contents'
  # Tauri's explicit main binary is the only program in Contents/MacOS.
  $programs = @(Get-ChildItem -LiteralPath (Join-Path $contents 'MacOS') -Force | ForEach-Object Name)
  if ($programs.Count -ne 1 -or $programs[0] -cne $mainBinaryName) {
    throw "$Label has Contents/MacOS/$($programs -join ', '); expected only $mainBinaryName."
  }
  $program = Join-Path $contents "MacOS/$mainBinaryName"
  $archs = @((Invoke-Tool 'lipo -archs' '/usr/bin/lipo' @('-archs', $program)) -split '\s+' | Where-Object { $_ } | Sort-Object)
  if (($archs -join ' ') -cne 'arm64 x86_64') { throw "$Label's program has architectures '$($archs -join ' ')'; a universal app needs arm64 and x86_64." }

  # A valid ad-hoc signature that seals every file of the bundle, so a
  # changed resource is detected and Apple Silicon runs the arm64 code.
  [void](Invoke-Tool "codesign --verify $Label" '/usr/bin/codesign' @('--verify', '--deep', '--strict', '--verbose=2', $App))
  $details = Invoke-Tool "codesign -dvv $Label" '/usr/bin/codesign' @('-dvv', $App)
  if ($details -notmatch '(?m)^Signature=adhoc$') { throw "$Label is not ad-hoc signed:`n$details" }
  if ($details -notmatch '(?m)^CodeDirectory .*flags=0x[0-9a-f]*\(.*runtime.*\)') { throw "$Label is not signed with the hardened runtime:`n$details" }
  if ($details -notmatch '(?m)^Sealed Resources version=2 rules=\d+ files=\d+') { throw "$Label's signature does not seal its resources:`n$details" }

  $plist = Join-Path $contents 'Info.plist'
  foreach ($pair in @(
      @('CFBundleShortVersionString', $appVersion),
      @('CFBundleExecutable', $mainBinaryName),
      @('LSMinimumSystemVersion', $minimumSystemVersion),
      @('CFBundleIdentifier', $tauriConfig.identifier))) {
    $value = (Invoke-Tool "PlistBuddy $($pair[0])" '/usr/libexec/PlistBuddy' @('-c', "Print :$($pair[0])", $plist)).Trim()
    if ($value -cne $pair[1]) { throw "$Label Info.plist $($pair[0]) is '$value'; expected '$($pair[1])'." }
  }

  # The reviewed files, installed under the names the Rust code reads.
  $resources = Join-Path $contents 'Resources/resources'
  foreach ($pair in @(
      @('arduino-runtime.zip', $runtimeArchive),
      @('arduino-runtime-manifest.json', $manifestPath),
      @('licenses/BUNDLED_COMPONENTS.txt', $componentNoticePath),
      @('licenses/bossac-LICENSE.txt', $bossacLicensePath),
      @('licenses/LICENSE.txt', (Join-Path $resourceRoot 'licenses/LICENSE.txt')),
      @('licenses/NOTICE.txt', (Join-Path $resourceRoot 'licenses/NOTICE.txt')))) {
    $installed = Join-Path $resources $pair[0]
    if (-not (Test-Path -LiteralPath $installed -PathType Leaf)) { throw "$Label lacks Contents/Resources/resources/$($pair[0])." }
    if ((Get-Sha256 $installed) -cne (Get-Sha256 $pair[1])) { throw "$Label's resources/$($pair[0]) differs from $($pair[1])." }
  }
  Write-Host "$Label`: universal (arm64, x86_64), ad-hoc signed with the hardened runtime, macOS $minimumSystemVersion or later, version $appVersion, reviewed runtime and notices."
}

Set-Location $projectRoot
$dirty = @(git status --short)
if ($LASTEXITCODE -ne 0) {
  throw "git status failed with exit code $LASTEXITCODE. Release builds must run from a Git work tree."
}
if ($dirty.Count -gt 0 -and -not $AllowDirty) {
  throw "Working tree is not clean. Review changes or rerun with -AllowDirty after confirming the intended release scope."
}
if ($dirty.Count -gt 0) {
  Write-Warning 'Building from a dirty working tree by explicit request.'
}
$sourceCommit = (git rev-parse HEAD)
if ($LASTEXITCODE -ne 0) {
  throw "git rev-parse HEAD failed with exit code $LASTEXITCODE."
}

$diagnosticBins = @(Get-ChildItem -LiteralPath (Join-Path $tauriRoot 'src/bin') -Filter '*.rs' -File -ErrorAction SilentlyContinue)
if ($diagnosticBins.Count -gt 0) {
  throw "Diagnostic Rust binaries are present under src-tauri/src/bin ($(($diagnosticBins | ForEach-Object Name) -join ', ')). Move them outside the release worktree before packaging; they must never be eligible as the application binary."
}

foreach ($required in @(
  $runtimeArchive,
  $manifestPath,
  $releaseManifestPath,
  $tauriConfigPath,
  $macConfigPath,
  $referenceFirmwarePath,
  $componentNoticePath,
  $bossacLicensePath,
  $licensePath,
  $noticePath,
  $releaseNotesPath,
  $runtimeEntriesPath,
  $sourcesManifestPath
)) {
  if (-not (Test-Path -LiteralPath $required)) {
    throw "Required pinned release asset is missing: $required"
  }
}

$installedTargets = @(rustup target list --installed)
if ($LASTEXITCODE -ne 0) { throw 'rustup target list failed. The universal build needs rustup.' }
foreach ($target in @('aarch64-apple-darwin', 'x86_64-apple-darwin')) {
  if ($installedTargets -cnotcontains $target) { throw "The Rust target $target is not installed. Run: rustup target add aarch64-apple-darwin x86_64-apple-darwin" }
}

# The shared check, also run by CI (it covers the macOS runtime manifest,
# entries file, pinned SHA-256 and resource mapping too).
& (Join-Path $PSScriptRoot 'check_release_consistency.ps1') -ProjectRoot $projectRoot
if ($LASTEXITCODE -ne 0) {
  throw 'Release metadata is inconsistent (listed above). Release packaging stopped.'
}

$tauriConfig = Get-Content -LiteralPath $tauriConfigPath -Raw | ConvertFrom-Json
if ([string]::IsNullOrWhiteSpace($tauriConfig.build.frontendDist) -or $tauriConfig.build.frontendDist -match '^[a-z][a-z0-9+.-]*://') {
  throw 'The production Tauri frontendDist must be a local filesystem path, never a development URL.'
}
if ([string]::IsNullOrWhiteSpace($tauriConfig.build.beforeBuildCommand)) {
  throw 'The production Tauri configuration must define a frontend build command.'
}
if ($tauriConfig.mainBinaryName -ne $mainBinaryName) {
  throw "The production Tauri configuration must explicitly select $mainBinaryName as the application binary."
}
$macConfig = Get-Content -LiteralPath $macConfigPath -Raw | ConvertFrom-Json
if ((@($macConfig.bundle.targets) -join ',') -cne 'app,dmg') { throw 'src-tauri/tauri.macos.conf.json must build the app and dmg targets.' }
if ($macConfig.bundle.macOS.signingIdentity -cne '-') { throw 'src-tauri/tauri.macos.conf.json must sign ad hoc (signingIdentity "-"): there is no Apple Developer identity.' }
if ($macConfig.bundle.macOS.minimumSystemVersion -cne $minimumSystemVersion) { throw "src-tauri/tauri.macos.conf.json minimumSystemVersion must be $minimumSystemVersion." }
$frontendDistPath = [System.IO.Path]::GetFullPath((Join-Path $tauriRoot $tauriConfig.build.frontendDist))

# The pinned macOS runtime and the rules for what it must and must not hold.
$runtimeManifest = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json
$expectedRuntimeArchiveSha256 = [string]$releaseManifest.macos_arduino_runtime_archive_sha256
if ($expectedRuntimeArchiveSha256 -notmatch '^[0-9a-f]{64}$') {
  throw 'Release manifest is missing the reviewed macOS Arduino runtime archive SHA-256 (macos_arduino_runtime_archive_sha256).'
}
$runtimeArchiveHash = Get-Sha256 $runtimeArchive
if ($runtimeArchiveHash -cne $expectedRuntimeArchiveSha256) {
  throw "macOS Arduino runtime archive hash does not match the reviewed manifest: $runtimeArchiveHash"
}
Add-Type -AssemblyName System.IO.Compression.FileSystem
$runtimeEntryRules = Get-Content -LiteralPath $runtimeEntriesPath -Raw | ConvertFrom-Json
foreach ($field in @('arduino_cli', 'renesas_uno_core', 'bundle_revision', 'platform')) {
  if ([string]$runtimeEntryRules.$field -cne [string]$runtimeManifest.$field) {
    throw "release/arduino-runtime-entries-macos.json $field '$($runtimeEntryRules.$field)' does not match arduino-runtime-manifest-macos.json '$($runtimeManifest.$field)'."
  }
}
$runtimeZip = [System.IO.Compression.ZipFile]::OpenRead($runtimeArchive)
try {
  $runtimeEntries = @($runtimeZip.Entries | ForEach-Object FullName)
  foreach ($entry in @($runtimeEntryRules.required_entries)) {
    if ($runtimeEntries -cnotcontains $entry) { throw "macOS Arduino runtime archive is missing: $entry" }
  }
  foreach ($prefix in @($runtimeEntryRules.forbidden_prefixes)) {
    $forbidden = @($runtimeEntries | Where-Object { $_.StartsWith($prefix, [StringComparison]::Ordinal) } | Select-Object -First 1)
    if ($forbidden.Count -gt 0) { throw "macOS Arduino runtime archive contains an entry it must not ship: $($forbidden[0])" }
  }
  # The application accepts an extracted runtime only when its
  # runtime-manifest.json equals the installed manifest, platform included.
  $reader = [System.IO.StreamReader]::new($runtimeZip.GetEntry('runtime-manifest.json').Open(), [System.Text.Encoding]::UTF8)
  try { $archivedManifest = $reader.ReadToEnd() | ConvertFrom-Json } finally { $reader.Dispose() }
  foreach ($field in @('runtime_schema', 'arduino_cli', 'renesas_uno_core', 'bundle_revision', 'platform')) {
    if ([string]$archivedManifest.$field -cne [string]$runtimeManifest.$field) {
      throw "The runtime archive's runtime-manifest.json $field '$($archivedManifest.$field)' does not match arduino-runtime-manifest-macos.json '$($runtimeManifest.$field)'."
    }
  }
} finally {
  $runtimeZip.Dispose()
}
& (Join-Path $PSScriptRoot 'audit_bundled_runtime_notices.ps1') -ArchivePath $runtimeArchive -EntriesPath $runtimeEntriesPath -NoticeFile $noticeName

# The corresponding-source bundle of the macOS runtime is a release asset of
# this version, published beside the disk image.
& (Join-Path $PSScriptRoot 'check_third_party_sources.ps1') -ProjectRoot $projectRoot
if ($LASTEXITCODE -ne 0) {
  throw 'The third-party source manifests are inconsistent (listed above). Release packaging stopped.'
}
$sourcesManifest = Get-Content -LiteralPath $sourcesManifestPath -Raw | ConvertFrom-Json
if ($sourcesManifest.bundle_name -cne $sourcesBundleName -or @($sourcesManifest.applies_to.app_versions) -cnotcontains $appVersion -or @($sourcesManifest.applies_to.installers) -cnotcontains $dmgName) {
  throw "release/third-party-sources-macos.json describes $($sourcesManifest.bundle_name) for $(@($sourcesManifest.applies_to.app_versions) -join ', ') ($(@($sourcesManifest.applies_to.installers) -join ', ')), not $sourcesBundleName for $dmgName. Update its bundle_name, applies_to.app_versions and installers for $appVersion."
}
New-Item -ItemType Directory -Force -Path $distParent | Out-Null
foreach ($stale in @($sourcesBundlePath, $sourcesBundleChecksumPath)) {
  if ((Test-Path -LiteralPath $stale) -and -not ($ThirdPartySourcesZip -and $ThirdPartySourcesZip -ceq $sourcesBundlePath)) {
    Remove-Item -LiteralPath $stale -Force
  }
}
if ($ThirdPartySourcesZip) {
  if ([IO.Path]::GetFileName($ThirdPartySourcesZip) -cne "$sourcesBundleName.zip") {
    throw "-ThirdPartySourcesZip must be $sourcesBundleName.zip: $ThirdPartySourcesZip"
  }
  $providedChecksum = "$ThirdPartySourcesZip.sha256"
  foreach ($required in @($ThirdPartySourcesZip, $providedChecksum)) {
    if (-not (Test-Path -LiteralPath $required -PathType Leaf)) { throw "Third-party source bundle file is missing: $required" }
  }
  $recordedHash = ((Get-Content -LiteralPath $providedChecksum -Raw).Trim() -split '\s+')[0].ToLowerInvariant()
  $actualHash = Get-Sha256 $ThirdPartySourcesZip
  if ($actualHash -cne $recordedHash) { throw "$ThirdPartySourcesZip has SHA-256 $actualHash; its .sha256 file records $recordedHash." }
  # Offline and read only: a sidecar alone would accept a damaged or altered
  # bundle whose .sha256 was rewritten.
  & (Join-Path $PSScriptRoot 'build_third_party_sources.ps1') -Manifest $sourcesManifestPath -VerifyBundle $ThirdPartySourcesZip
  if ($LASTEXITCODE -ne 0) {
    throw "$ThirdPartySourcesZip is not the bundle release/third-party-sources-macos.json describes (listed above). Rebuild it."
  }
  if ($ThirdPartySourcesZip -cne $sourcesBundlePath) {
    Copy-Item -LiteralPath $ThirdPartySourcesZip -Destination $sourcesBundlePath
    Copy-Item -LiteralPath $providedChecksum -Destination $sourcesBundleChecksumPath
  }
} else {
  $sourcesArguments = @{
    Manifest = $sourcesManifestPath
    OutputDir = $distParent
    Runtime = $runtimeArchive
    Force = $true
  }
  if ($SourcesDownloadCache) { $sourcesArguments.DownloadCache = $SourcesDownloadCache }
  if ($GoExe) { $sourcesArguments.GoExe = $GoExe }
  & (Join-Path $PSScriptRoot 'build_third_party_sources.ps1') @sourcesArguments
  if ($LASTEXITCODE -ne 0) {
    throw "build_third_party_sources.ps1 failed with exit code $LASTEXITCODE. Release packaging stopped."
  }
}
Write-Host "Third-party source bundle: $sourcesBundlePath"

# npm ci installs exactly package-lock.json. Cargo commands use --locked so an
# out-of-date Cargo.lock stops the build instead of being rewritten.
Invoke-NativeChecked 'npm ci' { npm ci }
Invoke-NativeChecked 'cargo fmt' { cargo fmt --manifest-path src-tauri/Cargo.toml -- --check }
Invoke-NativeChecked 'cargo check' { cargo check --manifest-path src-tauri/Cargo.toml --all-targets --locked }
Invoke-NativeChecked 'cargo test' { cargo test --manifest-path src-tauri/Cargo.toml --locked }
Invoke-NativeChecked 'cargo clippy' { cargo clippy --manifest-path src-tauri/Cargo.toml --all-targets --locked -- -D warnings }
Invoke-NativeChecked 'npm run check' { npm run check }
Invoke-NativeChecked 'npm run build' { npm run build }
Invoke-NativeChecked 'npm test' { npm test }
if (-not (Test-Path -LiteralPath (Join-Path $frontendDistPath 'index.html'))) {
  throw "Tauri frontendDist is not a built local frontend with index.html: $frontendDistPath"
}

# Both architectures, merged with lipo into one program, then the .app
# (tauri.macos.conf.json). Arguments after the second `--` go to cargo build.
$releaseBuildStartedUtc = [DateTime]::UtcNow
Invoke-NativeChecked 'Tauri universal macOS build' { npm run tauri -- build --target universal-apple-darwin --bundles app -- --locked }

# The DMG from the app just built, without compiling again. The app is named
# too: "tauri bundle" deletes any bundle it was not asked for. hdiutil mounts a
# temporary volume to fill it; an on-access virus scanner (Sophos on WVU-managed
# Macs) can hold that volume for a minute after a large build, and hdiutil then
# fails with "Resource busy". Only that error is retried; --verbose makes Tauri
# show the output of its DMG script, where hdiutil reports it.
$dmgFolder = Join-Path $bundleRoot 'dmg'
$dmgAttempts = 5
for ($attempt = 1; ; $attempt++) {
  Get-ChildItem -LiteralPath $dmgFolder -Filter 'rw.*.dmg' -File -ErrorAction SilentlyContinue | Remove-Item -Force
  $dmgOutput = @(npm run tauri -- bundle --target universal-apple-darwin --bundles app,dmg --verbose 2>&1 | ForEach-Object { Write-Host "$_"; "$_" })
  if ($LASTEXITCODE -eq 0) { break }
  if ($attempt -ge $dmgAttempts -or -not ($dmgOutput -match 'Resource busy')) {
    throw "Tauri DMG bundle failed with exit code $LASTEXITCODE (attempt $attempt of $dmgAttempts). Release packaging stopped; no artifact from this run will be staged."
  }
  Write-Host "hdiutil reported 'Resource busy' (attempt $attempt of $dmgAttempts); waiting 60 seconds before retrying the DMG."
  Start-Sleep -Seconds 60
}

$app = Join-Path $bundleRoot "macos/$appName"
if (-not (Test-Path -LiteralPath $app -PathType Container) -or (Get-Item -LiteralPath (Join-Path $app 'Contents/Info.plist')).LastWriteTimeUtc -lt $releaseBuildStartedUtc) {
  throw "Tauri did not produce $app in this run."
}
$dmgs = @(Get-ChildItem -LiteralPath $dmgFolder -Filter '*.dmg' -File -ErrorAction SilentlyContinue | Where-Object { -not $_.Name.StartsWith('rw.') -and $_.LastWriteTimeUtc -ge $releaseBuildStartedUtc })
if ($dmgs.Count -ne 1) {
  throw "Expected exactly one DMG produced by this run after $releaseBuildStartedUtc; found $($dmgs.Count). Refusing to stage a stale disk image."
}
Test-AppBundle -App $app -Label 'The built app'

# The app inside the disk image, as a student receives it.
[void](Invoke-Tool 'hdiutil verify' '/usr/bin/hdiutil' @('verify', $dmgs[0].FullName))
$mountPoint = Join-Path ([IO.Path]::GetTempPath()) ("wvu-dmg-" + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $mountPoint | Out-Null
[void](Invoke-Tool 'hdiutil attach' '/usr/bin/hdiutil' @('attach', '-readonly', '-nobrowse', '-noautoopen', '-mountpoint', $mountPoint, $dmgs[0].FullName))
try {
  $volumeItems = @(Get-ChildItem -LiteralPath $mountPoint -Force | Where-Object { -not $_.Name.StartsWith('.') } | ForEach-Object Name | Sort-Object)
  if (($volumeItems -join '|') -cne "Applications|$appName") { throw "The DMG holds '$($volumeItems -join "', '")'; expected the app and an Applications link." }
  Test-AppBundle -App (Join-Path $mountPoint $appName) -Label 'The app in the DMG'
} finally {
  & /usr/bin/hdiutil detach $mountPoint -quiet
  if ($LASTEXITCODE -ne 0) { & /usr/bin/hdiutil detach $mountPoint -force -quiet }
  Remove-Item -LiteralPath $mountPoint -Force -ErrorAction SilentlyContinue
}

foreach ($stale in @($dmgPath, $dmgChecksumPath, $buildInfoPath)) {
  if (Test-Path -LiteralPath $stale) { Remove-Item -LiteralPath $stale -Force }
}
Copy-Item -LiteralPath $dmgs[0].FullName -Destination $dmgPath
Write-ChecksumFile -Path $dmgChecksumPath -Files @($dmgPath)

# Build provenance for the maintainer.
$tauriCliVersion = (Get-Content -LiteralPath (Join-Path $projectRoot 'node_modules/@tauri-apps/cli/package.json') -Raw | ConvertFrom-Json).version
$buildInfo = @(
  "WVU Bioinstrumentation Studio $appVersion for macOS (universal: Apple Silicon and Intel)",
  "Built (UTC): $($releaseBuildStartedUtc.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'"))",
  "Source commit: $sourceCommit",
  "Working tree: $(if ($dirty.Count -gt 0) { 'dirty (built with -AllowDirty)' } else { 'clean' })",
  "Signature: ad-hoc (codesign -s -), hardened runtime; not notarized (no Apple Developer account). Students open the first launch with Open Anyway.",
  "Minimum macOS: $minimumSystemVersion",
  "macOS: $((Invoke-Tool 'sw_vers' '/usr/bin/sw_vers' @('-productVersion')).Trim()) on $((Invoke-Tool 'uname -m' '/usr/bin/uname' @('-m')).Trim())",
  "rustc: $(Invoke-Tool 'rustc --version' 'rustc' @('--version'))",
  "cargo: $(Invoke-Tool 'cargo --version' 'cargo' @('--version'))",
  "node: $(Invoke-Tool 'node --version' 'node' @('--version'))",
  "npm: $(Invoke-Tool 'npm --version' 'npm' @('--version'))",
  "@tauri-apps/cli: $tauriCliVersion",
  "PowerShell: $($PSVersionTable.PSVersion)",
  "Arduino runtime: $([IO.Path]::GetFileName($runtimeArchive)) SHA-256 $runtimeArchiveHash (macOS bundle revision $($runtimeManifest.bundle_revision), platform $($runtimeManifest.platform))",
  "Disk image: $dmgName SHA-256 $(Get-Sha256 $dmgPath)",
  "Third-party source bundle: $([IO.Path]::GetFileName($sourcesBundlePath)) SHA-256 $(Get-Sha256 $sourcesBundlePath)"
)
[IO.File]::WriteAllText($buildInfoPath, (($buildInfo -join "`n") + "`n"), [Text.UTF8Encoding]::new($false))

Write-Host "Disk image: $dmgPath"
Write-Host "Checksum: $dmgChecksumPath"
Write-Host "Build information: $buildInfoPath"
Write-Host "Third-party source bundle (attach to the release with the disk image): $sourcesBundlePath and $sourcesBundleChecksumPath"
Write-Host 'Manual release smoke test: copy the app to /Applications from the DMG, open it with Open Anyway, and run the macOS hardware acceptance (docs/MACOS_SUPPORT_PLAN.md, Step 8).'
