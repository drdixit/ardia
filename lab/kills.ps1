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
& scripts/windows/make-installer.ps1 -Source $app -Out "$env:TEMP\setup-new" -Cpu x64 -Version "0.2.53-nightly.6"
$made["new"] = "$env:TEMP\setup-new\Ardia-Setup-x64.exe"; $made["today"] = $New
[IO.File]::WriteAllText($iss, $text); $New = $made["new"]
Start-Process (Join-Path $folder "unins000.exe") -ArgumentList "/VERYSILENT" -Wait; Start-Sleep 2
Write-Host "RESULT clean old install: exit $(Setup $Old "$Out\old.log")"; Stop-All; $was = Hashes
Write-Host "RESULT files: old $($was.Count), new $($wanted.Count), differ $(@($wanted.Keys | Where-Object { $was[$_] -ne $wanted[$_] }).Count)"

$env:ARDIA_REMOTE_DEBUGGING_PORT = "9333"
function Starts {
  $data = Join-Path $env:TEMP "start-$([guid]::NewGuid().ToString('N'))"; New-Item -ItemType Directory -Path $data | Out-Null
  [IO.File]::WriteAllText("$data\onboarding.json", '{"version":1,"completedAt":1}'); [IO.File]::WriteAllText("$data\telemetry.json", '{"sharing":false,"installId":null,"decidedAt":1,"askDoneAt":1}')
  $env:ARDIA_DATA_DIR = $data
  if (-not (Test-Path -LiteralPath $launcher)) { return "no Ardia.exe" }
  try { Start-Process -FilePath $launcher } catch { return "doesn't start" }
  for ($k = 0; $k -lt 15; $k++) {
    Start-Sleep 1
    try {
      $null = Invoke-RestMethod -Method Put -Uri "http://127.0.0.1:9333/json/new?data:text/html,<title>opened</title>hello" -TimeoutSec 4; Start-Sleep 1
      if (@(Invoke-RestMethod -Uri "http://127.0.0.1:9333/json/list" -TimeoutSec 4 | Where-Object { $_.title -eq "opened" }).Count) { return "starts, new tab loads" }
    } catch { }
  }
  return "no page after 15 s ($(Windows-Of))"
}
function Busy-Disk {
  $code = '$b = [byte[]]::new(8MB); $f = [IO.FileStream]::new("$env:TEMP\busy-$PID.bin", "Create", "Write", "None", 4096, "WriteThrough"); while ($true) { if ($f.Position -gt 1GB) { $f.Position = 0 }; $f.Write($b, 0, $b.Length); $f.Flush($true) }'
  1..3 | ForEach-Object { Start-Process pwsh -ArgumentList "-NoProfile", "-Command", $code -PassThru -WindowStyle Hidden }
}
function At([string]$text, [string]$pattern, [switch]$Last) {
  $l = @($text -split "`r?`n" | Where-Object { $_ -match $pattern }); if (-not $l.Count) { return $null }
  return [datetime]::ParseExact($l[$(if ($Last) { -1 } else { 0 })].Substring(0, 23), "yyyy-MM-dd HH:mm:ss.fff", $null)
}
$from = @{ today = "Dest filename: "; new = "Update: the swap of" }
$to = @{ today = "Installation process succeeded"; new = "Update: all " }
$length = @{}
foreach ($disk in "idle", "busy") {
  $load = @(); if ($disk -eq "busy") { $load = @(Busy-Disk); Start-Sleep 2 }
  foreach ($kind in "today", "new") {
    $null = Setup $Old "$Out\t-back.log"; Stop-All
    $code = Setup $made[$kind] "$Out\time-$kind-$disk.log"; Stop-All; $t = Text-Of "$Out\time-$kind-$disk.log"
    $a = At $t $from[$kind]; $b = At $t $to[$kind]; $copy = At $t "Starting the installation process"
    $changed = if ($kind -eq "today") { (At $t "Dest filename: [^\r\n]*\\chrome_elf\.dll") - (At $t "Dest filename: [^\r\n]*\\Ardia\.build\.json") } else { $b - $a }
    if ($disk -eq "idle") { $length[$kind] = ($b - $copy).TotalMilliseconds }
    Write-Host "RESULT time, $disk disk, $kind`: exit $code, first to last changed file $([int]$changed.TotalMilliseconds) ms, whole copying $([int]($b - $copy).TotalMilliseconds) ms"
  }
  $load | Stop-Process -Force
}
$sum = @{}
foreach ($share in 3, 10, 20, 30, 40, 50, 60, 70, 80, 90, 95, 98, 99) {
  foreach ($kind in "today", "new") {
    $null = Setup $Old "$Out\k-back.log"; Stop-All
    $log = "$Out\kill-$kind-$share.log"
    $p = Start-Process -FilePath $made[$kind] -ArgumentList "/VERYSILENT", "/SUPPRESSMSGBOXES", "/NORESTART", "/LOG=`"$log`"" -PassThru; $null = $p.Handle
    while (-not $p.HasExited -and -not (Text-Of $log).Contains("Starting the installation process")) { Start-Sleep -Milliseconds 5 }
    Start-Sleep -Milliseconds ([int]($length[$kind] * $share / 100))
    Get-CimInstance Win32_Process | Where-Object { $_.ProcessId -eq $p.Id -or $_.Name -like "Ardia-*Setup*" -or $_.Name -eq "_islzma64.exe" } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    Start-Sleep 1; $c = Compare-To (Hashes) $was $wanted
    $state = if ($c.missing.Count -or $c.other.Count) { "BROKEN" } elseif ($c.old.Count -eq 0) { "all new" } elseif ($c.new.Count -eq 0) { "all old" } else { "MIXED" }
    $start = Starts; Stop-All
    $sum["$kind $state"] = 1 + [int]$sum["$kind $state"]
    Write-Host "RESULT kill at $share %, $kind`: $state (new $($c.new -join ' ')); Ardia $start"
  }
}
foreach ($n in 1..6) {
  $null = Setup $Old "$Out\k-back.log"; Stop-All
  $p = Start-Process -FilePath $made["new"] -ArgumentList "/VERYSILENT", "/SUPPRESSMSGBOXES", "/NORESTART", "/LOG=`"$Out\kill-swap-$n.log`"" -PassThru; $null = $p.Handle
  while (-not $p.HasExited -and -not (Test-Path -LiteralPath "$folder\Ardia.update\swap.txt")) { }
  Start-Sleep -Milliseconds (2 * ($n - 1))
  Get-Process -Name "Ardia-*Setup*" -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
  Start-Sleep 1; $c = Compare-To (Hashes) $was $wanted
  $state = if ($c.missing.Count -or $c.other.Count) { "BROKEN" } elseif ($c.old.Count -eq 0) { "all new" } elseif ($c.new.Count -eq 0) { "all old" } else { "MIXED" }
  $start = Starts; Stop-All
  Write-Host "RESULT kill aimed at the swap, try $n`: $state (new $($c.new -join ' ')); Ardia $start"
  $code = Setup $made["new"] "$Out\after-swap-$n.log"; Stop-All; $c = Compare-To (Hashes) $was $wanted
  Write-Host "RESULT   the next setup: exit $code, old $($c.old.Count), missing $($c.missing.Count), other $($c.other.Count)"
}
Write-Host "RESULT kills together: $(@($sum.Keys | Sort-Object | ForEach-Object { "$_ $($sum[$_])" }) -join ', ')"
