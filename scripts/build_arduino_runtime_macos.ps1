<#
.SYNOPSIS
Builds the offline Arduino runtime archive for macOS
(arduino-runtime-macos.zip) and proves that it compiles the reference firmware
without network access.

.DESCRIPTION
The macOS counterpart of scripts/build_arduino_runtime.ps1, which builds the
Windows archive and is left unchanged. The application extracts the archive to
~/Library/Application Support/WVU-BMEG/rt, writes its own arduino-cli.yaml
there (with the build cache inside the runtime folder), applies the
native-USB SerialUSB.h compatibility shim and runs Arduino CLI from that
folder (src-tauri/src/arduino_runtime.rs). This script never changes the
repository: it reads the reference sketch and the application's source, and
writes only under -WorkRoot and beside -OutputZip.

One archive serves every Mac. The compiler (arm-none-eabi-gcc 7-2017q4) and
bossac 1.9.1-arduino5 exist for macOS only as x86_64 programs, so Apple
Silicon needs Rosetta 2 for them in any case. The script therefore runs the
x86_64 build of Arduino CLI, which installs the x86_64 build of every tool:
all of them run natively on Intel Macs and under Rosetta on Apple Silicon.
Arduino's programs are shipped byte-identical; none is re-signed or merged
with lipo.

 1. Downloads Arduino CLI for macOS x86_64 and checks the archive's SHA-256
    against the value pinned below and against the release's checksums file.
 2. Writes a build-only CLI configuration with every folder under -WorkRoot,
    and runs every command with HOME and TMPDIR under -WorkRoot, so nothing
    is written to ~/Library/Arduino15 or ~/Library/Caches/arduino.
 3. Installs the pinned core and the library index, and requires exactly the
    pinned tool versions (as the Windows script does).
 4. Replaces each symbolic link in the installed tools (the macOS compiler
    has four .so links to its .0.so plug-ins) with a copy of its target: the
    archive holds regular files only, which the application's extractor
    writes with their Unix permissions.
 5. Checks every Mach-O file: it must contain x86_64 code, and any file with
    arm64 code must carry a valid signature (macOS refuses unsigned arm64
    code). Records each file's architectures and signature.
 6. Offline proof in a simulated home folder whose path, like the real
    ~/Library/Application Support, contains spaces: the application's shim
    and arduino-cli.yaml, all HTTP(S) sent to a dead proxy, the reference
    sketch compiled with the application's exact arguments, board details,
    and no file added or changed under data/packages or downloads, and
    nothing created in the simulated ~/Library/Arduino15 or
    ~/Library/Caches/arduino.
 7. Removes openocd and dfu-util (unused by the UNO R4 WiFi) unless
    -KeepUnusedTools is given, and repeats the proof.
 8. Strips per-machine files, adds runtime-manifest.json (with
    "platform": "macos-x86_64"), arduino-cli-LICENSE.txt and the GPL-2.0 and
    LGPL-2.1 texts.
 9. Writes the ZIP deterministically, as the Windows script does, and also
    records each entry's Unix mode (0755 for programs, 0644 otherwise) with a
    Unix "made by" field, so the application restores the executable bits.
10. Extracts the finished ZIP into a fresh simulated home and repeats the
    offline proof, and compares the archive with
    release/arduino-runtime-entries-macos.json (enforced for the revision
    that file describes).

