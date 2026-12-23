param([string]$Out)
$ErrorActionPreference = "Stop"
. scripts/windows/gpui-layout.ps1
. scripts/windows/inno-compiler.ps1
Add-Type -AssemblyName System.Drawing, System.Windows.Forms
New-Item -ItemType Directory -Force -Path $Out | Out-Null
$scratch = Join-Path $env:TEMP "shot-$([guid]::NewGuid().ToString('N'))"; $source = "$scratch\source"; New-Item -ItemType Directory -Force -Path $source | Out-Null
$iscc = Find-InnoCompiler (Get-InnoCandidates "$scratch\inno") { param($c) Test-InnoCompiler $c $scratch }
Copy-Item C:\Windows\System32\whoami.exe "$source\Ardia.exe"
foreach ($n in "ArdiaApp.dll", "chrome_elf.dll", "chrome.dll") { [IO.File]::WriteAllText("$source\$n", "x") }
$uninstall = "$scratch\u.iss"; Write-UninstallList $source $uninstall
$iss = "scripts\windows\installer\Ardia.iss"; $text = [IO.File]::ReadAllText($iss); if ($text.Split("1260, 4551,").Count -ne 2) { throw "no list of errors" }
foreach ($v in 1, 2) {
  [IO.File]::WriteAllText("$source\ArdiaApp.dll", "app $v"); [IO.File]::WriteAllText("$source\chrome.dll", "engine $v")
  $file = "scripts\windows\installer\Ardia-v$v.iss"; [IO.File]::WriteAllText($file, $(if ($v -eq 2) { $text.Replace("1260, 4551,", "1260, 193,") } else { $text }))
  & $iscc /Q "/DSource=$source" "/DOut=$scratch" "/DCpu=v$v" /DAllowed=x64compatible "/DVersion=$v" "/DIcon=$PWD\scripts\windows\engine\inputs\Ardia.ico" "/DUninstallList=$uninstall" /DCompressionLevel=none /DSolidCompressionMode=no /DNoLzmaThreads $file
  Remove-Item $file
}
$folder = Join-Path $env:LOCALAPPDATA "Programs\Ardia"
(New-Object -ComObject Shell.Application).MinimizeAll(); Start-Sleep 1
$entry = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\{47A92F18-32B0-4548-A1EF-72C217FE1836}_is1"
function Shot([string]$n) { $a = [Windows.Forms.Screen]::PrimaryScreen.Bounds; $i = [Drawing.Bitmap]::new($a.Width, $a.Height); [Drawing.Graphics]::FromImage($i).CopyFromScreen(0, 0, 0, 0, $i.Size); $i.Save("$Out\$n.png") }
foreach ($case in "first", "update") {
  if ($case -eq "update") { Start-Process "$scratch\Ardia-Setup-v1.exe" -ArgumentList "/VERYSILENT" -Wait }
  $p = Start-Process "$scratch\Ardia-Setup-v2.exe" -ArgumentList "/NOCLOSEAPPLICATIONS", "/LOG=$Out\block-$case.log" -PassThru; $null = $p.Handle; Start-Sleep 4
  $w = @(Get-Process | Where-Object { $_.MainWindowTitle -like "Setup - Ardia*" }) | Select-Object -First 1
  (New-Object -ComObject WScript.Shell).AppActivate($w.Id) | Out-Null; Start-Sleep 1
  for ($n = 1; $n -le 7 -and -not $p.HasExited; $n++) { Shot "block-$case-$n"; [Windows.Forms.SendKeys]::SendWait("{ENTER}"); Start-Sleep 4 }
  $ended = $p.WaitForExit(5000)
  $left = @(Get-ChildItem -LiteralPath $folder -Recurse -Force -ErrorAction SilentlyContinue | ForEach-Object { $_.Name }) -join ", "
  Write-Host "RESULT blocked by hand, $case`: ended $ended with $(if ($ended) { $p.ExitCode }) after $($n - 1) times Enter; folder there $(Test-Path $folder) '$left'; app '$(if (Test-Path "$folder\ArdiaApp.dll") { [IO.File]::ReadAllText("$folder\ArdiaApp.dll") })'; registered '$((Get-ItemProperty $entry -ErrorAction SilentlyContinue).DisplayVersion)'"
  if (-not $ended) { Get-Process | Where-Object { $_.Id -eq $w.Id -or $_.Id -eq $p.Id } | Stop-Process -Force }
}
Start-Process "$folder\unins000.exe" -ArgumentList "/VERYSILENT" -Wait; Start-Sleep 3
Remove-Item -LiteralPath $folder, $scratch -Recurse -Force -ErrorAction SilentlyContinue
