# scrcpy-tray — your Android phone shows up in the Windows tray the moment you plug it in.
#
# The design rule: no device, no icon at all. Plug a phone in and the icon appears;
# click it and the screen mirrors through scrcpy. The action this was actually built
# for is "Screenshot now" — it pulls a frame straight off the device with
# `adb exec-out screencap -p` and puts it on the Windows clipboard, which scrcpy
# itself has no option for.
#
# Requires scrcpy and adb to be installed separately; nothing is bundled. See README.
#
# Run hidden via scrcpy-tray.vbs (no console window). Windows PowerShell 5.1 is used
# deliberately: it defaults to STA, which WinForms and the clipboard both require.
#
# This file MUST stay UTF-8 with BOM. PS 5.1 reads a BOM-less .ps1 as ANSI, and any
# non-ASCII character in it then breaks the parser.
#
# The five bugs a silent-failure audit caught, kept here because each is easy to
# reintroduce:
#   F1  the process timeouts were dead code — ReadToEnd() blocks before
#       WaitForExit(timeout) can ever run, so a wedged adb froze the UI thread
#       permanently, with no error and no way to reach the menu that fixes it.
#   F2  offline / authorizing / unknown device states all collapsed into "no device"
#       AND latched there, because the change-detect key stopped re-evaluating.
#       Any `adb connect` TCP target sits in `offline` routinely, so this was not
#       a corner case.
#   F3  Save-Screenshot returned success unconditionally, so the "copied" balloon
#       fired even when the clipboard write had thrown into an empty catch.
#   F4  the change-detect key was committed BEFORE the UI work it described, so any
#       failure in that work latched the state as "handled" forever.
#   F5  no single-instance guard: two tray icons, and 'Quit' only closed one.

param([switch]$Find)    # print where scrcpy and adb are, and exit; install.ps1 uses it

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Continue'

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

# ── F5: single instance. Without this the Startup shortcut plus any manual launch
# leaves two icons, two pollers, and a 'Quit' that only closes the one you clicked.
# Local, not Global: each signed-in Windows account gets its own tray.
$script:mutex = New-Object System.Threading.Mutex($false, 'Local\ScrcpyTraySingleInstance')
if (-not $Find -and -not $script:mutex.WaitOne(0, $false)) { exit 0 }