The reviewed archive itself, not this script, is what a release pins: two
builds differ (see scripts/build_arduino_runtime.ps1, "What a rebuild
reproduces").

.PARAMETER WorkRoot
Folder for all intermediate files. Default: ~/wvu-rtbuild-macos. The script
marks the folder it uses (file .wvu-runtime-build); -Force deletes the
contents of a non-empty folder only when that marker is present.

.PARAMETER OutputZip
Path of the archive to write, outside the repository. Default:
<WorkRoot>/output/arduino-runtime-macos.zip. The .sha256 and inventory files
are written beside it.

.PARAMETER BundleRevision
bundle_revision written to runtime-manifest.json. The macOS archive has its
own revisions, independent of the Windows ones. Increase it whenever the
archive content changes.

.PARAMETER KeepUnusedTools
Keep openocd and dfu-util in the archive.

.PARAMETER ReferenceSketch
The reference .ino to compile. Default:
<ProjectRoot>/firmware/reference_unor4wifi/reference_unor4wifi.ino.

.PARAMETER ProjectRoot
Repository root. Default: the parent of this script's folder.

.PARAMETER DownloadCache
Optional folder for Arduino CLI's package downloads, outside -WorkRoot.

.PARAMETER CheckDeterminism
Write the ZIP a second time from the same folder and require the same SHA-256.

.PARAMETER Force
Empty a non-empty -WorkRoot that carries this script's marker, and replace an
existing -OutputZip.

.EXAMPLE
pwsh -NoProfile -File scripts/build_arduino_runtime_macos.ps1 -OutputZip ~/wvu-rtout-macos/arduino-runtime-macos.zip -BundleRevision 1 -DownloadCache ~/wvu-arduino-downloads-macos -CheckDeterminism
#>
#Requires -Version 7.2
[CmdletBinding()]
param(
  [string]$WorkRoot = '~/wvu-rtbuild-macos',
  [string]$OutputZip,
  [ValidateRange(1, 1000000)][int]$BundleRevision = 1,
  [switch]$KeepUnusedTools,
  [string]$ReferenceSketch,
  [string]$ProjectRoot,
  [string]$DownloadCache,
  [switch]$CheckDeterminism,
  [switch]$Force
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$PSNativeCommandUseErrorActionPreference = $false

if (-not $IsMacOS) { throw 'This script builds the macOS runtime and runs only on macOS. Use scripts/build_arduino_runtime.ps1 on Windows.' }

# --- Pinned inputs --------------------------------------------------------------
# Changing any of these needs a review of the new upstream component, its
# licenses and the release metadata.

$RuntimePlatform = 'macos-x86_64'
$CliVersion = '1.6.0'
$CliArchiveName = "arduino-cli_${CliVersion}_macOS_64bit.tar.gz"
$CliArchiveUrl = "https://downloads.arduino.cc/arduino-cli/$CliArchiveName"
$CliChecksumsUrl = "https://github.com/arduino/arduino-cli/releases/download/v$CliVersion/$CliVersion-checksums.txt"
$CliArchiveSha256 = 'af6a30cf5f57cc076b45fe55c6fd389440156f70706e7f8d3302a11a9fe32913'

$CorePackager = 'arduino'
$CoreArchitecture = 'renesas_uno'
$CoreVersion = '1.6.0'
$GccVersion = '7-2017q4'
$BossacVersion = '1.9.1-arduino5'
$UnusedTools = @('openocd', 'dfu-util')
# The same reviewed versions as the Windows runtime.
$PinnedTools = @(
  [pscustomobject]@{ Package = 'arduino'; Name = 'arm-none-eabi-gcc'; Version = $GccVersion },
  [pscustomobject]@{ Package = 'arduino'; Name = 'bossac'; Version = $BossacVersion },
  [pscustomobject]@{ Package = 'arduino'; Name = 'dfu-util'; Version = '0.11.0-arduino5' },
  [pscustomobject]@{ Package = 'arduino'; Name = 'openocd'; Version = '0.11.0-arduino2' },
  [pscustomobject]@{ Package = 'builtin'; Name = 'ctags'; Version = '5.8-arduino12' },
  [pscustomobject]@{ Package = 'builtin'; Name = 'dfu-discovery'; Version = '0.1.2' },
  [pscustomobject]@{ Package = 'builtin'; Name = 'mdns-discovery'; Version = '1.1.0' },
  [pscustomobject]@{ Package = 'builtin'; Name = 'serial-discovery'; Version = '1.5.2' },
  [pscustomobject]@{ Package = 'builtin'; Name = 'serial-monitor'; Version = '0.15.0' }
)
$WorkRootMarker = '.wvu-runtime-build'

$LicenseTexts = @(
  [pscustomobject]@{
    Name = 'GPL-2.0.txt'
    Url = 'https://www.gnu.org/licenses/old-licenses/gpl-2.0.txt'
    Sha256 = 'edaef632cbb643e4e7a221717a6c441a4c1a7c918e6e4d56debc3d8739b233f6'
    Heading = 'GNU GENERAL PUBLIC LICENSE'
    Version = 'Version 2, June 1991'
  },
  [pscustomobject]@{
    Name = 'LGPL-2.1.txt'
    Url = 'https://www.gnu.org/licenses/old-licenses/lgpl-2.1.txt'
    Sha256 = '20e50fe7aae3e56378ebf0417d9de904f55a0e61e4df315333e632a4d3555d95'
    Heading = 'GNU LESSER GENERAL PUBLIC LICENSE'
    Version = 'Version 2.1, February 1999'
  }
)

$ZipTimestamp = [DateTimeOffset]::new(2026, 11, 10, 0, 0, 0, [TimeSpan]::Zero)
$DeadProxy = 'http://127.0.0.1:9'

$ShimMarker = '    virtual size_t write(const uint8_t *p, size_t len) override;'
$ShimComment = "    // WVU native-USB compatibility shim for the pinned core's libc _write hook."
$ShimMember = '    size_t write_raw(uint8_t *p, size_t len) { return write(p, len); }'
$ShimSignature = 'size_t write_raw(uint8_t *p, size_t len)'

$DataRootFiles = @('package_index.json', 'package_index.json.sig', 'library_index.json', 'library_index.json.sig')

# The simulated account folder of the proofs: spaces, like a real home such as
# "/Users/Ana María" and like "Application Support", and a long name.
$ProofAccountName = 'student with a long account name'

# Unix modes written into the ZIP (with the regular-file and folder types).
$ModeExecutable = 0x81ED  # 0100755
$ModeRegular = 0x81A4     # 0100644
$ModeFolder = 0x41ED      # 040755

# --- Helpers ----------------------------------------------------------------------

function Write-Step {
  param([Parameter(Mandatory = $true)][string]$Message)
  Write-Host ''
  Write-Host "==> $Message" -ForegroundColor Cyan
}

function Get-Sha256 {
  param([Parameter(Mandatory = $true)][string]$Path)
  return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

function Resolve-FullPath {
  param([Parameter(Mandatory = $true)][string]$Path)
  return $PSCmdlet.GetUnresolvedProviderPathFromPSPath($Path).TrimEnd('/')
}

function Test-PathInside {
  param([string]$Path, [string]$Folder)
  return $Path -eq $Folder -or $Path.StartsWith("$Folder/", [StringComparison]::OrdinalIgnoreCase)
}

function Assert-Sha256 {
  param(
    [Parameter(Mandatory = $true)][string]$Path,
    [Parameter(Mandatory = $true)][string]$Expected,
    [Parameter(Mandatory = $true)][string]$Description
  )
  $actual = Get-Sha256 $Path
  if ($actual -cne $Expected.ToLowerInvariant()) {
    throw "$Description has SHA-256 $actual, expected $Expected. Stopped before using it."
  }
  Write-Host "SHA-256 verified: $Description ($actual)"
}

function Format-CommandLine {
  param([string[]]$Arguments)
  return ($Arguments | ForEach-Object {
      if ($_ -eq '' -or $_ -match '[\s"]') { '"' + ($_ -replace '"', '\"') + '"' } else { $_ }
    }) -join ' '
}

function New-EmptyDirectory {
  param([Parameter(Mandatory = $true)][string]$Path)
  if (Test-Path -LiteralPath $Path) {
    if (@(Get-ChildItem -LiteralPath $Path -Force).Count -gt 0) { throw "Folder is not empty: $Path" }
  } else {
    New-Item -ItemType Directory -Path $Path | Out-Null
  }
}

function Save-Download {
  param(
    [Parameter(Mandatory = $true)][string]$Url,
    [Parameter(Mandatory = $true)][string]$Folder,
    [Parameter(Mandatory = $true)][string]$FileName
  )
  New-EmptyDirectory $Folder
  $path = Join-Path $Folder $FileName
  Write-Host "Downloading $Url"
  Invoke-WebRequest -Uri $Url -OutFile $path -MaximumRedirection 5
  return $path
}

# Runs a system tool and returns its exit code and combined output.
function Invoke-Tool {
  param([Parameter(Mandatory = $true)][string]$Executable, [string[]]$Arguments = @())
  $previous = $ErrorActionPreference
  $ErrorActionPreference = 'Continue'
  try {
    $output = @(& $Executable @Arguments 2>&1 | ForEach-Object { [string]$_ })
    return [pscustomobject]@{ ExitCode = $LASTEXITCODE; Output = ($output -join "`n").Trim() }
  } finally {
    $ErrorActionPreference = $previous
  }
}

function Assert-Tool {
  param([Parameter(Mandatory = $true)][string]$Executable, [string[]]$Arguments = @(), [string]$Description)
  $result = Invoke-Tool $Executable $Arguments
  if ($result.ExitCode -ne 0) { throw "$Description failed with exit code $($result.ExitCode): $($result.Output)" }
  return $result.Output
}

$script:LogIndex = 0
$script:CommandLog = [System.Collections.Generic.List[string]]::new()

# Runs the verified arduino-cli with an explicit configuration file. Any
# ARDUINO_* variable of the calling session is removed for the call, and the
# given variables are set; all are restored afterwards.
function Invoke-ArduinoCli {
  param(
    [Parameter(Mandatory = $true)][string]$Executable,
    [Parameter(Mandatory = $true)][string]$ConfigFile,
    [Parameter(Mandatory = $true)][string[]]$Arguments,
    [Parameter(Mandatory = $true)][hashtable]$Environment,
    [Parameter(Mandatory = $true)][string]$WorkingDirectory,
    [Parameter(Mandatory = $true)][string]$Label,
    [switch]$AllowFailure,
    [switch]$Quiet
  )
  $argv = @('--config-file', $ConfigFile) + $Arguments
  $commandLine = 'arduino-cli ' + (Format-CommandLine $argv)
  Write-Host "> $commandLine"
  $script:CommandLog.Add($commandLine)
  $names = @(Get-ChildItem env: | Where-Object Name -Like 'ARDUINO_*' | ForEach-Object Name) + @($Environment.Keys)
  $saved = @{}
  foreach ($name in ($names | Sort-Object -Unique)) { $saved[$name] = [Environment]::GetEnvironmentVariable($name) }
  $watch = [Diagnostics.Stopwatch]::StartNew()
  $previousPreference = $ErrorActionPreference
  Push-Location -LiteralPath $WorkingDirectory
  try {
    foreach ($name in $saved.Keys) { [Environment]::SetEnvironmentVariable($name, $null) }
    foreach ($name in $Environment.Keys) { [Environment]::SetEnvironmentVariable($name, $Environment[$name]) }
    $ErrorActionPreference = 'Continue'
    $output = @(& $Executable @argv 2>&1)
    $exitCode = $LASTEXITCODE
  } finally {
    $ErrorActionPreference = $previousPreference
    foreach ($name in $saved.Keys) { [Environment]::SetEnvironmentVariable($name, $saved[$name]) }
    Pop-Location
  }
  $watch.Stop()
  $stdout = (@($output | Where-Object { $_ -isnot [Management.Automation.ErrorRecord] } | ForEach-Object { [string]$_ }) -join "`n")
  $stderr = (@($output | Where-Object { $_ -is [Management.Automation.ErrorRecord] } | ForEach-Object { $_.ToString() }) -join "`n")
  $script:LogIndex++
  $logPath = Join-Path $script:LogRoot ('{0:D2}-{1}.txt' -f $script:LogIndex, $Label)
  [IO.File]::WriteAllText($logPath,
    "> $commandLine`nexit code: $exitCode`nseconds: $([math]::Round($watch.Elapsed.TotalSeconds, 1))`n`n--- stdout ---`n$stdout`n`n--- stderr ---`n$stderr`n",
    [Text.UTF8Encoding]::new($false))
  if (-not $Quiet) {
    if ($stdout) { Write-Host $stdout }
    if ($stderr) { Write-Host $stderr -ForegroundColor Yellow }
  }
  Write-Host ("  exit code {0} after {1:N1} s (log: {2})" -f $exitCode, $watch.Elapsed.TotalSeconds, $logPath)
  if ($exitCode -ne 0 -and -not $AllowFailure) {
    throw "arduino-cli $($Arguments -join ' ') failed with exit code $exitCode. See $logPath."
  }
  return [pscustomobject]@{
    Command = $commandLine; ExitCode = $exitCode; StdOut = $stdout; StdErr = $stderr
    Seconds = [math]::Round($watch.Elapsed.TotalSeconds, 1); Log = $logPath
  }
}

function ConvertTo-YamlPath {
  param([Parameter(Mandatory = $true)][string]$Path)
  return (ConvertTo-Json -InputObject ($Path.Replace('\', '/')) -Compress)
}

# Byte-for-byte the configuration the application writes on macOS
# (cli_config_text: the Windows text plus the build cache inside the runtime).
function Get-AppCliConfigText {
  param([Parameter(Mandatory = $true)][string]$RuntimeRoot)
  return "directories:`n  data: $(ConvertTo-YamlPath (Join-Path $RuntimeRoot 'data'))`n  downloads: $(ConvertTo-YamlPath (Join-Path $RuntimeRoot 'downloads'))`n  user: $(ConvertTo-YamlPath (Join-Path $RuntimeRoot 'sketchbook'))`n" +
    "updater:`n  enable_notification: false`nnetwork:`n  cloud_api:`n    skip_board_detection_calls: true`n" +
    "build_cache:`n  path: $(ConvertTo-YamlPath (Join-Path $RuntimeRoot 'build-cache'))`n"
}

function Get-SerialUsbHeaderPath {
  param([Parameter(Mandatory = $true)][string]$RuntimeRoot)
  return Join-Path $RuntimeRoot "data/packages/$CorePackager/hardware/$CoreArchitecture/$CoreVersion/cores/arduino/usb/SerialUSB.h"
}

function Add-NativeUsbShim {
  param([Parameter(Mandatory = $true)][string]$RuntimeRoot)
  $header = Get-SerialUsbHeaderPath $RuntimeRoot
  $utf8 = [Text.UTF8Encoding]::new($false, $true)
  $source = $utf8.GetString([IO.File]::ReadAllBytes($header))
  if ($source.Contains($ShimSignature)) { return 'already present' }
  $index = $source.IndexOf($ShimMarker, [StringComparison]::Ordinal)
  if ($index -lt 0) { throw "The pinned core's SerialUSB.h no longer contains the line the application patches: $header" }
  $newline = if ($source.Contains("`r`n")) { "`r`n" } else { "`n" }
  $replacement = $ShimMarker + $newline + $ShimComment + $newline + $ShimMember
  $patched = $source.Substring(0, $index) + $replacement + $source.Substring($index + $ShimMarker.Length)
  [IO.File]::WriteAllBytes($header, $utf8.GetBytes($patched))
  return 'applied'
}

function Get-TreeSnapshot {
  param([Parameter(Mandatory = $true)][string]$Root)
  $rootPath = [IO.Path]::GetFullPath($Root).TrimEnd('/')
  $map = [System.Collections.Generic.Dictionary[string, string]]::new([StringComparer]::OrdinalIgnoreCase)
  if (-not (Test-Path -LiteralPath $rootPath)) { return $map }
  foreach ($file in [IO.Directory]::EnumerateFiles($rootPath, '*', [IO.SearchOption]::AllDirectories)) {
    $info = [IO.FileInfo]::new($file)
    $map[$file.Substring($rootPath.Length + 1)] = "$($info.Length)|$($info.LastWriteTimeUtc.Ticks)"
  }
  return $map
}

function Compare-TreeSnapshot {
  param([Parameter(Mandatory = $true)]$Before, [Parameter(Mandatory = $true)]$After)
  $added = [System.Collections.Generic.List[string]]::new()
  $changed = [System.Collections.Generic.List[string]]::new()
  $removed = [System.Collections.Generic.List[string]]::new()
  foreach ($key in $After.Keys) {
    if (-not $Before.ContainsKey($key)) { $added.Add($key) }
    elseif ($Before[$key] -cne $After[$key]) { $changed.Add($key) }
  }
  foreach ($key in $Before.Keys) { if (-not $After.ContainsKey($key)) { $removed.Add($key) } }
  $added.Sort([StringComparer]::Ordinal); $changed.Sort([StringComparer]::Ordinal); $removed.Sort([StringComparer]::Ordinal)
  return [pscustomobject]@{ Added = @($added); Changed = @($changed); Removed = @($removed) }
}

# Copies the files a runtime archive would hold, keeping their modes.
function Copy-RuntimeContent {
  param([Parameter(Mandatory = $true)][string]$From, [Parameter(Mandatory = $true)][string]$To)
  New-Item -ItemType Directory -Force -Path (Join-Path $To 'data') | Out-Null
  Assert-Tool '/bin/cp' @('-p', (Join-Path $From 'arduino-cli'), $To) 'Copying arduino-cli' | Out-Null
  foreach ($name in $DataRootFiles) {
    $source = Join-Path $From "data/$name"
    if (Test-Path -LiteralPath $source -PathType Leaf) {
      Assert-Tool '/bin/cp' @('-p', $source, (Join-Path $To 'data')) "Copying data/$name" | Out-Null
    }
  }
  Assert-Tool '/bin/cp' @('-Rp', (Join-Path $From 'data/packages'), (Join-Path $To 'data/packages')) 'Copying data/packages' | Out-Null
}

# A simulated macOS account, laid out like the application's folders:
#   <Base>/<account>/Library/Application Support/WVU-BMEG/rt          runtime
#   <Base>/<account>/Library/Application Support/WVU Bioinstrumentation Studio/firmware/logs/jobs/job_1
#   <Base>/<account>/tmp                                                TMPDIR
function New-ProofProfile {
  param([Parameter(Mandatory = $true)][string]$Base)
  New-EmptyDirectory $Base
  $userHome = Join-Path $Base $ProofAccountName
  $support = Join-Path $userHome 'Library/Application Support'
  $job = Join-Path $support 'WVU Bioinstrumentation Studio/firmware/logs/jobs/job_1'
  $proofProfile = [pscustomobject]@{
    Base = $Base
    Home = $userHome
    Temp = Join-Path $userHome 'tmp'
    RuntimeRoot = Join-Path $support 'WVU-BMEG/rt'
    SketchDir = Join-Path $job 'reference_unor4wifi'
    OutputDir = Join-Path $job 'compile'
  }
  foreach ($folder in @($proofProfile.Temp, $proofProfile.SketchDir)) { New-Item -ItemType Directory -Force -Path $folder | Out-Null }
  return $proofProfile
}

# Mach-O files start with one of these magic numbers (as read from disk).
$MachOMagics = @('cffaedfe', 'cefaedfe', 'feedfacf', 'feedface', 'cafebabe', 'cafebabf')
function Test-MachO {
  param([Parameter(Mandatory = $true)][string]$Path)
  $stream = [IO.File]::OpenRead($Path)
  try {
    $buffer = [byte[]]::new(4)
    if ($stream.Read($buffer, 0, 4) -ne 4) { return $false }
    return $MachOMagics -ccontains ([Convert]::ToHexString($buffer).ToLowerInvariant())
  } finally {
    $stream.Dispose()
  }
}

# Architectures and code signature of one Mach-O file.
function Get-MachOInfo {
  param([Parameter(Mandatory = $true)][string]$Path, [Parameter(Mandatory = $true)][string]$Relative)
  $archs = (Assert-Tool '/usr/bin/lipo' @('-archs', $Path) "lipo -archs $Relative") -split '\s+' | Where-Object { $_ }
  $verify = Invoke-Tool '/usr/bin/codesign' @('--verify', '--strict', $Path)
  $display = Invoke-Tool '/usr/bin/codesign' @('-dvv', $Path)
  $authority = [regex]::Match($display.Output, 'Authority=([^\r\n]+)')
  $team = [regex]::Match($display.Output, 'TeamIdentifier=(\S+)')
  $signature = if ($display.Output -match 'not signed at all') { 'unsigned' }
    elseif ($display.Output -match 'Signature=adhoc') { 'ad-hoc' }
    elseif ($authority.Success) { "$($authority.Groups[1].Value.Trim())$(if ($team.Success) { ", team $($team.Groups[1].Value)" })" }
    else { 'unknown' }
  $valid = $verify.ExitCode -eq 0
  return [pscustomobject]@{
    Path = $Relative
    Archs = @($archs)
    Signature = $signature
    Valid = $valid
    Text = "$($archs -join '+'); $signature$(if ($signature -ne 'unsigned') { if ($valid) { ' (valid)' } else { ' (INVALID)' } })"
  }
}

function Invoke-OfflineProof {
  param([Parameter(Mandatory = $true)][string]$Label, [Parameter(Mandatory = $true)]$ProofProfile)
  $root = $ProofProfile.RuntimeRoot
  $problems = [System.Collections.Generic.List[string]]::new()
  $cli = Join-Path $root 'arduino-cli'

  $shim = Add-NativeUsbShim $root
  Write-Host "SerialUSB.h shim: $shim"
  New-Item -ItemType Directory -Force -Path (Join-Path $root 'downloads'), (Join-Path $root 'sketchbook') | Out-Null
  $config = Join-Path $root 'arduino-cli.yaml'
  [IO.File]::WriteAllText($config, (Get-AppCliConfigText $root), [Text.UTF8Encoding]::new($false))

  $sketchFile = Join-Path $ProofProfile.SketchDir 'reference_unor4wifi.ino'
  [IO.File]::WriteAllBytes($sketchFile, [IO.File]::ReadAllBytes($ReferenceSketch))
  if ((Get-Sha256 $sketchFile) -cne $script:ReferenceSketchSha256) { throw 'The copied reference sketch differs from its source.' }

  $before = Get-TreeSnapshot $root
  $environment = @{
    HTTP_PROXY = $DeadProxy; HTTPS_PROXY = $DeadProxy; ALL_PROXY = $DeadProxy; NO_PROXY = $null
    ARDUINO_NETWORK_PROXY = $DeadProxy
    HOME = $ProofProfile.Home
    TMPDIR = $ProofProfile.Temp + '/'
  }
  $common = @{ Executable = $cli; ConfigFile = $config; Environment = $environment; WorkingDirectory = $ProofProfile.Temp }

  $version = Invoke-ArduinoCli @common -Label "$Label-version" -Arguments @('version') -AllowFailure
  if ($version.ExitCode -ne 0 -or $version.StdOut -notmatch "Version:\s*$([regex]::Escape($CliVersion))\b") {
    $problems.Add("arduino-cli version did not report $CliVersion.")
  }
  $coreList = Invoke-ArduinoCli @common -Label "$Label-core-list" -Arguments @('core', 'list', '--format', 'json') -AllowFailure -Quiet
  $installedCore = $null
  if ($coreList.ExitCode -eq 0) {
    $platform = @(($coreList.StdOut | ConvertFrom-Json).platforms) | Where-Object id -EQ "${CorePackager}:$CoreArchitecture" | Select-Object -First 1
    $installedCore = $platform.installed_version
  }
  Write-Host "  core list: ${CorePackager}:$CoreArchitecture installed_version=$installedCore"
  if ($installedCore -cne $CoreVersion) { $problems.Add("core list did not report ${CorePackager}:$CoreArchitecture $CoreVersion.") }

  $compile = Invoke-ArduinoCli @common -Label "$Label-compile" -AllowFailure -Arguments @(
    'compile', '--fqbn', $script:Fqbn,
    '--build-property', "build.defines=$($script:BuildDefines)",
    '--output-dir', $ProofProfile.OutputDir,
    $ProofProfile.SketchDir
  )
  $usage = [ordered]@{}
  $flash = [regex]::Match($compile.StdOut, 'Sketch uses (\d+) bytes \((\d+)%\) of program storage space\. Maximum is (\d+) bytes\.')
  $ram = [regex]::Match($compile.StdOut, 'Global variables use (\d+) bytes \((\d+)%\) of dynamic memory, leaving (\d+) bytes for local variables\. Maximum is (\d+) bytes\.')
  if ($flash.Success) { $usage.FlashBytes = [long]$flash.Groups[1].Value; $usage.FlashPercent = [int]$flash.Groups[2].Value; $usage.FlashMax = [long]$flash.Groups[3].Value }
  if ($ram.Success) { $usage.RamBytes = [long]$ram.Groups[1].Value; $usage.RamPercent = [int]$ram.Groups[2].Value; $usage.RamFree = [long]$ram.Groups[3].Value; $usage.RamMax = [long]$ram.Groups[4].Value }
  $binary = Join-Path $ProofProfile.OutputDir 'reference_unor4wifi.ino.bin'
  $binaryInfo = $null
  if ($compile.ExitCode -ne 0) { $problems.Add("compile failed with exit code $($compile.ExitCode).") }
  elseif (-not (Test-Path -LiteralPath $binary -PathType Leaf)) { $problems.Add("compile did not write $binary.") }
  else { $binaryInfo = [pscustomobject]@{ Bytes = (Get-Item -LiteralPath $binary).Length; Sha256 = Get-Sha256 $binary } }
  if (-not $flash.Success -or -not $ram.Success) { $problems.Add('compile output has no flash/RAM usage lines.') }

  $details = Invoke-ArduinoCli @common -Label "$Label-board-details" -Quiet -AllowFailure -Arguments @('board', 'details', '-b', $script:Fqbn, '--show-properties')
  $properties = @{}
  foreach ($line in ($details.StdOut -split "`r?`n")) {
    $separator = $line.IndexOf('=')
    if ($separator -gt 0) { $properties[$line.Substring(0, $separator)] = $line.Substring($separator + 1) }
  }
  $bossacPath = $properties['tools.bossac.path']
  $uploadTool = if ($properties.ContainsKey('upload.tool.default')) { $properties['upload.tool.default'] } else { $properties['upload.tool'] }
  $bossacOk = $false
  if ($details.ExitCode -ne 0) { $problems.Add("board details failed with exit code $($details.ExitCode).") }
  elseif ([string]::IsNullOrWhiteSpace($bossacPath)) { $problems.Add('board details has no tools.bossac.path.') }
  else {
    $bossacFull = [IO.Path]::GetFullPath($bossacPath)
    $bossacFile = Join-Path $bossacFull 'bossac'
    $bossacOk = (Test-PathInside $bossacFull $root) -and (Test-Path -LiteralPath $bossacFile -PathType Leaf) -and
      (([IO.File]::GetUnixFileMode($bossacFile) -band [IO.UnixFileMode]::UserExecute) -ne 0)
    if (-not $bossacOk) { $problems.Add("tools.bossac.path does not resolve to an executable bossac inside the runtime: $bossacPath") }
  }
  if ($uploadTool -cne 'bossac') { $problems.Add("upload tool is '$uploadTool', expected bossac.") }
  Write-Host "  tools.bossac.path=$bossacPath (executable bossac present: $bossacOk); upload tool: $uploadTool"

  $difference = Compare-TreeSnapshot -Before $before -After (Get-TreeSnapshot $root)
  foreach ($path in @($difference.Added) + @($difference.Changed) + @($difference.Removed)) {
    if ($path -like 'data/packages/*' -or $path -like 'downloads/*' -or $path -like 'data/*index.json*' -or $path -ceq 'arduino-cli') {
      $problems.Add("runtime file added, changed or removed during the offline proof: $path")
    }
  }
  $inventoryFile = Join-Path $root 'data/inventory.yaml'
  $inventoryKeys = @()
  if (Test-Path -LiteralPath $inventoryFile -PathType Leaf) {
    $section = ''
    $inventoryKeys = @(foreach ($line in Get-Content -LiteralPath $inventoryFile) {
        if ($line -match '^([A-Za-z_]+):\s*$') { $section = $Matches[1] }
        elseif ($line -match '^([A-Za-z_]+):') { $section = ''; $Matches[1] }
        elseif ($line -match '^\s+([A-Za-z_]+):' -and $section) { "$section.$($Matches[1])" }
      })
  }
  # Arduino CLI's macOS defaults, which the application must never write to.
  $outsideWrites = @(foreach ($folder in @('Library/Arduino15', 'Library/Caches/arduino', '.arduino15')) {
      if (Test-Path -LiteralPath (Join-Path $ProofProfile.Home $folder)) { "~/$folder" }
    })
  foreach ($folder in $outsideWrites) { $problems.Add("Arduino CLI wrote outside the runtime folder: $folder") }
  $buildCache = Join-Path $root 'build-cache'
  $buildCacheFolders = if (Test-Path -LiteralPath $buildCache) { @(Get-ChildItem -LiteralPath $buildCache -Directory | ForEach-Object Name) } else { @() }

  $warnings = @(@($compile, $details, $coreList, $version) | ForEach-Object { $_.StdErr } | Where-Object { $_ } | ForEach-Object { $_ -split "`n" } | Where-Object { $_.Trim() })
  $result = [pscustomobject]@{
    Label = $Label; RuntimeRoot = $root; Passed = ($problems.Count -eq 0); Problems = @($problems)
    VersionText = $version.StdOut.Trim(); InstalledCore = $installedCore; Usage = $usage; Binary = $binaryInfo
    CompileSeconds = $compile.Seconds; BossacPath = $bossacPath; UploadTool = $uploadTool
    Added = $difference.Added; Changed = $difference.Changed; Removed = $difference.Removed
    InventoryKeys = $inventoryKeys; BuildCacheFolders = $buildCacheFolders; OutsideWrites = $outsideWrites; Warnings = $warnings
  }
  if ($result.Passed) {
    Write-Host ("Offline proof '{0}' passed: flash {1} bytes ({2}%), RAM {3} bytes ({4}%)." -f $Label, $usage.FlashBytes, $usage.FlashPercent, $usage.RamBytes, $usage.RamPercent) -ForegroundColor Green
  } else {
    Write-Host "Offline proof '$Label' FAILED:" -ForegroundColor Red
    $problems | ForEach-Object { Write-Host "  - $_" -ForegroundColor Red }
  }
  return $result
}

# 32-bit external attributes with the Unix mode in the high 16 bits, as the
# signed integer ZipArchiveEntry.ExternalAttributes takes.
function ConvertTo-ExternalAttributes {
  param([Parameter(Mandatory = $true)][int]$Mode)
  return [BitConverter]::ToInt32([BitConverter]::GetBytes([uint32]$Mode -shl 16), 0)
}

# Ordinal-sorted entries, '/' separators, one timestamp, no wrapper folder,
# and a Unix mode on every entry: 0755 for files with any execute bit,
# 0644 for the others, 0755 for empty folders. .NET writes the Unix
# "version made by" field on macOS, so readers apply these modes.
function New-DeterministicZip {
  param([Parameter(Mandatory = $true)][string]$SourceRoot, [Parameter(Mandatory = $true)][string]$Destination)
  $root = [IO.Path]::GetFullPath($SourceRoot).TrimEnd('/')
  $sources = [System.Collections.Generic.Dictionary[string, string]]::new([StringComparer]::Ordinal)
  foreach ($item in Get-ChildItem -LiteralPath $root -Recurse -Force) {
    # Hard links (the compiler has several) are ordinary files; symbolic links
    # were replaced in step 4.
    if ($item.LinkType -eq 'SymbolicLink' -or $item.LinkTarget) { throw "Symbolic links are not allowed in the runtime: $($item.FullName)" }
    $relative = $item.FullName.Substring($root.Length + 1)
    if ($item.PSIsContainer) {
      if (@(Get-ChildItem -LiteralPath $item.FullName -Force).Count -eq 0) { $sources["$relative/"] = '' }
    } else {
      $sources[$relative] = $item.FullName
    }
  }
  $names = [System.Collections.Generic.List[string]]::new($sources.Keys)
  $names.Sort([StringComparer]::Ordinal)
  $executeBits = [IO.UnixFileMode]::UserExecute -bor [IO.UnixFileMode]::GroupExecute -bor [IO.UnixFileMode]::OtherExecute
  $stream = [IO.File]::Open($Destination, [IO.FileMode]::CreateNew, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
  try {
    $zip = [IO.Compression.ZipArchive]::new($stream, [IO.Compression.ZipArchiveMode]::Create, $false, [Text.UTF8Encoding]::new($false))
    try {
      foreach ($name in $names) {
        $entry = $zip.CreateEntry($name, [IO.Compression.CompressionLevel]::Optimal)
        $entry.LastWriteTime = $ZipTimestamp
        if ($name.EndsWith('/')) {
          $entry.ExternalAttributes = ConvertTo-ExternalAttributes $ModeFolder
        } else {
          $mode = if (([IO.File]::GetUnixFileMode($sources[$name]) -band $executeBits) -ne 0) { $ModeExecutable } else { $ModeRegular }
          $entry.ExternalAttributes = ConvertTo-ExternalAttributes $mode
          $reader = [IO.File]::OpenRead($sources[$name])
          try {
            $writer = $entry.Open()
            try { $reader.CopyTo($writer) } finally { $writer.Dispose() }
          } finally {
            $reader.Dispose()
          }
        }
      }
    } finally {
      $zip.Dispose()
    }
  } finally {
    $stream.Dispose()
  }
  return $names.Count
}

function Get-EntryMode {
  param([Parameter(Mandatory = $true)]$Entry)
  return ([uint32][BitConverter]::ToUInt32([BitConverter]::GetBytes([int]$Entry.ExternalAttributes), 0)) -shr 16
}

function Test-RuntimeArchive {
  param([Parameter(Mandatory = $true)][string]$Path, [Parameter(Mandatory = $true)][string[]]$RequiredEntries, [string[]]$ExecutableEntries)
  $problems = [System.Collections.Generic.List[string]]::new()
  $archive = [IO.Compression.ZipFile]::OpenRead($Path)
  try {
    $names = @($archive.Entries | ForEach-Object FullName)
    $sorted = [System.Collections.Generic.List[string]]::new([string[]]$names)
    $sorted.Sort([StringComparer]::Ordinal)
    if (($names -join "`n") -cne ($sorted -join "`n")) { $problems.Add('entries are not in ordinal order.') }
    $seen = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $modes = @{}
    foreach ($entry in $archive.Entries) {
      $name = $entry.FullName
      if (-not $seen.Add($name)) { $problems.Add("duplicate entry (ignoring case): $name") }
      if ($name.Contains('\') -or $name.StartsWith('/') -or $name.Contains(':') -or ($name -split '/') -contains '..') { $problems.Add("unsafe or non-'/' entry name: $name") }
      if ($entry.LastWriteTime.DateTime -ne $ZipTimestamp.DateTime) { $problems.Add("entry timestamp is not fixed: $name") }
      if ($name -ceq 'arduino-cli.yaml' -or $name -ceq 'data/inventory.yaml' -or $name -match '^(downloads|sketchbook|user|cache|build-cache)/' -or $name -match '(^|/)(arduino-cli\.yaml|inventory\.yaml)$') {
        $problems.Add("entry must not be shipped: $name")
      }
      if ($name -match '(^|/)(\.DS_Store|__MACOSX)(/|$)' -or $name -match '(^|/)\._') { $problems.Add("macOS metadata entry: $name") }
      $mode = Get-EntryMode $entry
      $modes[$name] = $mode
      $expected = if ($name.EndsWith('/')) { @($ModeFolder) } else { @($ModeExecutable, $ModeRegular) }
      if ($expected -notcontains $mode) { $problems.Add(("entry has no Unix mode or an unexpected one (0{0}): {1}" -f [Convert]::ToString([long]$mode, 8), $name)) }
    }
    foreach ($required in $RequiredEntries) { if ($names -cnotcontains $required) { $problems.Add("required entry missing: $required") } }
    foreach ($executable in $ExecutableEntries) {
      if ($modes.ContainsKey($executable) -and $modes[$executable] -ne $ModeExecutable) { $problems.Add("program is not executable in the archive: $executable") }
    }
    $topLevel = @($names | ForEach-Object { ($_ -split '/')[0] } | Sort-Object -Unique)
    if ($topLevel.Count -eq 1) { $problems.Add("archive has a single wrapper folder: $($topLevel[0])") }
  } finally {
    $archive.Dispose()
  }
  return @($problems)
}

function Get-ArchiveEntrySha256 {
  param([Parameter(Mandatory = $true)][string]$Path, [Parameter(Mandatory = $true)][string]$Entry)
  $archive = [IO.Compression.ZipFile]::OpenRead($Path)
  try {
    $item = $archive.GetEntry($Entry)
    if ($null -eq $item) { return $null }
    $stream = $item.Open()
    $sha = [Security.Cryptography.SHA256]::Create()
    try { return ([Convert]::ToHexString($sha.ComputeHash($stream))).ToLowerInvariant() } finally { $sha.Dispose(); $stream.Dispose() }
  } finally {
    $archive.Dispose()
  }
}

function Compare-ArchiveWithEntries {
  param([Parameter(Mandatory = $true)][string]$Path, [Parameter(Mandatory = $true)]$Entries)
  $problems = [System.Collections.Generic.List[string]]::new()
  $archive = [IO.Compression.ZipFile]::OpenRead($Path)
  try {
    $names = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($entry in $archive.Entries) { [void]$names.Add($entry.FullName) }
    foreach ($required in @($Entries.required_entries)) { if (-not $names.Contains($required)) { $problems.Add("required entry missing: $required") } }
    $expectedFolders = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($tool in @($Entries.tools)) { [void]$expectedFolders.Add("data/packages/$($tool.package)/tools/$($tool.name)/$($tool.version)/") }
    foreach ($platform in @($Entries.platforms)) { [void]$expectedFolders.Add("data/packages/$($platform.package)/hardware/$($platform.architecture)/$($platform.version)/") }
    $actualFolders = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($name in $names) {
      $match = [regex]::Match($name, '^data/packages/[^/]+/(tools|hardware)/[^/]+/[^/]+/')
      if ($match.Success) { [void]$actualFolders.Add($match.Value) }
    }
    foreach ($folder in $actualFolders) { if (-not $expectedFolders.Contains($folder)) { $problems.Add("tool or platform folder not in the entries file: $folder") } }
    foreach ($folder in $expectedFolders) { if (-not $actualFolders.Contains($folder)) { $problems.Add("tool or platform folder missing: $folder") } }
    foreach ($prefix in @($Entries.forbidden_prefixes)) {
      foreach ($name in $names) { if ($name.StartsWith($prefix, [StringComparison]::Ordinal)) { $problems.Add("forbidden entry: $name"); break } }
    }
  } finally {
    $archive.Dispose()
  }
  foreach ($license in @($Entries.license_entries)) {
    $actual = Get-ArchiveEntrySha256 -Path $Path -Entry $license.path
    if ($null -eq $actual) { $problems.Add("license file missing: $($license.path)") }
    elseif ($actual -cne $license.sha256) { $problems.Add("license file $($license.path) has SHA-256 $actual, the entries file pins $($license.sha256)") }
  }
  return @($problems)
}

# --- Parameters and safety checks -------------------------------------------------

$scriptWatch = [Diagnostics.Stopwatch]::StartNew()
$previousOutputEncoding = [Console]::OutputEncoding
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
try {

$hostArch = (Assert-Tool '/usr/bin/uname' @('-m') 'uname -m')
$hostMacOS = (Assert-Tool '/usr/bin/sw_vers' @('-productVersion') 'sw_vers')
if ($hostArch -eq 'arm64') {
  $rosetta = Invoke-Tool '/usr/bin/arch' @('-x86_64', '/usr/bin/true')
  if ($rosetta.ExitCode -ne 0) { throw 'This Mac has Apple Silicon and no Rosetta 2, which the x86_64 Arduino tools need. Run: softwareupdate --install-rosetta --agree-to-license' }
}

if ([string]::IsNullOrWhiteSpace($ProjectRoot)) { $ProjectRoot = Join-Path $PSScriptRoot '..' }
$ProjectRoot = (Resolve-Path -LiteralPath (Resolve-FullPath $ProjectRoot)).Path.TrimEnd('/')
if ([string]::IsNullOrWhiteSpace($ReferenceSketch)) { $ReferenceSketch = Join-Path $ProjectRoot 'firmware/reference_unor4wifi/reference_unor4wifi.ino' }
$ReferenceSketch = (Resolve-Path -LiteralPath (Resolve-FullPath $ReferenceSketch)).Path
$script:ReferenceSketchSha256 = Get-Sha256 $ReferenceSketch

$WorkRoot = Resolve-FullPath $WorkRoot
if ($WorkRoot -eq '' -or $WorkRoot -eq $HOME) { throw "-WorkRoot must be its own folder, not $WorkRoot." }
$library = Join-Path $HOME 'Library'
foreach ($protected in @($ProjectRoot, (Join-Path $library 'Application Support/WVU-BMEG'), (Join-Path $library 'Application Support/WVU Bioinstrumentation Studio'),
    (Join-Path $library 'Arduino15'), (Join-Path $library 'Caches/arduino'), '/Applications', '/System', '/usr')) {
  if ((Test-PathInside $WorkRoot $protected) -or (Test-PathInside $protected $WorkRoot)) {
    throw "-WorkRoot $WorkRoot overlaps $protected. Use a separate folder such as ~/wvu-rtbuild-macos."
  }
}

if ([string]::IsNullOrWhiteSpace($OutputZip)) { $OutputZip = Join-Path $WorkRoot 'output/arduino-runtime-macos.zip' }
$OutputZip = Resolve-FullPath $OutputZip
$outputFolder = Split-Path -Parent $OutputZip
if ($DownloadCache) {
  $DownloadCache = Resolve-FullPath $DownloadCache
  if ((Test-PathInside $DownloadCache $WorkRoot) -or (Test-PathInside $WorkRoot $DownloadCache)) { throw "-DownloadCache $DownloadCache must be outside -WorkRoot $WorkRoot." }
}
if ((Test-PathInside $OutputZip $WorkRoot) -and -not (Test-PathInside $OutputZip (Join-Path $WorkRoot 'output'))) { throw '-OutputZip inside -WorkRoot must be under <WorkRoot>/output.' }
if (Test-PathInside $OutputZip $ProjectRoot) { throw '-OutputZip must be outside the repository. Copy the reviewed archive into src-tauri/resources yourself.' }
$checksumPath = "$OutputZip.sha256"
$inventoryPath = Join-Path $outputFolder "arduino-runtime-macos-$BundleRevision.inventory.txt"

$markerPath = Join-Path $WorkRoot $WorkRootMarker
if ((Test-Path -LiteralPath $WorkRoot) -and @(Get-ChildItem -LiteralPath $WorkRoot -Force).Count -gt 0) {
  if (-not $Force) { throw "-WorkRoot $WorkRoot is not empty. Rerun with -Force to delete its contents and build again." }
  if (-not (Test-Path -LiteralPath $markerPath -PathType Leaf)) {
    throw "-WorkRoot $WorkRoot is not empty and has no $WorkRootMarker file, so this script did not create it. -Force deletes only its own work folders; choose an empty or new folder."
  }
  Write-Host "Deleting the contents of $WorkRoot (-Force)."
  Get-ChildItem -LiteralPath $WorkRoot -Force | Where-Object Name -NE $WorkRootMarker | Remove-Item -Recurse -Force
}
foreach ($existing in @($OutputZip, $checksumPath, $inventoryPath)) {
  if (Test-Path -LiteralPath $existing) {
    if (-not $Force) { throw "$existing exists. Rerun with -Force to replace it." }
    Remove-Item -LiteralPath $existing -Force
  }
}
New-Item -ItemType Directory -Force -Path $WorkRoot, $outputFolder | Out-Null
[IO.File]::WriteAllText($markerPath, "Work folder of scripts/build_arduino_runtime_macos.ps1 (WVU Bioinstrumentation Studio). Safe to delete.`n", [Text.UTF8Encoding]::new($false))

$entriesPath = Join-Path $ProjectRoot 'release/arduino-runtime-entries-macos.json'
$script:Entries = $null
if (Test-Path -LiteralPath $entriesPath -PathType Leaf) { $script:Entries = Get-Content -LiteralPath $entriesPath -Raw | ConvertFrom-Json }

$cliSourcePath = Join-Path $ProjectRoot 'src-tauri/src/arduino_cli.rs'
$runtimeSourcePath = Join-Path $ProjectRoot 'src-tauri/src/arduino_runtime.rs'
foreach ($required in @($cliSourcePath, $runtimeSourcePath)) { if (-not (Test-Path -LiteralPath $required -PathType Leaf)) { throw "Application source not found: $required. Pass -ProjectRoot." } }
$cliSource = [IO.File]::ReadAllText($cliSourcePath)
$script:BuildDefines = [regex]::Match($cliSource, 'pub const NATIVE_USB_REFERENCE_BUILD_DEFINES:\s*&str\s*=\s*"([^"]+)"').Groups[1].Value
$script:Fqbn = [regex]::Match($cliSource, 'pub const UNO_R4_WIFI_FQBN:\s*&str\s*=\s*"([^"]+)"').Groups[1].Value
if (-not $script:BuildDefines -or -not $script:Fqbn) { throw "Could not read UNO_R4_WIFI_FQBN and NATIVE_USB_REFERENCE_BUILD_DEFINES from $cliSourcePath." }
$runtimeSource = [IO.File]::ReadAllText($runtimeSourcePath)
foreach ($fragment in @($ShimMarker, $ShimSignature, $ShimComment.Trim(), 'enable_notification: false', 'skip_board_detection_calls: true', 'build_cache:\n  path: {}\n', 'join("build-cache")', "`"$RuntimePlatform`"")) {
  if (-not $runtimeSource.Contains($fragment)) { throw "src-tauri/src/arduino_runtime.rs no longer contains '$fragment'. Update this script's shim, arduino-cli.yaml text and platform to match the application." }
}

$paths = [ordered]@{
  Downloads = Join-Path $WorkRoot 'dl'
  CliExtract = Join-Path $WorkRoot 'cli'
  Stage = Join-Path $WorkRoot 'stage'
  Config = Join-Path $WorkRoot 'config/build-config.yaml'
  ArduinoDownloads = if ($DownloadCache) { $DownloadCache } else { Join-Path $WorkRoot 'arduino-downloads' }
  User = Join-Path $WorkRoot 'user'
  BuildCache = Join-Path $WorkRoot 'build-cache'
  Home = Join-Path $WorkRoot 'home'
  Temp = Join-Path $WorkRoot 'tmp'
  RemovedTools = Join-Path $WorkRoot 'removed-tools'
  Logs = Join-Path $WorkRoot 'logs'
}
foreach ($folder in @($paths.Downloads, $paths.CliExtract, $paths.Stage, (Split-Path -Parent $paths.Config), $paths.ArduinoDownloads, $paths.User, $paths.BuildCache, $paths.Home, $paths.Temp, $paths.Logs)) {
  New-Item -ItemType Directory -Force -Path $folder | Out-Null
}
$script:LogRoot = $paths.Logs

Write-Host 'WVU Bioinstrumentation Studio - Arduino runtime build for macOS'
Write-Host "  Arduino CLI $CliVersion ($RuntimePlatform), ${CorePackager}:$CoreArchitecture@$CoreVersion, bundle revision $BundleRevision"
Write-Host "  Host: macOS $hostMacOS on $hostArch"
Write-Host "  Work root: $WorkRoot"
Write-Host "  Output: $OutputZip"
Write-Host "  Reference sketch: $ReferenceSketch (SHA-256 $($script:ReferenceSketchSha256))"
Write-Host "  Compile: --fqbn $($script:Fqbn) --build-property `"build.defines=$($script:BuildDefines)`""

# --- 1. Arduino CLI --------------------------------------------------------------

Write-Step "1. Download and verify Arduino CLI $CliVersion for macOS x86_64"
$checksumsFile = Save-Download -Url $CliChecksumsUrl -Folder (Join-Path $paths.Downloads 'cli-checksums') -FileName "$CliVersion-checksums.txt"
$publishedLine = @(Get-Content -LiteralPath $checksumsFile | Where-Object { $_ -match "^([0-9a-fA-F]{64})\s+\*?$([regex]::Escape($CliArchiveName))$" })
if ($publishedLine.Count -ne 1) { throw "$CliVersion-checksums.txt does not list $CliArchiveName exactly once." }
$publishedSha256 = ($publishedLine[0] -split '\s+')[0].ToLowerInvariant()
if ($publishedSha256 -cne $CliArchiveSha256) { throw "The published checksum $publishedSha256 for $CliArchiveName differs from the pinned $CliArchiveSha256." }
Write-Host "Published checksum matches the pinned value: $publishedSha256"
$cliArchive = Save-Download -Url $CliArchiveUrl -Folder (Join-Path $paths.Downloads 'cli') -FileName $CliArchiveName
Assert-Sha256 -Path $cliArchive -Expected $CliArchiveSha256 -Description $CliArchiveName

$cliEntries = @((Assert-Tool '/usr/bin/tar' @('-tzf', $cliArchive) "Listing $CliArchiveName") -split "`n" | Where-Object { $_ })
Write-Host "Archive entries: $($cliEntries -join ', ')"
foreach ($required in @('arduino-cli', 'LICENSE.txt')) { if ($cliEntries -cnotcontains $required) { throw "$CliArchiveName has no $required at its root." } }
Assert-Tool '/usr/bin/tar' @('-xzf', $cliArchive, '-C', $paths.CliExtract, 'arduino-cli', 'LICENSE.txt') "Extracting $CliArchiveName" | Out-Null
$extractedCli = Join-Path $paths.CliExtract 'arduino-cli'
$cliLicense = Join-Path $paths.CliExtract 'LICENSE.txt'
$cli = Join-Path $paths.Stage 'arduino-cli'
Assert-Tool '/bin/cp' @('-p', $extractedCli, $cli) 'Copying arduino-cli' | Out-Null
Copy-Item -LiteralPath $cliLicense -Destination (Join-Path $paths.Stage 'arduino-cli-LICENSE.txt')
$cliExeSha256 = Get-Sha256 $cli
if ($cliExeSha256 -cne (Get-Sha256 $extractedCli)) { throw 'The staged arduino-cli differs from the verified archive.' }
$cliInfo = Get-MachOInfo -Path $cli -Relative 'arduino-cli'
if ($cliInfo.Archs -notcontains 'x86_64') { throw "arduino-cli has no x86_64 code ($($cliInfo.Text))." }
Write-Host "arduino-cli SHA-256 $cliExeSha256; $($cliInfo.Text)"

# --- 2. Build-only configuration ---------------------------------------------------

Write-Step '2. Write the build-only Arduino CLI configuration'
$buildConfig = "directories:`n  data: $(ConvertTo-YamlPath (Join-Path $paths.Stage 'data'))`n  downloads: $(ConvertTo-YamlPath $paths.ArduinoDownloads)`n  user: $(ConvertTo-YamlPath $paths.User)`n" +
  "build_cache:`n  path: $(ConvertTo-YamlPath $paths.BuildCache)`nupdater:`n  enable_notification: false`nnetwork:`n  cloud_api:`n    skip_board_detection_calls: true`n"
[IO.File]::WriteAllText($paths.Config, $buildConfig, [Text.UTF8Encoding]::new($false))
Write-Host $buildConfig
$build = @{
  Executable = $cli
  ConfigFile = $paths.Config
  Environment = @{ HOME = $paths.Home; TMPDIR = $paths.Temp + '/' }
  WorkingDirectory = $paths.Temp
}
$versionJson = (Invoke-ArduinoCli @build -Label 'version' -Arguments @('version', '--format', 'json')).StdOut | ConvertFrom-Json
if ($versionJson.VersionString -cne $CliVersion) { throw "arduino-cli reports version $($versionJson.VersionString), expected $CliVersion." }
$cliBuildDate = if ($versionJson.Date -is [DateTime]) { $versionJson.Date.ToUniversalTime().ToString("yyyy-MM-dd'T'HH:mm:ss'Z'") } else { [string]$versionJson.Date }

# --- 3. Core and indexes -----------------------------------------------------------

Write-Step "3. Install ${CorePackager}:$CoreArchitecture@$CoreVersion and the indexes"
Invoke-ArduinoCli @build -Label 'core-update-index' -Arguments @('core', 'update-index') | Out-Null
Invoke-ArduinoCli @build -Label 'core-install' -Arguments @('core', 'install', "${CorePackager}:$CoreArchitecture@$CoreVersion", '--skip-post-install') | Out-Null
Invoke-ArduinoCli @build -Label 'lib-update-index' -Arguments @('lib', 'update-index') | Out-Null
$coreListJson = (Invoke-ArduinoCli @build -Label 'core-list' -Quiet -Arguments @('core', 'list', '--format', 'json')).StdOut | ConvertFrom-Json
$corePlatform = @($coreListJson.platforms) | Where-Object id -EQ "${CorePackager}:$CoreArchitecture" | Select-Object -First 1
if ($corePlatform.installed_version -cne $CoreVersion) { throw "core list reports ${CorePackager}:$CoreArchitecture $($corePlatform.installed_version), expected $CoreVersion." }
Write-Host "core list: $($corePlatform.id) installed_version=$($corePlatform.installed_version) (latest_version=$($corePlatform.latest_version))"
foreach ($folder in @('Library/Arduino15', 'Library/Caches/arduino', '.arduino15')) {
  if (Test-Path -LiteralPath (Join-Path $paths.Home $folder)) { throw "Arduino CLI wrote to ~/$folder of the build's home folder despite its configuration." }
}

$stageData = Join-Path $paths.Stage 'data'
function Get-InstalledTools {
  param([Parameter(Mandatory = $true)][string]$DataRoot)
  $packagesRoot = Join-Path $DataRoot 'packages'
  foreach ($package in Get-ChildItem -LiteralPath $packagesRoot -Directory | Sort-Object Name) {
    $toolsRoot = Join-Path $package.FullName 'tools'
    if (-not (Test-Path -LiteralPath $toolsRoot)) { continue }
    foreach ($tool in Get-ChildItem -LiteralPath $toolsRoot -Directory | Sort-Object Name) {
      foreach ($release in Get-ChildItem -LiteralPath $tool.FullName -Directory | Sort-Object Name) {
        $files = @(Get-ChildItem -LiteralPath $release.FullName -Recurse -File -Force)
        [pscustomobject]@{
          Package = $package.Name; Name = $tool.Name; Version = $release.Name; Files = $files.Count
          Bytes = ($files | Measure-Object -Property Length -Sum).Sum
          Path = "data/packages/$($package.Name)/tools/$($tool.Name)/$($release.Name)"
        }
      }
    }
  }
}
$installedTools = @(Get-InstalledTools $stageData)
Write-Host 'Installed tools:'
$installedTools | ForEach-Object { Write-Host ("  {0}:{1} {2} ({3} files, {4:N0} bytes)" -f $_.Package, $_.Name, $_.Version, $_.Files, $_.Bytes) }
$toolDrift = [System.Collections.Generic.List[string]]::new()
foreach ($pin in $PinnedTools) {
  $versions = @($installedTools | Where-Object { $_.Package -ceq $pin.Package -and $_.Name -ceq $pin.Name } | ForEach-Object Version)
  if ($versions.Count -ne 1 -or $versions[0] -cne $pin.Version) {
    $toolDrift.Add("$($pin.Package):$($pin.Name) is pinned to $($pin.Version), but Arduino CLI installed $(if ($versions.Count) { $versions -join ', ' } else { 'nothing' }).")
  }
}
foreach ($tool in $installedTools) {
  if (-not @($PinnedTools | Where-Object { $_.Package -ceq $tool.Package -and $_.Name -ceq $tool.Name })) { $toolDrift.Add("Arduino CLI installed $($tool.Package):$($tool.Name) $($tool.Version), which this script does not pin.") }
}
if ($toolDrift.Count -gt 0) {
  throw ("The installed tools differ from the reviewed versions:`n - $($toolDrift -join "`n - ")`n" +
    'A different version needs a license and source review before $PinnedTools in this script is updated.')
}
Write-Host "Installed tools match the $($PinnedTools.Count) pinned versions."
$upstreamHeader = Get-SerialUsbHeaderPath $paths.Stage
$markerCount = ([regex]::Matches([IO.File]::ReadAllText($upstreamHeader), [regex]::Escape($ShimMarker))).Count
if ($markerCount -lt 1) { throw "The staged SerialUSB.h has no line for the application's shim: $upstreamHeader" }
Write-Host "Upstream SerialUSB.h contains the shim marker $markerCount time(s); the archive keeps it unpatched."

# --- 4. Symbolic links ---------------------------------------------------------------

Write-Step '4. Replace symbolic links with copies of their targets'
$replacedLinks = [System.Collections.Generic.List[string]]::new()
foreach ($link in @(Get-ChildItem -LiteralPath $paths.Stage -Recurse -Force | Where-Object { $_.LinkType -eq 'SymbolicLink' } | Sort-Object FullName)) {
  $relative = $link.FullName.Substring($paths.Stage.Length + 1)
  $target = $link.ResolveLinkTarget($true)
  if ($null -eq $target -or -not $target.Exists -or $target -is [IO.DirectoryInfo]) { throw "Symbolic link $relative does not point to an existing file." }
  if (-not (Test-PathInside $target.FullName (Split-Path -Parent $link.FullName))) {
    if (-not (Test-PathInside $target.FullName $stageData)) { throw "Symbolic link $relative points outside the runtime: $($target.FullName)" }
  }
  $targetRelative = $target.FullName.Substring($paths.Stage.Length + 1)
  Remove-Item -LiteralPath $link.FullName -Force
  Assert-Tool '/bin/cp' @('-p', $target.FullName, $link.FullName) "Copying $targetRelative to $relative" | Out-Null
  $replacedLinks.Add("$relative -> $targetRelative")
  Write-Host "  $relative -> $targetRelative (now a copy)"
}
if ($replacedLinks.Count -eq 0) { Write-Host '  (no links)' }

# --- 5. Mach-O architectures and signatures ------------------------------------------

Write-Step '5. Check the architectures and signatures of every program and library'
function Get-MachOInventory {
  param([Parameter(Mandatory = $true)][string]$Root)
  foreach ($file in @(Get-ChildItem -LiteralPath $Root -Recurse -File -Force | Sort-Object FullName)) {
    if (Test-MachO $file.FullName) { Get-MachOInfo -Path $file.FullName -Relative $file.FullName.Substring($Root.Length + 1) }
  }
}
$machO = @(Get-MachOInventory $paths.Stage)
$machOProblems = [System.Collections.Generic.List[string]]::new()
foreach ($item in $machO) {
  if ($item.Archs -notcontains 'x86_64') { $machOProblems.Add("$($item.Path) has no x86_64 code ($($item.Text)); Intel Macs could not run it.") }
  if (($item.Archs -contains 'arm64' -or $item.Archs -contains 'arm64e') -and -not $item.Valid) { $machOProblems.Add("$($item.Path) has arm64 code without a valid signature ($($item.Text)).") }
  if ($item.Signature -ne 'unsigned' -and -not $item.Valid) { $machOProblems.Add("$($item.Path) has an invalid signature ($($item.Text)).") }
}
$machO | ForEach-Object { Write-Host "  $($_.Path): $($_.Text)" }
if ($machOProblems.Count -gt 0) { throw "Mach-O checks failed:`n - $($machOProblems -join "`n - ")" }
Write-Host "$($machO.Count) Mach-O files: all contain x86_64 code; no unsigned arm64 code."

# --- 6. Offline proof with every tool ---------------------------------------------

Write-Step '6. Offline proof: staged runtime with every installed tool'
$proof1Profile = New-ProofProfile (Join-Path $WorkRoot 'p1')
Copy-RuntimeContent -From $paths.Stage -To $proof1Profile.RuntimeRoot
$proof1 = Invoke-OfflineProof -Label 'p1-all-tools' -ProofProfile $proof1Profile
if (-not $proof1.Passed) { throw "The offline proof failed with every tool installed: $($proof1.Problems -join ' ')" }

# --- 7. Remove tools the UNO R4 WiFi never uses -------------------------------------

$removedTools = @()
$keptUnusedTools = @()
$proof2 = $null
if (-not $KeepUnusedTools) {
  Write-Step "7. Remove unused tools ($($UnusedTools -join ', ')) and repeat the offline proof"
  New-Item -ItemType Directory -Force -Path $paths.RemovedTools | Out-Null
  foreach ($name in $UnusedTools) {
    $toolFolder = Join-Path $stageData "packages/arduino/tools/$name"
    if (-not (Test-Path -LiteralPath $toolFolder)) { Write-Host "arduino:$name is not installed."; continue }
    foreach ($release in @($installedTools | Where-Object { $_.Package -eq 'arduino' -and $_.Name -eq $name })) { $removedTools += $release }
    Move-Item -LiteralPath $toolFolder -Destination (Join-Path $paths.RemovedTools $name)
    Write-Host "Removed data/packages/arduino/tools/$name"
  }
  $proof2Profile = New-ProofProfile (Join-Path $WorkRoot 'p2')
  Copy-RuntimeContent -From $paths.Stage -To $proof2Profile.RuntimeRoot
  $proof2 = Invoke-OfflineProof -Label 'p2-without-unused-tools' -ProofProfile $proof2Profile
  if (-not $proof2.Passed) {
    Write-Warning "The offline proof failed without $($UnusedTools -join ', '); putting them back."
    foreach ($name in $UnusedTools) {
      $moved = Join-Path $paths.RemovedTools $name
      if (Test-Path -LiteralPath $moved) { Move-Item -LiteralPath $moved -Destination (Join-Path $stageData "packages/arduino/tools/$name") }
    }
    $keptUnusedTools = $removedTools
    $removedTools = @()
  }
} else {
  Write-Step '7. Keep every installed tool (-KeepUnusedTools)'
  $keptUnusedTools = @($installedTools | Where-Object { $_.Package -eq 'arduino' -and $UnusedTools -contains $_.Name })
}

# --- 8. Strip and add the archive's own files --------------------------------------

Write-Step '8. Strip build-only files and add the manifest and license texts'
$strippedItems = [System.Collections.Generic.List[string]]::new()
foreach ($item in Get-ChildItem -LiteralPath $paths.Stage -Force) {
  if (@('arduino-cli', 'arduino-cli-LICENSE.txt', 'data') -cnotcontains $item.Name) { $strippedItems.Add($item.Name); Remove-Item -LiteralPath $item.FullName -Recurse -Force }
}
foreach ($item in Get-ChildItem -LiteralPath $stageData -Force) {
  if ($item.Name -cne 'packages' -and $DataRootFiles -cnotcontains $item.Name) { $strippedItems.Add("data/$($item.Name)"); Remove-Item -LiteralPath $item.FullName -Recurse -Force }
}
foreach ($leftover in @(Get-ChildItem -LiteralPath (Join-Path $stageData 'packages') -Recurse -File -Force | Where-Object { $_.Name -in @('arduino-cli.yaml', 'inventory.yaml', '.DS_Store') })) {
  $strippedItems.Add($leftover.FullName.Substring($paths.Stage.Length + 1))
  Remove-Item -LiteralPath $leftover.FullName -Force
}
Write-Host "Removed from the staged runtime: $(if ($strippedItems.Count) { $strippedItems -join ', ' } else { '(nothing)' })"
$logFiles = @(Get-ChildItem -LiteralPath $stageData -Recurse -File -Force -Filter '*.log')
if ($logFiles.Count -gt 0) { Write-Warning "Upstream *.log files kept for review: $($logFiles.FullName -join ', ')" }

$manifestText = "{`n  `"runtime_schema`": 1,`n  `"arduino_cli`": `"$CliVersion`",`n  `"renesas_uno_core`": `"$CoreVersion`",`n  `"bundle_revision`": $BundleRevision,`n  `"platform`": `"$RuntimePlatform`"`n}`n"
[IO.File]::WriteAllText((Join-Path $paths.Stage 'runtime-manifest.json'), $manifestText, [Text.UTF8Encoding]::new($false))
foreach ($license in $LicenseTexts) {
  $downloaded = Save-Download -Url $license.Url -Folder (Join-Path $paths.Downloads ([IO.Path]::GetFileNameWithoutExtension($license.Name))) -FileName $license.Name
  Assert-Sha256 -Path $downloaded -Expected $license.Sha256 -Description $license.Name
  $text = [IO.File]::ReadAllText($downloaded)
  if (-not $text.Contains($license.Heading) -or -not $text.Contains($license.Version)) { throw "$($license.Name) is not the expected license text." }
  Copy-Item -LiteralPath $downloaded -Destination (Join-Path $paths.Stage $license.Name)
}
# Text files never need an execute bit; programs keep theirs.
foreach ($name in @('runtime-manifest.json', 'arduino-cli-LICENSE.txt', 'GPL-2.0.txt', 'LGPL-2.1.txt')) {
  [IO.File]::SetUnixFileMode((Join-Path $paths.Stage $name), [IO.UnixFileMode]'UserRead, UserWrite, GroupRead, OtherRead')
}
Write-Host $manifestText

# --- 9. Deterministic ZIP ----------------------------------------------------------

Write-Step '9. Write the deterministic ZIP, its checksum and the inventory'
$stageFiles = @(Get-ChildItem -LiteralPath $paths.Stage -Recurse -File -Force)
$stageBytes = ($stageFiles | Measure-Object -Property Length -Sum).Sum
$longestEntry = $stageFiles | ForEach-Object { $_.FullName.Substring($paths.Stage.Length + 1) } | Sort-Object Length -Descending | Select-Object -First 1
$machOFinal = @(Get-MachOInventory $paths.Stage)
$entryCount = New-DeterministicZip -SourceRoot $paths.Stage -Destination $OutputZip
$zipSha256 = Get-Sha256 $OutputZip
$zipBytes = (Get-Item -LiteralPath $OutputZip).Length
[IO.File]::WriteAllText($checksumPath, "$zipSha256  $(Split-Path -Leaf $OutputZip)`n", [Text.UTF8Encoding]::new($false))
Write-Host "ZIP: $OutputZip"
Write-Host "  $entryCount entries ($($stageFiles.Count) files, $('{0:N0}' -f $stageBytes) bytes uncompressed), $('{0:N0}' -f $zipBytes) bytes"
Write-Host "  SHA-256 $zipSha256"
$determinism = 'not checked'
if ($CheckDeterminism) {
  $secondFolder = Join-Path $WorkRoot 'determinism'
  New-EmptyDirectory $secondFolder
  $second = Join-Path $secondFolder 'arduino-runtime-macos.zip'
  New-DeterministicZip -SourceRoot $paths.Stage -Destination $second | Out-Null
  $secondSha256 = Get-Sha256 $second
  if ($secondSha256 -cne $zipSha256) { throw "A second ZIP from the same folder has SHA-256 $secondSha256, not $zipSha256." }
  Remove-Item -LiteralPath $secondFolder -Recurse -Force
  $determinism = "a second ZIP from the same folder had the same SHA-256 (PowerShell $($PSVersionTable.PSVersion), .NET $([Environment]::Version))"
  Write-Host "Determinism: $determinism"
}

# --- 10. Verify the finished archive -------------------------------------------------

Write-Step '10. Verify the finished archive offline'
$requiredEntries = @(
  'runtime-manifest.json', 'arduino-cli', 'arduino-cli-LICENSE.txt', 'GPL-2.0.txt', 'LGPL-2.1.txt',
  'data/package_index.json', 'data/library_index.json',
  "data/packages/$CorePackager/hardware/$CoreArchitecture/$CoreVersion/platform.txt",
  "data/packages/$CorePackager/hardware/$CoreArchitecture/$CoreVersion/boards.txt",
  "data/packages/$CorePackager/hardware/$CoreArchitecture/$CoreVersion/LICENSE",
  "data/packages/$CorePackager/hardware/$CoreArchitecture/$CoreVersion/cores/arduino/usb/SerialUSB.h",
  "data/packages/arduino/tools/arm-none-eabi-gcc/$GccVersion/bin/arm-none-eabi-g++",
  "data/packages/arduino/tools/arm-none-eabi-gcc/$GccVersion/share/doc/gcc-arm-none-eabi/license.txt",
  "data/packages/arduino/tools/bossac/$BossacVersion/bossac"
)
foreach ($pin in @($PinnedTools | Where-Object Package -CEQ 'builtin')) { $requiredEntries += "data/packages/builtin/tools/$($pin.Name)/$($pin.Version)/$($pin.Name)" }
$executableEntries = @($machOFinal | ForEach-Object Path)
$archiveProblems = @(Test-RuntimeArchive -Path $OutputZip -RequiredEntries $requiredEntries -ExecutableEntries $executableEntries)
if ($archiveProblems.Count -gt 0) { throw "The archive failed its format checks:`n - $($archiveProblems -join "`n - ")" }
Write-Host 'Archive format checks passed: ordinal order, / separators, fixed timestamps, Unix modes (every Mach-O file 0755), no wrapper folder, no per-machine or Finder files, required entries present.'

$verifyProfile = New-ProofProfile (Join-Path $WorkRoot 'v')
New-Item -ItemType Directory -Force -Path $verifyProfile.RuntimeRoot | Out-Null
# unzip applies the archive's Unix modes, as the application's extractor does
# (src-tauri/examples/runtime_smoke.rs runs the application's own code).
Assert-Tool '/usr/bin/unzip' @('-q', $OutputZip, '-d', $verifyProfile.RuntimeRoot) 'Extracting the archive' | Out-Null
$extractedManifest = Get-Content -LiteralPath (Join-Path $verifyProfile.RuntimeRoot 'runtime-manifest.json') -Raw | ConvertFrom-Json
if ($extractedManifest.runtime_schema -ne 1 -or $extractedManifest.arduino_cli -cne $CliVersion -or $extractedManifest.renesas_uno_core -cne $CoreVersion -or
    $extractedManifest.bundle_revision -ne $BundleRevision -or $extractedManifest.platform -cne $RuntimePlatform) {
  throw 'The extracted runtime-manifest.json does not hold the expected values.'
}
if ([IO.File]::ReadAllText((Get-SerialUsbHeaderPath $verifyProfile.RuntimeRoot)).Contains($ShimSignature)) { throw 'The archive holds a patched SerialUSB.h; it must ship the upstream file.' }
$proof3 = Invoke-OfflineProof -Label 'p3-final-archive' -ProofProfile $verifyProfile
if (-not $proof3.Passed) { throw "The offline proof failed for the finished archive: $($proof3.Problems -join ' ')" }

$expectationLines = [System.Collections.Generic.List[string]]::new()
if ($null -eq $script:Entries) {
  $expectationLines.Add("  $entriesPath not found; not checked.")
} else {
  $entryProblems = @(Compare-ArchiveWithEntries -Path $OutputZip -Entries $script:Entries)
  if ([string]$script:Entries.platform -cne $RuntimePlatform) { $entryProblems += "the entries file describes platform '$($script:Entries.platform)', not $RuntimePlatform" }
  $sameRevision = [int]$script:Entries.bundle_revision -eq $BundleRevision -and
    [string]$script:Entries.arduino_cli -ceq $CliVersion -and [string]$script:Entries.renesas_uno_core -ceq $CoreVersion
  if ($entryProblems.Count -eq 0) {
    $expectationLines.Add("  matches release/arduino-runtime-entries-macos.json (revision $($script:Entries.bundle_revision)): required entries, license SHA-256 values, tool and platform folders, no forbidden entries")
  } elseif ($sameRevision) {
    throw "The archive does not match release/arduino-runtime-entries-macos.json, which describes this revision:`n - $($entryProblems -join "`n - ")"
  } else {
    $expectationLines.Add("  release/arduino-runtime-entries-macos.json describes revision $($script:Entries.bundle_revision); update it after review. Differences:")
    $entryProblems | ForEach-Object { $expectationLines.Add("    $_") }
  }
}
Write-Host 'Release entries check:'
$expectationLines | ForEach-Object { Write-Host $_ }

# --- Inventory -----------------------------------------------------------------------

$finalTools = @(Get-InstalledTools $stageData)
$noticePattern = '^(?i:license|copying|notice)(\.|$|_|-)|(?i)-license\.txt$|^(GPL-2\.0|LGPL-2\.1)\.txt$'
$noticeFiles = @($stageFiles | Where-Object { $_.Name -match $noticePattern } |
    ForEach-Object { [pscustomobject]@{ Path = $_.FullName.Substring($paths.Stage.Length + 1); Bytes = $_.Length; Sha256 = Get-Sha256 $_.FullName } } |
    Sort-Object Path)
$indexFiles = @($DataRootFiles | ForEach-Object { Join-Path $stageData $_ } | Where-Object { Test-Path -LiteralPath $_ } | ForEach-Object { Get-Item -LiteralPath $_ })

function Format-Proof {
  param($Proof)
  if ($null -eq $Proof) { return @('  (not run)') }
  return @(
    "  $($Proof.Label): $(if ($Proof.Passed) { 'PASSED' } else { 'FAILED: ' + ($Proof.Problems -join ' ') })",
    "    runtime root: <proof>/$ProofAccountName/Library/Application Support/WVU-BMEG/rt",
    "    version: $($Proof.VersionText -replace '\s+', ' ')",
    "    core list installed_version: $($Proof.InstalledCore)",
    ('    flash: {0} bytes ({1}%) of {2}; RAM: {3} bytes ({4}%) of {5}, {6} bytes left for locals' -f $Proof.Usage.FlashBytes, $Proof.Usage.FlashPercent, $Proof.Usage.FlashMax, $Proof.Usage.RamBytes, $Proof.Usage.RamPercent, $Proof.Usage.RamMax, $Proof.Usage.RamFree),
    "    reference_unor4wifi.ino.bin: $($Proof.Binary.Bytes) bytes, SHA-256 $($Proof.Binary.Sha256); compile $($Proof.CompileSeconds) s",
    "    board details: tools.bossac.path=$(([string]$Proof.BossacPath).Replace($Proof.RuntimeRoot, '<runtime>')); upload tool $($Proof.UploadTool)",
    # The compile's build folder and core cache are in <runtime>/build-cache
    # (the application's arduino-cli.yaml), so only their number is listed.
    "    files added in the runtime: $(if ($Proof.Added.Count) { (@($Proof.Added | Where-Object { $_ -notlike 'build-cache/*' }) + @("build-cache/ ($(@($Proof.Added | Where-Object { $_ -like 'build-cache/*' }).Count) files)")) -join ', ' } else { '(none)' })",
    "    files changed in the runtime: $(if ($Proof.Changed.Count) { $Proof.Changed -join ', ' } else { '(none)' })",
    "    data/inventory.yaml keys written by Arduino CLI: $(if ($Proof.InventoryKeys.Count) { $Proof.InventoryKeys -join ', ' } else { '(file not written)' })",
    "    build cache (<runtime>/build-cache) folders: $(if ($Proof.BuildCacheFolders.Count) { $Proof.BuildCacheFolders -join ', ' } else { '(none)' })",
    "    written outside the runtime (~/Library/Arduino15, ~/Library/Caches/arduino, ~/.arduino15): $(if ($Proof.OutsideWrites.Count) { $Proof.OutsideWrites -join ', ' } else { '(nothing)' })",
    "    stderr: $(if ($Proof.Warnings.Count) { $Proof.Warnings -join ' | ' } else { '(empty)' })"
  )
}

$inventory = [System.Collections.Generic.List[string]]::new()
$inventory.Add('WVU Bioinstrumentation Studio - bundled Arduino runtime inventory (macOS)')
$inventory.Add("Generated (UTC): $([DateTime]::UtcNow.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'")) by build_arduino_runtime_macos.ps1")
$inventory.Add("PowerShell $($PSVersionTable.PSVersion), .NET $([Environment]::Version), macOS $hostMacOS on $hostArch")
$inventory.Add('')
$inventory.Add('Archive')
$inventory.Add("  file: $(Split-Path -Leaf $OutputZip)")
$inventory.Add("  platform: $RuntimePlatform (x86_64 programs: native on Intel Macs, under Rosetta 2 on Apple Silicon)")
$inventory.Add("  SHA-256: $zipSha256")
$inventory.Add("  size: $zipBytes bytes")
$inventory.Add("  entries: $entryCount ($($stageFiles.Count) files, $($entryCount - $stageFiles.Count) empty-folder entries); $stageBytes bytes uncompressed")
$inventory.Add("  entry timestamp: $($ZipTimestamp.ToString('yyyy-MM-ddTHH:mm:ss')) for every entry; ordinal order; '/' separators; no wrapper folder")
$inventory.Add("  Unix modes: 0755 for the $($machOFinal.Count) Mach-O files and any other file with an execute bit, 0644 for the rest, 0755 for empty folders")
$inventory.Add("  determinism: $determinism")
$inventory.Add("  longest entry path: $($longestEntry.Length) characters ($longestEntry)")
$inventory.Add('')
$inventory.Add('runtime-manifest.json')
$manifestText.TrimEnd("`n").Split("`n") | ForEach-Object { $inventory.Add("  $_") }
$inventory.Add('')
$inventory.Add('Arduino CLI')
$inventory.Add("  version: $($versionJson.VersionString) (commit $($versionJson.Commit), date $cliBuildDate)")
$inventory.Add("  source: $CliArchiveUrl")
$inventory.Add("  source SHA-256: $CliArchiveSha256 (pinned; equals $CliVersion-checksums.txt from the GitHub release)")
$inventory.Add("  arduino-cli SHA-256: $cliExeSha256; $($cliInfo.Text)")
$inventory.Add('')
$inventory.Add('Core')
$inventory.Add("  $($corePlatform.id) $($corePlatform.installed_version) (core install --skip-post-install)")
$inventory.Add("  SerialUSB.h shipped unpatched; shim marker found $markerCount time(s)")
$inventory.Add('')
$inventory.Add('Tools in the archive (package:name version, files, bytes)')
$finalTools | ForEach-Object { $inventory.Add(('  {0}:{1} {2}  {3} files  {4} bytes' -f $_.Package, $_.Name, $_.Version, $_.Files, $_.Bytes)) }
$inventory.Add('Tools removed (unused by the UNO R4 WiFi)')
if ($removedTools.Count) { $removedTools | ForEach-Object { $inventory.Add(('  {0}:{1} {2}  {3} files  {4} bytes - removed; offline proof p2 passed without it' -f $_.Package, $_.Name, $_.Version, $_.Files, $_.Bytes)) } } else { $inventory.Add('  (none)') }
if ($keptUnusedTools.Count) { $keptUnusedTools | ForEach-Object { $inventory.Add(('  kept: {0}:{1} {2}' -f $_.Package, $_.Name, $_.Version)) } }
$inventory.Add('Symbolic links replaced by copies of their targets')
if ($replacedLinks.Count) { $replacedLinks | ForEach-Object { $inventory.Add("  $_") } } else { $inventory.Add('  (none)') }
$inventory.Add('')
$inventory.Add("Mach-O files ($($machOFinal.Count); path: architectures; signature)")
$machOFinal | ForEach-Object { $inventory.Add("  $($_.Path): $($_.Text)") }
$inventory.Add('')
$inventory.Add('Indexes (data/)')
$indexFiles | ForEach-Object { $inventory.Add(('  {0}  {1} bytes  SHA-256 {2}' -f $_.Name, $_.Length, (Get-Sha256 $_.FullName))) }
$inventory.Add("Removed before packaging: $(if ($strippedItems.Count) { $strippedItems -join ', ' } else { '(nothing)' })")
$inventory.Add('')
$inventory.Add("License and notice files ($($noticeFiles.Count); SHA-256  bytes  path)")
$noticeFiles | ForEach-Object { $inventory.Add(('  {0}  {1,7}  {2}' -f $_.Sha256, $_.Bytes, $_.Path)) }
$inventory.Add('')
$inventory.Add("Offline proofs (all HTTP(S) to $DeadProxy; HOME and TMPDIR in the simulated account; reference_unor4wifi.ino SHA-256 $($script:ReferenceSketchSha256))")
$inventory.Add("  compile --fqbn $($script:Fqbn) --build-property `"build.defines=$($script:BuildDefines)`" --output-dir <job>/compile <job>/reference_unor4wifi")
foreach ($proof in @($proof1, $proof2, $proof3)) { Format-Proof $proof | ForEach-Object { $inventory.Add($_) } }
$inventory.Add('')
$inventory.Add('Release entries check (release/arduino-runtime-entries-macos.json)')
$expectationLines | ForEach-Object { $inventory.Add($_) }
$inventory.Add('')
$inventory.Add('Arduino CLI commands run')
$script:CommandLog | ForEach-Object { $inventory.Add("  $($_.Replace($WorkRoot, '<work>'))") }
[IO.File]::WriteAllText($inventoryPath, (($inventory -join "`n") + "`n"), [Text.UTF8Encoding]::new($false))

Write-Step 'Done'
Write-Host "Archive:   $OutputZip"
Write-Host "SHA-256:   $zipSha256 ($checksumPath)"
Write-Host "Inventory: $inventoryPath"
Write-Host "Logs:      $($paths.Logs)"
Write-Host ("Elapsed:   {0:N0} s" -f $scriptWatch.Elapsed.TotalSeconds)
Write-Host 'Review the inventory and notices before copying the archive to src-tauri/resources/arduino-runtime-macos.zip.'

} finally {
  [Console]::OutputEncoding = $previousOutputEncoding
}
