param([string]$Old, [string]$New, [string]$Out, [string]$Cases = "")
$ErrorActionPreference = "Stop"
Add-Type -AssemblyName System.Drawing, System.Windows.Forms
New-Item -ItemType Directory -Force -Path $Out | Out-Null
$folder = Join-Path $env:LOCALAPPDATA "Programs\Ardia"
$launcher = Join-Path $folder "Ardia.exe"
function Setup([string]$exe, [string]$log) {
  $p = Start-Process -FilePath $exe -ArgumentList "/VERYSILENT", "/SUPPRESSMSGBOXES", "/NORESTART", "/LOG=`"$log`"" -PassThru
  $null = $p.Handle; if (-not $p.WaitForExit(300000)) { throw "setup hangs" }; return $p.ExitCode
}
function Stop-All {
  $until = (Get-Date).AddSeconds(30)
  do {
    $all = @(Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.Path -and $_.Path.StartsWith("$folder\", [StringComparison]::OrdinalIgnoreCase) })
    $all | Stop-Process -Force -ErrorAction SilentlyContinue; Start-Sleep -Milliseconds 300
  } while ($all.Count -and (Get-Date) -lt $until)
}
function Hashes {
  $map = @{}
  Get-ChildItem -LiteralPath $folder -Recurse -File | Where-Object { $_.Name -notlike "unins*" -and $_.Name -ne "debug.log" } | ForEach-Object {
    $map[$_.FullName.Substring($folder.Length + 1)] = $(for ($k = 0; $k -lt 20; $k++) { $h = (Get-FileHash -LiteralPath $_.FullName -ErrorAction SilentlyContinue).Hash; if ($h) { break }; Start-Sleep -Milliseconds 250 }; if ($h) { $h } else { "unreadable" })
  }
  return $map
}
function Shot([string]$name) {
  $area = [Windows.Forms.Screen]::PrimaryScreen.Bounds; $i = [Drawing.Bitmap]::new($area.Width, $area.Height)
  [Drawing.Graphics]::FromImage($i).CopyFromScreen(0, 0, 0, 0, $i.Size); $i.Save((Join-Path $Out "$name.png"))
}
function Windows-Of { @(Get-Process | Where-Object { $_.MainWindowTitle -and $_.Path -and $_.Path.StartsWith("$folder\", [StringComparison]::OrdinalIgnoreCase) } | ForEach-Object { $_.MainWindowTitle }) -join " | " }
function Text-Of([string]$log) {
  try { $f = [IO.File]::Open($log, "Open", "Read", "ReadWrite, Delete"); $r = [IO.StreamReader]::new($f); $t = $r.ReadToEnd(); $r.Dispose(); return $t } catch { return "" }
}
function Compare-To($now, $was, $wanted) {
  $c = @{ old = @(); new = @(); same = 0; other = @(); missing = @() }
  foreach ($n in (@($was.Keys) + @($wanted.Keys) | Sort-Object -Unique)) {
    $h = $now[$n]
    if ($was[$n] -and $was[$n] -eq $wanted[$n]) { if ($h -eq $was[$n]) { $c.same++ } else { $c.other += $n } }
    elseif (-not $h) { if ($wanted[$n]) { $c.missing += $n } }
    elseif ($h -eq $wanted[$n]) { $c.new += $n } elseif ($h -eq $was[$n]) { $c.old += $n } else { $c.other += $n }
  }
  return $c
}
(New-Object -ComObject Shell.Application).MinimizeAll()
Write-Host "RESULT clean new install: exit $(Setup $New "$Out\new.log")"; Stop-All; $wanted = Hashes
$app = Join-Path $env:TEMP "ArdiaNew"; Copy-Item $folder $app -Recurse; Get-ChildItem $app -File | Where-Object { $_.Name -like "unins*" -or $_.Name -in "Ardia.ico", "debug.log" -or $_.Name -like "ardia-*-files.txt" } | Remove-Item
$iss = "scripts\windows\installer\Ardia.iss"; $text = [IO.File]::ReadAllText($iss); $step = "        Replaced := Replaced + 1"
if ($text.Split($step).Count -ne 2) { throw "no swap step" }
$made = @{}
foreach ($pause in 0, 1, 2) {
  $body = if ($pause) { $text.Replace($step, "      begin`r`n$step;`r`n        if Replaced = $pause then begin Log('test pause'); Sleep(25000); end;`r`n      end") } else { $text }
  [IO.File]::WriteAllText($iss, $body)
  & scripts/windows/make-installer.ps1 -Source $app -Out "$env:TEMP\ardia-main-setup-$pause" -Cpu x64 -Version "0.2.53-nightly.6" -FastCompression:([bool]$pause)
  $made[$pause] = "$env:TEMP\ardia-main-setup-$pause\Ardia-Setup-x64.exe"
}
[IO.File]::WriteAllText($iss, $text); $New = $made[0]
Start-Process (Join-Path $folder "unins000.exe") -ArgumentList "/VERYSILENT" -Wait; Start-Sleep 2
Write-Host "RESULT clean old install: exit $(Setup $Old "$Out\old.log")"; Stop-All; $was = Hashes
Write-Host "RESULT files: old $($was.Count), new $($wanted.Count), differ $(@($wanted.Keys | Where-Object { $was[$_] -ne $wanted[$_] }).Count)"
$chrome = { param($t) $t -match "Dest filename: [^\r\n]*\\chrome\.dll" }
$swapping = Join-Path $folder "Ardia.update\swap.txt"
$moments = [ordered]@{
  "nobody opens Ardia" = @{ Do = "" }
  "Ardia opened during the check" = @{ Do = "open"; When = { param($t) $t.Contains("Extracting temporary file") } }
  "Ardia opened while chrome.dll is unpacked" = @{ Do = "open"; When = $chrome }
  "Ardia opened with only ArdiaApp.dll swapped" = @{ Do = "open"; Setup = 1; When = { param($t) $t.Contains("test pause") } }
  "Ardia opened with both libraries swapped" = @{ Do = "open"; Setup = 2; When = { param($t) $t.Contains("test pause") } }
  "another program holds chrome.dll" = @{ Do = "hold"; When = $chrome }
  "killed while chrome.dll is unpacked" = @{ Do = "kill"; When = $chrome }
  "killed with only ArdiaApp.dll swapped" = @{ Do = "kill"; Setup = 1; When = { param($t) $t.Contains("test pause") } }
  "killed with both libraries swapped" = @{ Do = "kill"; Setup = 2; When = { param($t) $t.Contains("test pause") } }
}
$n = 0
foreach ($name in $moments.Keys) {
  $n++; Stop-All
  if ($n -gt 1) { $code = Setup $Old "$Out\all-back-$n.log"; Stop-All; $back = Compare-To (Hashes) $wanted $was; if ($back.old.Count -or $back.other.Count) { Write-Host "NOTE going back left $($back.old.Count) newer files, exit $code" } }
  $data = Join-Path $env:TEMP "mix-$n-$([guid]::NewGuid().ToString('N'))"; New-Item -ItemType Directory -Path $data | Out-Null
  $env:ARDIA_DATA_DIR = $data; $env:ARDIA_REMOTE_DEBUGGING_PORT = "9333"
  [IO.File]::WriteAllText("$data\onboarding.json", '{"version":1,"completedAt":1}'); [IO.File]::WriteAllText("$data\telemetry.json", '{"sharing":false,"installId":null,"decidedAt":1,"askDoneAt":1}')
  $log = "$Out\all-$n.log"
  $clock = [Diagnostics.Stopwatch]::StartNew()
  $p = Start-Process -FilePath $made[[int]$moments[$name].Setup] -ArgumentList "/VERYSILENT", "/SUPPRESSMSGBOXES", "/NORESTART", "/relaunch=1", "/LOG=`"$log`"" -PassThru; $null = $p.Handle
  $opened = $null; $when = -1
  $held = $null; $do = $moments[$name].Do
  if ($do) {
    while (-not $p.HasExited) { if (& $moments[$name].When (Text-Of $log)) {
      if ($do -eq "open") { $opened = Start-Process -FilePath $launcher -PassThru -ErrorAction SilentlyContinue }
      if ($do -eq "hold") { $held = [IO.File]::Open((Join-Path $folder "chrome.dll"), "Open", "Read", "Read") }
      if ($do -eq "kill") { if ($name -like "*unpacked*") { Start-Sleep 2 }; Get-CimInstance Win32_Process | Where-Object { $_.ProcessId -eq $p.Id -or $_.ParentProcessId -eq $p.Id -or $_.Name -like "Ardia-*Setup*" -or $_.Name -eq "_islzma64.exe" } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue } }
      $when = $clock.ElapsedMilliseconds; break }; Start-Sleep -Milliseconds 5 }
  }
  $ended = $p.WaitForExit(180000); $took = $clock.ElapsedMilliseconds
  if ($held) { $held.Dispose() }
  Start-Sleep 6; Shot "all-$n-after"
  $tab = "not tried"
  if ($do -eq "open") {
    $tab = "failed"
    for ($k = 0; $k -lt 20 -and $tab -eq "failed"; $k++) {
      try {
        $made = Invoke-RestMethod -Method Put -Uri "http://127.0.0.1:9333/json/new?data:text/html,<title>swapped</title>hello" -TimeoutSec 5
        Start-Sleep 2; $seen = Invoke-RestMethod -Uri "http://127.0.0.1:9333/json/list" -TimeoutSec 5
        if (@($seen | Where-Object { $_.title -eq "swapped" }).Count) { $tab = "loads" }
      } catch { Start-Sleep 1 }
    }
  }
  $title = Windows-Of; $running = @(Get-Process -Name Ardia -ErrorAction SilentlyContinue | Where-Object { $_.Path -eq $launcher }).Count
  Stop-All; $c = Compare-To (Hashes) $was $wanted
  $state = if ($c.old.Count -eq 0 -and $c.missing.Count -eq 0) { "all new" } elseif ($c.new.Count -eq 0) { "all old" } else { "MIXED" }
  Write-Host "RESULT [$name] opened at $when ms, setup ended after $took ms ($ended) with $($p.ExitCode): $state, new $($c.new.Count), old $($c.old.Count), missing $($c.missing.Count), other $($c.other.Count); afterwards windows '$title', $running processes, new tab $tab"
  if ($c.other.Count) { Write-Host "RESULT   other: $(@($c.other | Select-Object -First 5) -join ', ')" }
  Write-Host "RESULT   staging left: $(@(Get-ChildItem (Join-Path $folder 'Ardia.update') -Recurse -File -ErrorAction SilentlyContinue).Count) files; $(@((Text-Of $log) -split "`r?`n" | Where-Object { $_ -match 'Update: ' } | Select-Object -Last 4 | ForEach-Object { $_.Substring(11) }) -join ' / ')"
  $t = Text-Of $log; $lines = $t -split "`r?`n"
  $at = { param($p) $l = $lines | Where-Object { $_ -match $p } | Select-Object -First 1; if ($l) { $l.Substring(11, 12) } else { "never" } }
  Write-Host "RESULT   setup's clock: start $(& $at 'Setup version'), check $(& $at 'Extracting temporary'), copying $(& $at 'Starting the installation'), chrome.dll $(& $at 'Dest filename.*\\chrome\.dll'), next $(& $at 'Dest filename.*\\chrome_elf\.dll')"
  Write-Host "RESULT   left behind: $(@(Get-ChildItem $folder -Recurse -File | Where-Object { $_.Name -like 'is-*.tmp' } | ForEach-Object { $_.Name }) -join ', ')"
  if ($state -eq "MIXED" -or $do -eq "kill") {
    $key = "Ardia.exe", "ArdiaApp.dll", "chrome.dll", "chrome_elf.dll", "resources.pak", "Ardia.build.json", "ArdiaChrome.dll"
    Write-Host "RESULT   key files: $(@($key | Where-Object { $wanted[$_] } | ForEach-Object { "$_ $(if ($c.new -contains $_) { 'new' } elseif ($c.old -contains $_) { 'old' } elseif ($c.missing -contains $_) { 'missing' } else { 'same' })" }) -join ', ')"
    Write-Host "RESULT   setup says: $(@((Text-Of $log) -split "`r?`n" | Where-Object { $_ -match 'DeleteFile|error|Abort|in use|cannot|rolling|failed' } | Select-Object -Last 5 | ForEach-Object { $_.Substring([Math]::Min(26, $_.Length)) }) -join ' / ')"
    Start-Process -FilePath $launcher; Start-Sleep 10; Shot "all-$n-next-start"
    Write-Host "RESULT   next start: windows '$(Windows-Of)', $(@(Get-Process -Name Ardia -ErrorAction SilentlyContinue).Count) processes"
    Stop-All
    $code = Setup $New "$Out\all-$n-again.log"; Stop-All; $a = Compare-To (Hashes) $was $wanted
    Write-Host "RESULT   the same update once more: exit $code, still old $($a.old.Count), missing $($a.missing.Count)"
  }
}
$last = Setup $New "$Out\all-last.log"; Stop-All; $c = Compare-To (Hashes) $was $wanted
Write-Host "RESULT final update: exit $last, old $($c.old.Count), missing $($c.missing.Count), other $($c.other.Count)"
Start-Process (Join-Path $folder "unins000.exe") -ArgumentList "/VERYSILENT", "/SUPPRESSMSGBOXES" -Wait; Start-Sleep 5
Write-Host "RESULT uninstall leaves: $(@(Get-ChildItem -LiteralPath $folder -Recurse -Force -ErrorAction SilentlyContinue | Select-Object -First 6 | ForEach-Object { $_.FullName.Substring($folder.Length) }) -join ', ')"