# ── locating scrcpy and adb ───────────────────────────────────────────────────
# This tool does NOT bundle scrcpy or adb. They are separate projects with their own
# licences and release cadence; shipping copies would mean redistributing someone
# else's binaries and pinning users to whatever version happened to be current.
# So look for an existing install, ordered by how explicit the user was about it:
#   1. $env:SCRCPY_HOME          - explicit wins over everything
#   2. this script's own folder  - for people who drop it into the scrcpy folder
#   3. PATH                      - winget / scoop / chocolatey / manual PATH entry
#   4. common install locations  - last resort, best effort
function Find-Tool {
  param(
    [string]$Exe,
    # Searched before anything else. Used to make adb resolve to the copy sitting
    # next to scrcpy — see the version-mismatch note below.
    [string]$PreferDir
  )

  if ($PreferDir) {
    $p = Join-Path $PreferDir $Exe
    if (Test-Path -LiteralPath $p) { return (Resolve-Path -LiteralPath $p).Path }
  }

  if ($env:SCRCPY_HOME) {
    $p = Join-Path $env:SCRCPY_HOME $Exe
    if (Test-Path -LiteralPath $p) { return (Resolve-Path -LiteralPath $p).Path }
  }

  # $PSScriptRoot is empty when the file is dot-sourced or run via -Command rather
  # than -File; Join-Path throws on an empty Path, so guard it.
  if ($PSScriptRoot) {
    $here = Join-Path $PSScriptRoot $Exe
    if (Test-Path -LiteralPath $here) { return (Resolve-Path -LiteralPath $here).Path }
  }

  $cmd = Get-Command $Exe -ErrorAction SilentlyContinue
  if ($cmd -and $cmd.Source) {
    # Scoop and Chocolatey put a launcher on PATH, not the program. It has no window, so a
    # recording could not be closed properly, and there is no adb beside it.
    $base = Split-Path -Parent (Split-Path -Parent $cmd.Source)
    foreach ($app in "$base\apps\scrcpy\current", "$base\lib\scrcpy\tools") {
      $hit = Get-ChildItem -LiteralPath $app -Filter $Exe -Recurse -File -ErrorAction SilentlyContinue |
             Select-Object -First 1
      if ($hit) { return $hit.FullName }
    }
    return $cmd.Source
  }

  foreach ($root in @(
      (Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Packages'),
      (Join-Path $env:USERPROFILE 'scoop\apps\scrcpy\current'),
      'C:\ProgramData\chocolatey\lib\scrcpy\tools',
      (Join-Path $env:ProgramFiles 'scrcpy'),
      (Join-Path $env:USERPROFILE 'Tools\scrcpy'))) {
    if (-not (Test-Path -LiteralPath $root)) { continue }
    $hit = Get-ChildItem -LiteralPath $root -Filter $Exe -Recurse -File -ErrorAction SilentlyContinue |
           Select-Object -First 1
    if ($hit) { return $hit.FullName }
  }
  return $null
}

$SCRCPY = Find-Tool 'scrcpy.exe'

# adb resolves next to scrcpy FIRST, on purpose. scrcpy ships the adb it was tested
# with; a different adb already on PATH (Android SDK platform-tools, for instance)
# produces "adb server version doesn't match this client" (scrcpy's FAQ, "Conflicts
# between adb versions"). Only fall back to PATH if scrcpy did not bring one.
$scrcpyDir = if ($SCRCPY) { Split-Path -Parent $SCRCPY } else { $null }
$ADB = Find-Tool 'adb.exe' -PreferDir $scrcpyDir
if ($Find) { return $SCRCPY, $ADB }

if (-not $SCRCPY -or -not $ADB) {
  $missing = @()
  if (-not $SCRCPY) { $missing += 'scrcpy.exe' }
  if (-not $ADB)    { $missing += 'adb.exe' }
  [System.Windows.Forms.MessageBox]::Show(
    ("Could not find: {0}`n`n" -f ($missing -join ', ')) +
    "scrcpy-tray does not bundle scrcpy or adb - install scrcpy first:`n" +
    "    winget install Genymobile.scrcpy`n`n" +
    "If it is already installed somewhere unusual, point SCRCPY_HOME at that folder:`n" +
    '    setx SCRCPY_HOME "C:\path\to\scrcpy"',
    'scrcpy-tray', 'OK', 'Error') | Out-Null
  exit 1
}

# scrcpy runs with this as working directory so it finds scrcpy-server beside it.
$TOOL = Split-Path -Parent $SCRCPY

# Screenshots go to the real shell Pictures folder, which is often OneDrive-redirected -
# that way they land where Explorer actually looks, and get backed up with everything else.
$picRoot = [Environment]::GetFolderPath('MyPictures')
if ([string]::IsNullOrWhiteSpace($picRoot)) { $picRoot = Join-Path $env:USERPROFILE 'Pictures' }
$SHOTDIR = Join-Path $picRoot 'Phone'

$POLL_MS = 15000   # backstop; WM_DEVICECHANGE drives the fast path

function Ensure-ShotDir {
  if (Test-Path $SHOTDIR) { return $true }
  try { New-Item -ItemType Directory -Path $SHOTDIR -Force -ErrorAction Stop | Out-Null; return $true }
  catch { return $false }
}

# ─── running console tools without ever blocking the UI thread ────────────────
# F1: the reads MUST be async and WaitForExit MUST be the thing that enforces the
# timeout. The previous order (synchronous ReadToEnd, then WaitForExit(timeout))
# meant the timeout could only be evaluated after the child had already closed
# stdout — i.e. it protected nothing, and a child that held stdout open hung the
# tray forever. Returns $null on timeout/failure so callers can tell it apart
# from a legitimately empty result.
function Invoke-Captured {
  param([string]$Exe, [string[]]$ArgList, [int]$TimeoutMs = 8000)
  $p = $null
  try {
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $Exe
    $psi.Arguments = ($ArgList -join ' ')
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $p = [System.Diagnostics.Process]::Start($psi)
    if (-not $p) { return $null }

    $outTask = $p.StandardOutput.ReadToEndAsync()
    $errTask = $p.StandardError.ReadToEndAsync()   # drained so a full pipe can't block the child

    if (-not $p.WaitForExit($TimeoutMs)) {
      try { $p.Kill() } catch { }
      return $null
    }
    if ($p.ExitCode -ne 0) { return $null }
    if (-not $outTask.Wait(2000)) { return $null }
    $null = $errTask.Wait(500)
    return $outTask.Result
  }
  catch { return $null }
  finally { if ($p) { try { $p.Dispose() } catch { } } }
}

# Same contract, raw bytes: screencap emits a PNG, not text.
function Invoke-CapturedBytes {
  param([string]$Exe, [string[]]$ArgList, [int]$TimeoutMs = 20000)
  $p = $null
  try {
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $Exe
    $psi.Arguments = ($ArgList -join ' ')
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $p = [System.Diagnostics.Process]::Start($psi)
    if (-not $p) { return $null }

    $ms = New-Object System.IO.MemoryStream
    $copy = $p.StandardOutput.BaseStream.CopyToAsync($ms)
    $errTask = $p.StandardError.ReadToEndAsync()

    if (-not $p.WaitForExit($TimeoutMs)) {
      try { $p.Kill() } catch { }
      return $null
    }
    if (-not $copy.Wait(5000)) { return $null }
    $null = $errTask.Wait(500)
    return $ms.ToArray()
  }
  catch { return $null }
  finally { if ($p) { try { $p.Dispose() } catch { } } }
}

# ─── device state ────────────────────────────────────────────────────────────
# F2: returns AdbOk so "adb did not answer" is never mistaken for "no phone".
# States seen in the wild: device (usable), unauthorized (needs the on-phone
# prompt), offline (post-sleep re-enumeration, and any `adb connect` TCP target
# until disconnect), authorizing, "no permissions". Everything that is not
# `device` still deserves a visible, explained icon.
function Get-DeviceSnapshot {
  $raw = Invoke-Captured $ADB @('devices', '-l')
  if ($null -eq $raw) { return [pscustomobject]@{ AdbOk = $false; Devices = @() } }

  $list = @()
  foreach ($line in ($raw -split "`r?`n")) {
    if ($line -match '^\s*$' -or $line -match '^List of devices') { continue }
    if ($line -match '^\*') { continue }                 # daemon start chatter
    if ($line -match '^adb(\.exe)?\s') { continue }       # "adb server version ..." if it lands on stdout
    # The state is matched by name because a serial can contain spaces: a second Wi-Fi
    # connection to the same phone is "adb-XXXX (2)._adb-tls-connect._tcp".
    if ($line -notmatch '^(.+?)\s+(device|offline|unauthorized|authorizing|connecting|no permissions|recovery|sideload|bootloader|rescue|host|detached|unknown)\b') { continue }
    $serial = $Matches[1]; $state = $Matches[2]
    $model = ''
    if ($line -match 'model:(\S+)') { $model = $Matches[1] -replace '_', ' ' }
    $list += [pscustomobject]@{ Serial = $serial; State = $state; Model = $model }
  }
  return [pscustomobject]@{ AdbOk = $true; Devices = $list }
}

function Get-UsableDevices {
  $snap = Get-DeviceSnapshot
  return @($snap.Devices | Where-Object { $_.State -eq 'device' })
}

function Format-DeviceLabel {
  param($Dev)
  if ($Dev.Model) { return "$($Dev.Model) [$($Dev.Serial)]" }
  return $Dev.Serial
}

# The serial number is text the device chose, so it goes to a command line quoted and
# never becomes part of a script.
function Get-SerialArgs {
  param([string]$Serial)
  if (-not $Serial) { return @() }
  return @('-s', ('"{0}"' -f ($Serial -replace '(\\*)"', '$1$1\"' -replace '(\\+)$', '$1$1')))
}

# ─── actions ─────────────────────────────────────────────────────────────────
# scrcpy.exe is built as a CONSOLE subsystem binary (PE Subsystem = 3), so launching it
# normally allocates a black console window that sits next to the mirror window for the
# whole session. That is why the project ships scrcpy-noconsole.vbs, which wraps it in
# `WScript.Shell.Run(..., 0, false)`.
#
# We get the same result without shelling out to a .vbs: UseShellExecute = false plus
# CreateNoWindow = true means no console is ever allocated. scrcpy's own SDL window is a
# separate top-level window and still appears normally. For the same reason the launch with
# a log uses -NoNewWindow and not -WindowStyle Hidden, which hides that window too in
# scrcpy 3 and older.
function Start-Scrcpy {
  param([string[]]$ScrcpyArgs, [string]$LogFile)
  # Suppressing the console also throws away everything scrcpy prints - the device it
  # picked, the renderer, the texture size. That output is genuinely useful, so when a
  # log file is asked for we capture both streams into it and the bar can show them on
  # demand. Start-Process pumps the redirected streams itself; doing it by hand from
  # inside a WinForms message loop is how you deadlock a child process.
  if ($LogFile) {
    try {
      return Start-Process -FilePath $SCRCPY -ArgumentList $ScrcpyArgs `
               -WorkingDirectory $TOOL -NoNewWindow -PassThru `
               -RedirectStandardOutput $LogFile -RedirectStandardError "$LogFile.err" `
               -ErrorAction Stop
    } catch { }   # fall through to the plain launch
  }
  $psi = New-Object System.Diagnostics.ProcessStartInfo
  $psi.FileName         = $SCRCPY
  $psi.Arguments        = ($ScrcpyArgs -join ' ')
  $psi.WorkingDirectory = $TOOL          # so it finds scrcpy-server beside the exe
  $psi.UseShellExecute  = $false
  $psi.CreateNoWindow   = $true          # <- kills the stray console window
  return [System.Diagnostics.Process]::Start($psi)
}

# Path of the log for the most recent mirror session, so the menu can show what scrcpy
# printed. A floating toolbar over the mirror window was built and then removed: docked
# above the window it covered scrcpy's own title bar (minimise and close with it), and
# docked under the title bar - the correct place, where every application puts a toolbar
# - it covered the top of the picture, because that space belongs to scrcpy's client
# area. Trying to make room by disabling the aspect-ratio lock and growing the window
# did not help either: measured by sampling pixels, scrcpy stretches to fill rather than
# letterboxing, so there was no black band to hide in. A separate window stuck to
# another application's window never stopped reading as a sticker, so the menu stayed.
$script:lastLog = $null

# Mirrors this tray started and that are still open: @{ Process; Log }
$script:mirrors = @()

function New-LogPath { Join-Path $env:TEMP ('scrcpy-tray-{0}.log' -f (Get-Date -Format 'yyyyMMdd-HHmmss-fff')) }

function Start-Mirror {
  param([string]$Serial)
  $log = New-LogPath
  try {
    $p = Start-Scrcpy ((Get-SerialArgs $Serial) + @('--stay-awake', '--window-title', '"Phone"')) $log
    if ($null -eq $p) { return $false }
    $null = $p.Handle    # without this PowerShell 5.1 loses the exit code
    $script:mirrors += @{ Process = $p; Log = $log }
    $script:lastLog = $log
    return $true
  } catch { return $false }
}

# The first ERROR line is the cause; the ones after it are consequences.
function Get-ScrcpyError {
  param([string]$Log)
  $line = Get-Content -LiteralPath $Log, "$Log.err" -Encoding UTF8 -ErrorAction SilentlyContinue |
          Where-Object { $_ -like 'ERROR: *' } | Select-Object -First 1
  if ($line) { return $line.Substring(7).TrimEnd(':') }
  return 'see "Show scrcpy log / terminal" in the menu'
}

# The console is hidden, so when scrcpy stops on an error nobody would see it. Runs every
# second and says so; also reports a recording that ended without the menu (its window
# was closed, or the phone was unplugged).
function Watch-Scrcpy {
  if ($script:rec -and $script:rec.Process.HasExited) { Announce-Record (Stop-Record) }
  $over = @($script:mirrors | Where-Object { $_.Process.HasExited })
  if ($over.Count -eq 0) { return }
  $script:mirrors = @($script:mirrors | Where-Object { -not $_.Process.HasExited })
  foreach ($m in $over) {
    # 0 is a normal close and 2 is the phone going away, which the icon shows.
    if ($m.Process.ExitCode -notin 0, 2) { Show-Balloon 6000 'scrcpy stopped' (Get-ScrcpyError $m.Log) 'Error' }
  }
}

# Windows drops a balloon that comes from a hidden icon, and with no phone left there is
# no icon. Keep it up for the message; Refresh-State hides it afterwards.
$script:holdUntil = [datetime]::MinValue
function Show-Balloon {
  param([int]$Ms, [string]$Title, [string]$Text, [string]$Kind)
  $tray.Visible = $true
  $script:holdUntil = (Get-Date).AddMilliseconds($Ms)
  $script:lastKey = ''
  $tray.ShowBalloonTip($Ms, $Title, $Text, $Kind)
}

# scrcpy prints the device it picked, the renderer and the texture size, and hiding its
# console throws all of that away. It is captured at launch instead, and this puts it
# back within reach: the real output, then a prompt in the scrcpy folder for anything
# this tool does not cover.
function Show-ScrcpyLog {
  if (-not $script:lastLog -or -not (Test-Path -LiteralPath $script:lastLog)) {
    $tray.ShowBalloonTip(3000, 'No log yet', 'Start mirroring first', 'Info'); return
  }
  try {
    # A user name such as O'Brien puts an apostrophe in both paths.
    $dir = $TOOL.Replace("'", "''")
    $log = $script:lastLog.Replace("'", "''")
    $cmd = "Set-Location -LiteralPath '$dir'; " +
           "Write-Host '--- scrcpy output for this session ---' -ForegroundColor Cyan; " +
           "Get-Content -LiteralPath '$log', '$log.err' -Encoding UTF8 -ErrorAction SilentlyContinue; " +
           "Write-Host ''; Write-Host '--- scrcpy folder; run it with any flags ---' -ForegroundColor DarkGray"
    Start-Process -FilePath (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe') `
      -ArgumentList '-NoExit', '-NoProfile', '-Command', $cmd -WorkingDirectory $TOOL
  } catch {
    $tray.ShowBalloonTip(3000, 'Failed', 'Could not open the terminal', 'Error')
  }
}

# ─── recording ────────────────────────────────────────────────────────────────
# Recording is a toggle, and stopping it has to be GRACEFUL. scrcpy finalises the
# container (writes the moov atom) while shutting down; killing the process instead
# leaves an .mp4 that most players refuse to open. So: CloseMainWindow() sends WM_CLOSE
# the same way clicking the X does, and force-killing is only a last resort after the
# process ignored the polite request. That trade is the whole reason this is not a
# one-liner.
$script:rec = $null   # @{ Process; File; StartedAt; Log }

function Test-Recording { return [bool]($script:rec -and -not $script:rec.Process.HasExited) }

function Start-Record {
  param([string]$Serial)
  Watch-Scrcpy    # a recording that has just ended still has to be announced
  if (Test-Recording) { return $null }
  if (-not (Ensure-ShotDir)) { return $null }
  $file = Join-Path $SHOTDIR ('phone-' + (Get-Date -Format 'yyyy-MM-dd_HH-mm-ss') + '.mp4')
  $log = New-LogPath
  try {
    $proc = Start-Scrcpy ((Get-SerialArgs $Serial) +
      @('--record', "`"$file`"", '--stay-awake', '--window-title', '"Phone - recording"')) $log
    if (-not $proc) { return $null }
    $null = $proc.Handle
    $script:rec = @{ Process = $proc; File = $file; StartedAt = Get-Date; Log = $log }
    $script:lastLog = $log
    return $file
  } catch { return $null }
}

# Returns a status object so the caller can tell the truth about what happened,
# rather than assuming the file is fine because the click worked.
function Stop-Record {
  $r = [pscustomobject]@{ File = $null; Stopped = $false; Forced = $false; SizeKB = 0; Seconds = 0; Error = $null }
  if (-not $script:rec) { $r.Error = 'not recording'; return $r }

  $proc = $script:rec.Process
  $r.File    = $script:rec.File
  $r.Seconds = [math]::Round(((Get-Date) - $script:rec.StartedAt).TotalSeconds)

  try {
    # WM_CLOSE - identical to the user clicking the window's X, so scrcpy finalises
    # the container on its way out.
    # Right after the start there is no window to close yet, so keep asking until there is.
    $asked = $false
    $until = (Get-Date).AddSeconds(8)
    while (-not $proc.WaitForExit(200) -and (Get-Date) -lt $until) {
      if ($asked) { continue }
      $proc.Refresh()
      $asked = $proc.CloseMainWindow()
      if ($asked) { $until = (Get-Date).AddSeconds(8) }
    }
    if (-not $proc.HasExited) {
      # It ignored the close. Force it and say so: the file may be unplayable.
      try { $proc.Kill(); $null = $proc.WaitForExit(3000) } catch { }
      $r.Forced = $true
    }
    $r.Stopped = $true
  } catch { $r.Error = $_.Exception.Message }

  $log = $script:rec.Log
  $script:rec = $null

  # scrcpy flushes on exit; give the filesystem a beat before measuring.
  Start-Sleep -Milliseconds 400
  if ($r.File -and (Test-Path -LiteralPath $r.File)) {
    $r.SizeKB = [math]::Round((Get-Item -LiteralPath $r.File).Length / 1KB)
    if ($r.SizeKB -eq 0) { $r.Error = 'the recording file is empty' }
    if ($r.Stopped -and -not $r.Forced -and $proc.ExitCode -notin 0, 2) {
      $r.Error = "the recording is incomplete: $(Get-ScrcpyError $log)"
    }
  } else {
    $r.Error = "nothing was recorded: $(Get-ScrcpyError $log)"
  }
  return $r
}

function Announce-Record {
  param($Result)
  if (-not $Result.Stopped) {
    Show-Balloon 3000 'Recording' $Result.Error 'Warning'; return
  }
  if ($Result.Error) {
    Show-Balloon 6000 'Recording problem' $Result.Error 'Error'; return
  }
  $name = Split-Path $Result.File -Leaf
  if ($Result.Forced) {
    Show-Balloon 5000 'Recording force-stopped' `
      "$name - $($Result.SizeKB) KB. scrcpy ignored the close request, so the file may not play." 'Warning'
  } else {
    Show-Balloon 3000 'Recording saved' "$name - $($Result.Seconds)s, $($Result.SizeKB) KB" 'Info'
  }
}

# On its own so the tests can leave the real clipboard alone.
function Set-ClipboardPng {
  param([byte[]]$Bytes)
  $ms = New-Object System.IO.MemoryStream(,$Bytes)
  $img = [System.Drawing.Image]::FromStream($ms)
  [System.Windows.Forms.Clipboard]::SetImage($img)
  $img.Dispose()
  $ms.Dispose()
}

# Pull a frame with `exec-out screencap -p`. exec-out (not `shell`) is required:
# `adb shell` mangles the binary stream with CRLF translation and corrupts the PNG.
# The phone's own error stream is dropped: a phone with two displays prints a warning
# there, and exec-out would put it in front of the PNG.
#
# F3: returns a STATUS object and verifies each step. The old version returned the
# filename unconditionally, so the caller announced "Print copiado" even when the
# file was never written and the clipboard was never touched.
function Save-Screenshot {
  param([string]$Serial)
  $r = [pscustomobject]@{ File = $null; Saved = $false; Clipboard = $false; Error = $null }

  if (-not (Ensure-ShotDir)) { $r.Error = 'Could not create the screenshots folder'; return $r }

  $bytes = Invoke-CapturedBytes $ADB ((Get-SerialArgs $Serial) + @('exec-out', 'screencap', '-p', '2>/dev/null'))
  if ($null -eq $bytes) { $r.Error = 'adb did not respond (timeout)'; return $r }
  if ($bytes.Length -lt 1024) { $r.Error = "Response too small ($($bytes.Length) bytes)"; return $r }
  # A PNG starts with 89 50 4E 47. Anything else is an adb error message, not an image.
  if (-not ($bytes[0] -eq 0x89 -and $bytes[1] -eq 0x50 -and $bytes[2] -eq 0x4E -and $bytes[3] -eq 0x47)) {
    $r.Error = 'The device did not return a PNG'
    return $r
  }
  # It ends with an IEND chunk. Without one the phone was unplugged halfway.
  if ([BitConverter]::ToString($bytes, $bytes.Length - 8) -ne '49-45-4E-44-AE-42-60-82') {
    $r.Error = 'The image arrived incomplete - try again'
    return $r
  }

  $file = Join-Path $SHOTDIR ('print-' + (Get-Date -Format 'yyyy-MM-dd_HH-mm-ss') + '.png')
  try {
    [System.IO.File]::WriteAllBytes($file, $bytes)
    $r.File = $file
    $r.Saved = $true
  } catch { $r.Error = "Failed to save: $($_.Exception.Message)"; return $r }

  # Clipboard is the whole point of the feature, so its failure must surface.
  # SetImage throws ExternalException whenever another process holds the clipboard.
  try {
    Set-ClipboardPng $bytes
    $r.Clipboard = $true
  } catch {
    $r.Error = "Saved, but did not copy: $($_.Exception.Message)"
  }
  return $r
}

function Announce-Screenshot {
  param($Result)
  if ($Result.Saved -and $Result.Clipboard) {
    $tray.ShowBalloonTip(2500, 'Screenshot copied', (Split-Path $Result.File -Leaf), 'Info')
  } elseif ($Result.Saved) {
    $tray.ShowBalloonTip(4000, 'Screenshot saved (clipboard failed)', $Result.Error, 'Warning')
  } else {
    $tray.ShowBalloonTip(4000, 'Screenshot failed', $Result.Error, 'Error')
  }
}

# ─── tray plumbing ───────────────────────────────────────────────────────────
$icon = $null
try {
  $png = Join-Path $TOOL 'icon.png'
  if (Test-Path $png) {
    $bmp = New-Object System.Drawing.Bitmap $png
    $icon = [System.Drawing.Icon]::FromHandle($bmp.GetHicon())
  }
} catch { $icon = $null }
if (-not $icon) { try { $icon = [System.Drawing.Icon]::ExtractAssociatedIcon($SCRCPY) } catch { } }
# F7: a null icon yields a tray entry with hIcon=0 — invisible, so the app looks dead.
if (-not $icon) { $icon = [System.Drawing.SystemIcons]::Application }

$tray = New-Object System.Windows.Forms.NotifyIcon
$tray.Icon = $icon
$tray.Visible = $false
$tray.Text = 'Phone'

$menu = New-Object System.Windows.Forms.ContextMenuStrip
$tray.ContextMenuStrip = $menu

$script:lastKey     = ''
$script:lastKind    = 'none'   # none | usable | attention
$script:lastSnap    = [pscustomobject]@{ AdbOk = $true; Devices = @() }

function Add-MenuItem {
  param([string]$Text, [scriptblock]$OnClick, [switch]$Bold, $To = $menu.Items, [string]$Serial)
  $mi = New-Object System.Windows.Forms.ToolStripMenuItem
  $mi.Text = $Text
  $mi.Tag = $Serial    # handlers read it back as $this.Tag
  if ($Bold) { $mi.Font = New-Object System.Drawing.Font($menu.Font, [System.Drawing.FontStyle]::Bold) }
  if ($OnClick) { $mi.add_Click($OnClick) } else { $mi.Enabled = $false }
  $To.Add($mi) | Out-Null
  return $mi
}

# Everything one device can do: directly in the menu, or in its submenu when there are more.
function Add-DeviceActions {
  param([string]$Serial, $To)
  Add-MenuItem 'Mirror screen' {
    if (-not (Start-Mirror $this.Tag)) { $tray.ShowBalloonTip(3000, 'Failed', 'Could not start scrcpy', 'Error') }
  } -Bold -To $To -Serial $Serial | Out-Null
  Add-MenuItem 'Screenshot now (save + copy)' { Announce-Screenshot (Save-Screenshot $this.Tag) } -To $To -Serial $Serial | Out-Null
  Add-MenuItem 'Screenshot and open' {
    $res = Save-Screenshot $this.Tag
    Announce-Screenshot $res
    if ($res.Saved) { Start-Process $res.File }
  } -To $To -Serial $Serial | Out-Null
  if (Test-Recording) { return }    # one at a time; "Stop recording" is at the top of the menu
  Add-MenuItem 'Record screen' {
    if (Start-Record $this.Tag) { $tray.ShowBalloonTip(2500, 'Recording', 'Click the tray icon menu again to stop', 'Info') }
    else { $tray.ShowBalloonTip(3000, 'Failed', 'Could not start recording', 'Error') }
  } -To $To -Serial $Serial | Out-Null
}

function Rebuild-Menu {
  param($Snapshot)
  $menu.Items.Clear()
  $devs   = @($Snapshot.Devices)
  $usable = @($devs | Where-Object { $_.State -eq 'device' })
  $other  = @($devs | Where-Object { $_.State -ne 'device' })

  # Offered whatever is connected: a second phone, or the first one dropping out, must not
  # take away the way to stop.
  if (Test-Recording) {
    $elapsed = [math]::Round(((Get-Date) - $script:rec.StartedAt).TotalSeconds)
    Add-MenuItem ("Stop recording  ({0}s)" -f $elapsed) { Announce-Record (Stop-Record) } -Bold | Out-Null
  }

  if (-not $Snapshot.AdbOk) {
    Add-MenuItem 'adb did not respond - try Restart adb' $null | Out-Null
  }
  elseif ($usable.Count -eq 0 -and $other.Count -eq 0) {
    Add-MenuItem 'No device connected' $null | Out-Null
  }
  elseif ($usable.Count -eq 1) {
    Add-DeviceActions $usable[0].Serial $menu.Items
  }
  else {
    # More than one usable device: every action needs an explicit target.
    foreach ($d in $usable) {
      $sub = New-Object System.Windows.Forms.ToolStripMenuItem
      $sub.Text = Format-DeviceLabel $d
      Add-DeviceActions $d.Serial $sub.DropDownItems
      $menu.Items.Add($sub) | Out-Null
    }
  }

  # F2: states that are not `device` get their own explained row instead of silence.
  foreach ($d in $other) {
    $hint = switch ($d.State) {
      'unauthorized'   { 'authorise USB debugging on the phone screen' }
      'authorizing'    { 'waiting for authorisation...' }
      'offline'        { 'offline - replug the cable, or adb disconnect if over Wi-Fi' }
      'no permissions' { 'no USB permission - restart adb' }
      default          { "state: $($d.State)" }
    }
    Add-MenuItem ("$(Format-DeviceLabel $d) - $hint") $null | Out-Null
  }

  $menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator)) | Out-Null
  # F8: create the folder instead of doing nothing when it does not exist yet.
  Add-MenuItem 'Open screenshots folder' {
    if (Ensure-ShotDir) { Start-Process $SHOTDIR }
    else { $tray.ShowBalloonTip(3000, 'Failed', 'Could not create the folder', 'Error') }
  } | Out-Null
  Add-MenuItem 'Show scrcpy log / terminal' { Show-ScrcpyLog } | Out-Null
  Add-MenuItem 'Restart adb' {
    $null = Invoke-Captured $ADB @('kill-server')
    if ($null -eq (Invoke-Captured $ADB @('start-server'))) { $tray.ShowBalloonTip(3500, 'adb', 'Could not restart', 'Warning') }
    else { $tray.ShowBalloonTip(2000, 'adb', 'Restarted', 'Info') }
    $script:lastKey = ''    # force a full re-evaluation on the next tick
    Refresh-State
  } | Out-Null
  $menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator)) | Out-Null
  Add-MenuItem 'Quit' { $tray.Visible = $false; [System.Windows.Forms.Application]::Exit() } | Out-Null
}

