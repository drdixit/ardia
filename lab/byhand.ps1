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
foreach ($v in 1, 2) {
  [IO.File]::WriteAllText("$source\ArdiaApp.dll", "app $v"); [IO.File]::WriteAllText("$source\chrome.dll", "engine $v")
  & $iscc /Q "/DSource=$source" "/DOut=$scratch" "/DCpu=v$v" /DAllowed=x64compatible "/DVersion=$v" "/DIcon=$PWD\scripts\windows\engine\inputs\Ardia.ico" "/DUninstallList=$uninstall" /DCompressionLevel=none /DSolidCompressionMode=no /DNoLzmaThreads scripts\windows\installer\Ardia.iss
}
$folder = Join-Path $env:LOCALAPPDATA "Programs\Ardia"
(New-Object -ComObject Shell.Application).MinimizeAll(); Start-Sleep 1
$entry = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\{47A92F18-32B0-4548-A1EF-72C217FE1836}_is1"
function Shot([string]$n) { $a = [Windows.Forms.Screen]::PrimaryScreen.Bounds; $i = [Drawing.Bitmap]::new($a.Width, $a.Height); [Drawing.Graphics]::FromImage($i).CopyFromScreen(0, 0, 0, 0, $i.Size); $i.Save("$Out\$n.png") }
Start-Process "$scratch\Ardia-Setup-v1.exe" -ArgumentList "/VERYSILENT" -Wait
$held = [IO.File]::Open("$folder\chrome.dll", "Open", "Read", "Read")
$p = Start-Process "$scratch\Ardia-Setup-v2.exe" -ArgumentList "/NOCLOSEAPPLICATIONS", "/LOG=$Out\by-hand.log" -PassThru; $null = $p.Handle; Start-Sleep 4
$w = @(Get-Process | Where-Object { $_.MainWindowTitle -like "Setup - Ardia*" }) | Select-Object -First 1
(New-Object -ComObject WScript.Shell).AppActivate($w.Id) | Out-Null; Start-Sleep 1; [Windows.Forms.SendKeys]::SendWait("{ENTER}"); Start-Sleep 12; Shot "by-hand-1"
[Windows.Forms.SendKeys]::SendWait("{ENTER}"); Start-Sleep 4; Shot "by-hand-2"
$ended = $p.WaitForExit(5000); $held.Dispose()
Write-Host "RESULT by hand: ended $ended with $(if ($ended) { $p.ExitCode }); app '$([IO.File]::ReadAllText("$folder\ArdiaApp.dll"))', engine '$([IO.File]::ReadAllText("$folder\chrome.dll"))', registered $((Get-ItemProperty $entry).DisplayVersion)"
if (-not $ended) { Get-Process | Where-Object { $_.Id -eq $w.Id -or $_.Id -eq $p.Id } | Stop-Process -Force }
Start-Process "$folder\unins000.exe" -ArgumentList "/VERYSILENT" -Wait; Start-Sleep 3
Remove-Item -LiteralPath $folder, $scratch -Recurse -Force -ErrorAction SilentlyContinue
