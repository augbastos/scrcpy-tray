# Tests for scrcpy-tray, with a fake adb and a fake scrcpy: no phone, no real adb, no
# visible window, and the clipboard is left alone. Windows PowerShell 5.1, like the tray:
#
#   powershell -NoProfile -ExecutionPolicy Bypass -STA -File tests\run.ps1
#
# Loads the functions of scrcpy-tray.ps1 without running its tray.

param([string]$Script = (Join-Path (Split-Path -Parent $PSScriptRoot) 'scrcpy-tray.ps1'))

Set-StrictMode -Version Latest    # as in the script
$ErrorActionPreference = 'Continue'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing

$ast = [System.Management.Automation.Language.Parser]::ParseFile($Script, [ref]$null, [ref]$null)
$isFunction = { param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] }
foreach ($f in $ast.FindAll($isFunction, $false)) { . ([scriptblock]::Create($f.Extent.Text)) }
function Set-ClipboardPng { }

# An apostrophe, a space and an accent: what a user name can put in every path.
$root = Join-Path ([IO.Path]::GetTempPath()) ("scrcpy-tray test O'Neill " + [char]0xE9 + " $PID")
$null = New-Item -ItemType Directory -Force "$root\bin", "$root\shots", "$root\tmp"
Add-Type -TypeDefinition (Get-Content -Raw "$PSScriptRoot\fake.cs") -OutputType ConsoleApplication `
  -ReferencedAssemblies System.Windows.Forms, System.Drawing -OutputAssembly "$root\adb.exe"
Copy-Item -LiteralPath "$root\adb.exe" "$root\bin\adb.exe"
Copy-Item -LiteralPath "$root\adb.exe" "$root\bin\scrcpy.exe"

$TOOL = "$root\bin"; $ADB = "$TOOL\adb.exe"; $SCRCPY = "$TOOL\scrcpy.exe"; $SHOTDIR = "$root\shots"
$env:TEMP = "$root\tmp"
$script:rec = $null; $script:mirrors = @(); $script:lastLog = $null; $script:lastKey = ''; $script:lastKind = 'none'; $script:holdUntil = [datetime]::MinValue
$script:balloons = @()
$tray = New-Object psobject -Property @{ Visible = $true; Text = '' }
$tray | Add-Member ScriptMethod ShowBalloonTip {
  param($ms, $title, $text, $kind)
  if ($tray.Visible) { $script:balloons += "$title - $text" }    # Windows drops the others
}
$menu = New-Object System.Windows.Forms.ContextMenuStrip

$phone  = 'ABC123                 device product:x model:Pixel_9 device:y transport_id:1'
$tablet = 'XYZ789                 device product:x model:Tab_S9 device:y transport_id:2'
function Set-Devices { Set-Content -LiteralPath "$TOOL\devices.txt" (@('List of devices attached') + $args) }
function Set-Mode($mode) { Set-Content -LiteralPath "$TOOL\mode.txt" $mode; $script:balloons = @() }
function Get-Entries { @($menu.Items | ForEach-Object { $_.Text }) }
function Get-LastCall { "$(Get-Content -LiteralPath "$TOOL\scrcpy.calls" -ErrorAction SilentlyContinue | Select-Object -Last 1)" }
function Wait-Until([scriptblock]$Done) {
  for ($i = 0; $i -lt 40; $i++) {
    Watch-Scrcpy
    if (& $Done) { return }
    Start-Sleep -Milliseconds 100
  }
}
$script:failed = 0
function Check([string]$Name, [bool]$Ok, $Got) {
  if ($Ok) { "ok    $Name" } else { $script:failed++; "FAIL  $Name  (got: $($Got -join ' | '))" }
}

$bmp = New-Object System.Drawing.Bitmap 1500, 1500
$ms = New-Object IO.MemoryStream
$bmp.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png)
$png = $ms.ToArray()
[IO.File]::WriteAllBytes("$TOOL\shot.bin", $png)

try {
  Set-Devices $phone
  Set-Mode 'window'
  Invoke-LeftClick
  Start-Sleep -Milliseconds 1500
  Check 'a click on the icon mirrors the only phone' ((Get-LastCall) -like '-s|ABC123|*') (Get-LastCall)
  $p = $script:mirrors[-1].Process; $p.Refresh()
  Check 'the mirror window is not hidden along with the console' ($p.MainWindowHandle -ne 0) 'hidden'
  $null = $p.CloseMainWindow(); $p.WaitForExit()
  Watch-Scrcpy
  Check 'closing it is not reported as an error' ($script:balloons.Count -eq 0) $balloons

  Set-Mode 'window'
  Set-Devices 'ABC123 unauthorized transport_id:1'
  Invoke-LeftClick
  Check 'a click with no phone ready says so' ("$balloons" -like '*No device ready*') $balloons

  Set-Devices 'broken'
  Check 'an adb that fails is not reported as no phone' (-not (Get-DeviceSnapshot).AdbOk) 'AdbOk'

  Set-Devices $phone
  Set-Mode 'fail'
  $null = Start-Mirror 'ABC123'
  Wait-Until { $script:balloons.Count }
  Check 'a mirror that fails says why' ("$balloons" -like '*Could not find any ADB device*') $balloons

  Set-Mode 'fail'
  $null = Start-Record 'ABC123'
  Wait-Until { $script:balloons.Count }
  Check 'a recording that fails says why' ("$balloons" -like '*Could not find any ADB device*') $balloons

  Set-Mode 'window'
  $file = Start-Record 'ABC123'
  Start-Sleep -Milliseconds 1500
  Set-Devices $phone $tablet
  Rebuild-Menu (Get-DeviceSnapshot)
  Check 'a second phone does not take away Stop recording' ("$(Get-Entries)" -like '*Stop recording*') (Get-Entries)
  $r = Stop-Record
  Check 'a stopped recording is finished cleanly' (-not $r.Forced -and $r.SizeKB -eq 4) @($r.Forced, $r.SizeKB, $r.Error)
  Rebuild-Menu (Get-DeviceSnapshot)
  $sub = @($menu.Items | Where-Object { $_.Text -like 'Tab S9*' })[0]
  $names = @($sub.DropDownItems | ForEach-Object { $_.Text })
  Check 'every phone gets every action' ("$names" -like '*Mirror*Screenshot now*Screenshot and open*Record*') $names

  Set-Mode 'slow'
  $null = Start-Record 'ABC123'
  Start-Sleep -Milliseconds 300
  $r = Stop-Record
  Check 'stopping before the window opens keeps the file' (-not $r.Forced -and $r.SizeKB -eq 4) @($r.Forced, $r.SizeKB, $r.Error)

  Set-Mode 'unplug'
  $null = Start-Record 'ABC123'
  $tray.Visible = $false    # the phone is gone, so is the icon
  Wait-Until { $script:balloons.Count }
  Check 'a recording that ends by itself is announced' ("$balloons" -like '*Recording saved*') $balloons
  Set-Devices
  Refresh-State
  Check 'and the icon stays while the message is up' ($tray.Visible) 'hidden'
  $script:holdUntil = [datetime]::MinValue
  Refresh-State
  Check 'then goes, with no phone left' (-not $tray.Visible) 'visible'
  $tray.Visible = $true

  Set-Mode 'full'
  $null = Start-Record 'ABC123'
  Wait-Until { $script:balloons.Count }
  Check 'a recording that breaks halfway is not called saved' ("$balloons" -like '*incomplete: No space left*') $balloons

  $trap = Join-Path $env:TEMP 'ran'
  Set-Mode 'window'
  Set-Devices $phone ("x'+(New-Item(`$env:TEMP+'\ran'))+' device model:Evil")
  Rebuild-Menu (Get-DeviceSnapshot)
  $sub = @($menu.Items | Where-Object { $_.Text -like 'Evil*' })[0]
  $sub.DropDownItems[0].PerformClick()
  Start-Sleep -Milliseconds 800
  Check 'a serial number is never run as code' (-not (Test-Path -LiteralPath $trap) -and (Get-LastCall) -like "-s|x'+*") (Get-LastCall)

  $wifi = 'adb-ABC123-x (2)._adb-tls-connect._tcp'
  Set-Devices "$wifi device product:x model:Pixel_9 device:y transport_id:3" 'DEF456                 offline transport_id:4' 'GHI789                 no permissions; see [http://x]'
  $d = @((Get-DeviceSnapshot).Devices)
  Check 'a serial with spaces is read whole' ($d[0].Serial -eq $wifi -and $d[0].State -eq 'device') @($d[0].Serial, $d[0].State)
  Check 'other states are kept' ($d[1].State -eq 'offline' -and $d[2].State -eq 'no permissions') @($d[1].State, $d[2].State)
  $null = Start-Mirror $wifi
  Start-Sleep -Milliseconds 800
  Check 'and reaches scrcpy as one argument' ((Get-LastCall) -like "-s|$wifi|*") (Get-LastCall)
  $null = Start-Mirror 'a"b\'
  Start-Sleep -Milliseconds 800
  Check 'so does one with a quote and a backslash' ((Get-LastCall) -like '-s|a"b\|--stay-awake|*') (Get-LastCall)

  $r = Save-Screenshot 'ABC123'
  Check 'a warning from a two-display phone does not spoil the screenshot' ($r.Saved -and $r.Clipboard) $r.Error
  [IO.File]::WriteAllBytes("$TOOL\shot.bin", $png[0..($png.Length / 2)])
  $r = Save-Screenshot 'ABC123'
  Check 'half a screenshot is refused' (-not $r.Saved) 'saved'

  $script:cmd = ''
  function Start-Process { param($FilePath, $ArgumentList, $WorkingDirectory) $script:cmd = $ArgumentList[-1] }
  Show-ScrcpyLog
  Remove-Item function:Start-Process
  $errors = $null
  $null = [System.Management.Automation.Language.Parser]::ParseInput($cmd, [ref]$null, [ref]$errors)
  Check 'the log window opens from a path with an apostrophe' ($cmd -and -not $errors) @($errors | ForEach-Object { $_.Message })

  # What Scoop installs: a launcher on PATH, the program somewhere else.
  $scoop = "$root\scoop [x]"
  $null = New-Item -ItemType Directory -Force "$root\scoop [x]\shims", "$root\scoop [x]\apps\scrcpy\current"
  Copy-Item -LiteralPath "$root\adb.exe" "$root\scoop [x]\shims\scrcpy.exe"
  foreach ($exe in 'scrcpy.exe', 'adb.exe') { Copy-Item -LiteralPath "$root\adb.exe" "$root\scoop [x]\apps\scrcpy\current\$exe" }
  $env:SCRCPY_HOME = ''; $env:Path = "$scoop\shims;$env:Path"
  $found = @(& $Script -Find)
  Check 'behind a Scoop launcher it finds the program and its adb' ("$found" -eq "$scoop\apps\scrcpy\current\scrcpy.exe $scoop\apps\scrcpy\current\adb.exe") $found
  $env:SCRCPY_HOME = "$scoop\apps\scrcpy\current"
  $found = @(& $Script -Find)
  Check 'SCRCPY_HOME can have square brackets' ($found[0] -eq "$scoop\apps\scrcpy\current\scrcpy.exe") $found
}
catch { $script:failed++; "FAIL  the tests stopped at line $($_.InvocationInfo.ScriptLineNumber): $_" }
finally {
  Get-Process scrcpy -ErrorAction SilentlyContinue | Where-Object { $_.Path -eq $SCRCPY } | Stop-Process -Force
  Start-Sleep -Milliseconds 300
  Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
}
if ($failed) { "$failed failed"; exit 1 }
'all passed'