function Refresh-State {
  $script:lastSnap = $snap = Get-DeviceSnapshot
  $devs   = @($snap.Devices)
  $usable = @($devs | Where-Object { $_.State -eq 'device' })
  $other  = @($devs | Where-Object { $_.State -ne 'device' })

  $key = "adb=$($snap.AdbOk);" + (($devs | ForEach-Object { "$($_.Serial):$($_.State)" }) -join ',')
  if ($key -eq $script:lastKey) { return }

  $kind = if ($usable.Count -gt 0) { 'usable' }
          elseif ($other.Count -gt 0 -or -not $snap.AdbOk) { 'attention' }
          else { 'none' }

  Rebuild-Menu $snap

  if ($kind -eq 'usable') {
    $names = ($usable | ForEach-Object { if ($_.Model) { $_.Model } else { $_.Serial } }) -join ', '
    $t = "Phone: $names"
    # NotifyIcon.Text is capped at 63 chars by the shell.
    $tray.Text = if ($t.Length -gt 62) { $t.Substring(0, 62) } else { $t }
    $tray.Visible = $true
    # F10: announce on any transition INTO usable, including unauthorized -> device.
    # The old guard was `if (-not $tray.Visible)`, which suppressed exactly that case.
    if ($script:lastKind -ne 'usable') {
      $tray.ShowBalloonTip(2000, 'Phone connected', "$names - click the icon to mirror", 'Info')
    }
  }
  elseif ($kind -eq 'attention') {
    $tray.Text = if (-not $snap.AdbOk) { 'Phone: adb did not respond' } else { 'Phone: needs attention' }
    $tray.Visible = $true
    if ($script:lastKind -ne 'attention') {
      $msg = if (-not $snap.AdbOk) { 'adb did not respond - use Restart adb' }
             else { ($other | ForEach-Object { "$(Format-DeviceLabel $_): $($_.State)" }) -join '; ' }
      $tray.ShowBalloonTip(4000, 'Device needs attention', $msg, 'Warning')
    }
  }
  else {
    # No device at all: disappear completely, as asked - once a message has been read.
    if ((Get-Date) -lt $script:holdUntil) { return }
    $tray.Visible = $false
  }

  # F4: commit the change-detect key only AFTER the UI work it describes has run.
  # Committing first meant any failure above latched the state as "handled" and the
  # icon could never recover on later ticks.
  $script:lastKind = $kind
  $script:lastKey  = $key
}

