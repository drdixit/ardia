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
$lab = Join-Path $env:USERPROFILE "lab-2569"; New-Item -ItemType Directory -Force -Path $lab | Out-Null
$app = Join-Path $lab "ArdiaNew"; Copy-Item $folder $app -Recurse; Get-ChildItem $app -File | Where-Object { $_.Name -like "unins*" -or $_.Name -in "Ardia.ico", "debug.log" -or $_.Name -like "ardia-*-files.txt" } | Remove-Item
$iss = "scripts\windows\installer\Ardia.iss"; $text = [IO.File]::ReadAllText($iss); $step = "        Replaced := Replaced + 1"
if ($text.Split($step).Count -ne 2) { throw "no swap step" }
$made = @{ today = $New }
foreach ($pause in 0, 1, 2, 3) {
  $body = if ($pause -eq 3) { $text.Replace($step, "      begin`r`n$step;`r`n        if Replaced = 2 then begin Log('test pause'); Sleep(20000); end;`r`n      end").Replace("    LeaveOutUnchanged(Names);`n", "") } elseif ($pause) { $text.Replace($step, "      begin`r`n$step;`r`n        if Replaced = $pause then begin Log('test pause'); Sleep(20000); end;`r`n      end") } else { $text }
  [IO.File]::WriteAllText($iss, $body)
  & scripts/windows/make-installer.ps1 -Source $app -Out "$lab\setup-$pause" -Cpu x64 -Version "0.2.53-nightly.6" -FastCompression:([bool]$pause) | ForEach-Object { if ("$_" -match "disk space") { Write-Host "RESULT $_" } }
  $made[$(if ($pause) { "pause$pause" } else { "new" })] = "$lab\setup-$pause\Ardia-Setup-x64.exe"
}
[IO.File]::WriteAllText($iss, $text); $New = $made["new"]
Start-Process (Join-Path $folder "unins000.exe") -ArgumentList "/VERYSILENT" -Wait; Start-Sleep 2
Write-Host "RESULT clean old install: exit $(Setup $Old "$Out\old.log")"; Stop-All; $was = Hashes
Write-Host "RESULT files: old $($was.Count), new $($wanted.Count), differ $(@($wanted.Keys | Where-Object { $was[$_] -ne $wanted[$_] }).Count)"


