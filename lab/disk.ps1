param([string]$Base, [string]$Dll, [string]$Out)
$ErrorActionPreference = "Stop"
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
New-Item -ItemType Directory -Force $Out | Out-Null
$app = Join-Path $env:LOCALAPPDATA "Programs\Ardia"; $lab = Join-Path $env:USERPROFILE "lab-disk"; $data = "$lab\data"; $updates = "$data\Updates"
New-Item -ItemType Directory -Force $updates | Out-Null
(New-Object -ComObject Shell.Application).MinimizeAll()
$p = Start-Process $Base -ArgumentList "/VERYSILENT", "/SUPPRESSMSGBOXES", "/NORESTART" -PassThru; $null = $p.Handle; $p.WaitForExit()
$copy = "$lab\new"; Copy-Item $app $copy -Recurse; Get-ChildItem $copy -File | Where-Object { $_.Name -like "unins*" -or $_.Name -in "Ardia.ico", "debug.log" -or $_.Name -like "ardia-*-files.txt" } | Remove-Item
& scripts/windows/make-installer.ps1 -Source $copy -Out "$lab\setup" -Cpu x64 -Version "0.2.53-nightly.7" -FastCompression | ForEach-Object { if ("$_" -match "disk space") { Write-Host "RESULT $_" } }
$setup = "$updates\Ardia-Setup-60000.exe"; Move-Item "$lab\setup\Ardia-Setup-x64.exe" $setup
Copy-Item $Dll "$app\ArdiaApp.dll" -Force
[IO.File]::WriteAllText("$data\onboarding.json", '{"version":1,"completedAt":1}'); [IO.File]::WriteAllText("$data\telemetry.json", '{"sharing":false,"installId":null,"decidedAt":1,"askDoneAt":1}')
$before = @{}; Get-ChildItem $app -Recurse -File | ForEach-Object { $before[$_.FullName] = (Get-FileHash $_.FullName).Hash }
$env:ARDIA_DATA_DIR = $data
$drive = $app.Substring(0, 2)
$fill = "$drive\ardia-fill.bin"; $free = (Get-PSDrive $drive.Substring(0, 1)).Free
& fsutil file createnew $fill ($free - 300MB) | Out-Null
Write-Host "RESULT free on $drive before the update: $([int]((Get-PSDrive $drive.Substring(0, 1)).Free / 1MB)) MB"
try {
  $p = Start-Process $setup -ArgumentList "/VERYSILENT", "/SUPPRESSMSGBOXES", "/NORESTART", "/relaunch=1", "/LOG=$Out\disk.log" -PassThru; $null = $p.Handle; $null = $p.WaitForExit(120000)
  Write-Host "RESULT full disk, silent update: exit $($p.ExitCode), note '$(if (Test-Path "$setup.blocked") { [IO.File]::ReadAllText("$setup.blocked") } else { 'already read' })'"
  foreach ($n in 1..4) { Start-Sleep 3; $a = [Windows.Forms.Screen]::PrimaryScreen.Bounds; $i = [Drawing.Bitmap]::new($a.Width, $a.Height); [Drawing.Graphics]::FromImage($i).CopyFromScreen(0, 0, 0, 0, $i.Size); $m = [IO.MemoryStream]::new(); $i.Save($m, [Drawing.Imaging.ImageFormat]::Png); [IO.File]::WriteAllBytes("$Out\full-disk-app-$n.png", $m.ToArray()) }
  Write-Host "RESULT Ardia runs: $(@(Get-Process Ardia -ErrorAction SilentlyContinue).Count) processes; free now $([int]((Get-PSDrive $drive.Substring(0, 1)).Free / 1MB)) MB"
} finally { Remove-Item -LiteralPath $fill -Force }
Get-Process Ardia -ErrorAction SilentlyContinue | Stop-Process -Force; Start-Sleep 2
$wrong = @($before.Keys | Where-Object { -not (Test-Path -LiteralPath $_) -or (Get-FileHash $_).Hash -ne $before[$_] }); Write-Host "RESULT files changed by the refused update: $($wrong.Count) $($wrong | Select-Object -First 3)"
Get-Content "$Out\disk.log" | Where-Object { $_ -match "free disk space" } | Select-Object -First 1 | ForEach-Object { Write-Host "RESULT setup's log: $($_.Substring(26))" }