# Left-click mirrors straight away; right-click gets the menu (WinForms default).
function Invoke-LeftClick {
  $u = @(Get-UsableDevices)    # @(): a single device comes back without a Count
  if ($u.Count -eq 1) {
    if (-not (Start-Mirror $u[0].Serial)) {
      $tray.ShowBalloonTip(3000, 'Failed', 'Could not start scrcpy', 'Error')
    }
  }
  elseif ($u.Count -gt 1) {
    $tray.ShowBalloonTip(2500, 'Multiple devices', 'Use the right-click menu', 'Info')
  }
  else {
    $tray.ShowBalloonTip(2500, 'No device ready', 'See the right-click menu', 'Warning')
    Refresh-State
  }
}
$tray.add_MouseClick({
  if ($_.Button -eq [System.Windows.Forms.MouseButtons]::Left) { Invoke-LeftClick }
})

# Rebuild on open, not just on device-state change. Refresh-State deliberately
# early-returns when nothing about the DEVICES changed, but the menu also reflects
# things it does not watch - recording running or not, and the elapsed counter. Without
# this the "Stop recording" entry would never appear. One adb call per menu open is cheap and
# buys a menu that is never stale - except when adb hangs: "Restart adb" is in this menu,
# and must not wait another 8 seconds.
$menu.add_Opening({
  try {
    if ($script:lastSnap.AdbOk) { $script:lastSnap = Get-DeviceSnapshot }
    Rebuild-Menu $script:lastSnap
  } catch { }
})