[IO.File]::WriteAllText("$lab\page.py", @"
import http.server
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        t = self.path[1:]
        b = ('<title>' + t + '</title><h1>' + t + '</h1>').encode()
        self.send_response(200); self.send_header('Content-Type', 'text/html'); self.send_header('Content-Length', str(len(b))); self.end_headers(); self.wfile.write(b)
    def log_message(self, *a): pass
http.server.ThreadingHTTPServer(('127.0.0.1', 8931), H).serve_forever()
"@)
$server = Start-Process python -ArgumentList "$lab\page.py" -PassThru -WindowStyle Hidden
$env:ARDIA_REMOTE_DEBUGGING_PORT = "9333"
Add-Type @"
using System; using System.Text; using System.Collections.Generic; using System.Runtime.InteropServices;
public class Tops { delegate bool P(IntPtr h, IntPtr l); [DllImport("user32.dll")] static extern bool EnumWindows(P p, IntPtr l); [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern int GetWindowText(IntPtr h, StringBuilder s, int n); [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h); [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out int p);
  public static string[] Of(int[] pids) { var all = new List<string>(); EnumWindows((h, l) => { int p; GetWindowThreadProcessId(h, out p); if (IsWindowVisible(h) && Array.IndexOf(pids, p) >= 0) { var s = new StringBuilder(300); GetWindowText(h, s, 300); all.Add(s.ToString()); } return true; }, IntPtr.Zero); return all.ToArray(); } }
"@
function Titles { return [Tops]::Of([int[]]@(Get-Process -Name Ardia -ErrorAction SilentlyContinue | ForEach-Object Id)) }
function New-Data {
  $data = Join-Path $lab "data-$([guid]::NewGuid().ToString('N'))"; New-Item -ItemType Directory -Path $data | Out-Null
  [IO.File]::WriteAllText("$data\onboarding.json", '{"version":1,"completedAt":1}'); [IO.File]::WriteAllText("$data\telemetry.json", '{"sharing":false,"installId":null,"decidedAt":1,"askDoneAt":1}')
  $env:ARDIA_DATA_DIR = $data
}
function Loads([string]$title, [int]$seconds) {
  $until = (Get-Date).AddSeconds($seconds)
  while ((Get-Date) -lt $until) {
    if (@(Titles | Where-Object { $_ -eq $title -or $_.StartsWith("$title ") }).Count) { return $true }
    try { if (@(Invoke-RestMethod -Uri "http://127.0.0.1:9333/json/list" -TimeoutSec 3 | ForEach-Object { $_ } | Where-Object { $_.title -eq $title }).Count) { return $true } } catch { }
    Start-Sleep -Milliseconds 300
  }
  return $false
}
function Starts {
  New-Data
  Start-Process -FilePath $launcher -ArgumentList "http://127.0.0.1:8931/first" -ErrorAction SilentlyContinue
  if (-not (Loads "first" 25)) { return "DOESN'T LOAD A PAGE (window '$(Windows-Of)', $(@(Get-Process -Name Ardia -ErrorAction SilentlyContinue).Count) processes)" }
  Start-Process -FilePath $launcher -ArgumentList "http://127.0.0.1:8931/second" -ErrorAction SilentlyContinue
  if (-not (Loads "second" 10)) { return "loads one page, but NOT A SECOND" }
  return "starts and loads two pages"
}
function State { $c = Compare-To (Hashes) $was $wanted; $s = if ($c.missing.Count -or $c.other.Count) { "BROKEN ($(@($c.missing + $c.other | Select-Object -First 3) -join ' '), $($c.missing.Count + $c.other.Count) files)" } elseif ($c.old.Count -eq 0) { "all new" } elseif ($c.new.Count -eq 0) { "all old" } else { "MIXED (new: $($c.new -join ' '))" }; return $s }
function Launch-Setup([string]$kind, [string]$log, [string[]]$more = @()) { $p = Start-Process -FilePath $made[$kind] -ArgumentList (@("/VERYSILENT", "/SUPPRESSMSGBOXES", "/NORESTART", "/LOG=`"$log`"") + $more) -PassThru; $null = $p.Handle; return $p }
function Kill-Setup { Get-CimInstance Win32_Process | Where-Object { $_.Name -like "Ardia-*Setup*" -or $_.Name -eq "_islzma64.exe" } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue } }
function Back { $null = Setup $Old "$Out\r-back.log"; Stop-All; $s = Compare-To (Hashes) $wanted $was; if ($s.old.Count -or $s.other.Count -or $s.missing.Count) { Write-Host "RESULT going back left $($s.old.Count) newer, $($s.other.Count + $s.missing.Count) wrong files" } }

foreach ($kind in "today", "new") {
  Back; $clock = [Diagnostics.Stopwatch]::StartNew(); $p = Launch-Setup $kind "$Out\r-$kind.log"; $p.WaitForExit(); $took = $clock.ElapsedMilliseconds; Stop-All
  Write-Host "RESULT whole update, $kind`: exit $($p.ExitCode), $took ms, $(State); $(Starts)"; Stop-All
}
Back; New-Data; $log = "$Out\r-after-swap.log"; $p = Launch-Setup "new" $log
while (-not $p.HasExited -and -not (Text-Of $log).Contains("new files are in place")) { Start-Sleep -Milliseconds 5 }
Start-Process -FilePath $launcher -ArgumentList "http://127.0.0.1:8931/first"; $one = Loads "first" 20; $null = $p.WaitForExit(60000)
Start-Process -FilePath $launcher -ArgumentList "http://127.0.0.1:8931/second"; $two = Loads "second" 12; Stop-All
Write-Host "RESULT Ardia opened right after the swap: page loads $one; setup ends with $($p.ExitCode), $(State); a new page after that loads $two"
foreach ($pause in 1, 2, 3) {
  Back; New-Data; $log = "$Out\r-open-$pause.log"; $p = Launch-Setup "pause$pause" $log @("/relaunch=1")
  while (-not $p.HasExited -and -not (Text-Of $log).Contains("test pause")) { Start-Sleep -Milliseconds 20 }
  Start-Process -FilePath $launcher -ArgumentList "http://127.0.0.1:8931/first"; $one = Loads "first" 15
  $null = $p.WaitForExit(120000); Start-Sleep 2; Start-Process -FilePath $launcher -ArgumentList "http://127.0.0.1:8931/second"; $two = Loads "second" 12; Shot "open-in-swap-$pause"; Copy-Item (Join-Path $env:ARDIA_DATA_DIR "Logs") "$Out\logs-open-$pause" -Recurse -ErrorAction SilentlyContinue; Stop-All
  Write-Host "RESULT Ardia opened in the swap after $pause files: page loads $one; setup ends with $($p.ExitCode), $(State); a new page after that loads $two; then Ardia $(Starts)"; Stop-All
}
Back; $log = "$Out\r-all.log"; $p = Launch-Setup "pause3" $log; $p.WaitForExit(); Stop-All
$lines = @((Text-Of $log) -split "`r?`n" | Where-Object { $_ -match "the swap of|are in place" } | ForEach-Object { [datetime]::ParseExact($_.Substring(0, 23), "yyyy-MM-dd HH:mm:ss.fff", $null) })
Write-Host "RESULT every file swapped, nobody opens Ardia: exit $($p.ExitCode), $(State), swap took $([int]($lines[-1] - $lines[0]).TotalMilliseconds - 20000) ms without the pause"
Back; $p = Launch-Setup "new" "$Out\r-last.log"; $p.WaitForExit(); Stop-All; Write-Host "RESULT last update: exit $($p.ExitCode), $(State)"
Start-Process (Join-Path $folder "unins000.exe") -ArgumentList "/VERYSILENT", "/SUPPRESSMSGBOXES" -Wait; Start-Sleep 5
Write-Host "RESULT uninstall leaves: '$(@(Get-ChildItem -LiteralPath $folder -Recurse -Force -ErrorAction SilentlyContinue | Select-Object -First 6 | ForEach-Object { $_.FullName.Substring($folder.Length) }) -join ', ')'"
$server | Stop-Process -Force