$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = $POLL_MS
$timer.add_Tick({ Refresh-State })
$timer.Start()

$watch = New-Object System.Windows.Forms.Timer
$watch.Interval = 1000
$watch.add_Tick({ Watch-Scrcpy })
$watch.Start()

# One log pair per session adds up; a week is plenty to look back.
Get-ChildItem -LiteralPath $env:TEMP -Filter 'scrcpy-tray-*.log*' -File -ErrorAction SilentlyContinue |
  Where-Object { $_.LastWriteTime -lt (Get-Date).AddDays(-7) } | Remove-Item -ErrorAction SilentlyContinue

# ─── fast path: WM_DEVICECHANGE ───────────────────────────────────────────────
# Deliberately NOT Register-WmiEvent: those -Action handlers only run when the
# PowerShell pipeline is idle, and Application.Run() keeps it busy forever, so the
# event would never fire. A hidden top-level window receives the DBT_DEVNODES_CHANGED
# broadcast through the WinForms message loop instead, which always pumps.
# (Audit confirmed this path works: BroadcastSystemMessage reaches the unshown form,
# and Application.Run() with no main form still pumps its messages.)
Add-Type -ReferencedAssemblies System.Windows.Forms -TypeDefinition @'
using System;
using System.Windows.Forms;

public class DeviceWatcherForm : Form {
    public event EventHandler DeviceChanged;
    protected override void WndProc(ref Message m) {
        if (m.Msg == 0x0219) {                 // WM_DEVICECHANGE
            EventHandler h = DeviceChanged;
            if (h != null) h(this, EventArgs.Empty);
        }
        base.WndProc(ref m);
    }
}
'@

$watcher = New-Object DeviceWatcherForm
$watcher.ShowInTaskbar = $false
$watcher.WindowState = [System.Windows.Forms.FormWindowState]::Minimized
$null = $watcher.Handle    # forces window creation without ever showing it

# USB enumeration is not finished when the message lands, and the broadcast repeats
# several times per plug event — so coalesce into one delayed re-check. adb can need longer
# than that to see the phone, so look a few more times instead of leaving it to the poll.
$script:looks = 0
$debounce = New-Object System.Windows.Forms.Timer
$debounce.Interval = 1500
$debounce.add_Tick({
  Refresh-State
  $script:looks--
  if ($script:looks -le 0 -or -not $script:lastSnap.AdbOk) { $debounce.Stop() }
})
$watcher.add_DeviceChanged({ $script:looks = 6; $debounce.Stop(); $debounce.Start() })

Refresh-State
[System.Windows.Forms.Application]::Run()

$timer.Stop()
$watch.Stop()
$debounce.Stop()
$tray.Visible = $false
$tray.Dispose()
$watcher.Dispose()
try { $script:mutex.ReleaseMutex() } catch { }
$script:mutex.Dispose()
