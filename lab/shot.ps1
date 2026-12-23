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
$text = [IO.File]::ReadAllText("scripts\windows\installer\Ardia.iss")
$line = "    if UpdatesAnInstall then`n      Result := 'Ardia needs"
if ($text.Split($line).Count -ne 2) { throw "no place for the picture's numbers" }
[IO.File]::WriteAllText("$scratch\shot.iss", $text.Replace($line, "    FreeBytes := 125829120;`n$line").Replace("(FreeBytes div 1048576 < {#NeededMB})", "(FreeBytes > 0)"))
& $iscc /Q "/DSource=$source" "/DOut=$scratch" /DCpu=shot /DAllowed=x64compatible "/DVersion=0.2.53" "/DIcon=$PWD\scripts\windows\engine\inputs\Ardia.ico" /DNeededMB=700 /DCompressionLevel=none /DSolidCompressionMode=no /DNoLzmaThreads "$scratch\shot.iss"
$folder = Join-Path $env:LOCALAPPDATA "Programs\Ardia"
(New-Object -ComObject Shell.Application).MinimizeAll(); Start-Sleep 1
foreach ($case in "install", "update") {
  if ($case -eq "update") { New-Item -ItemType Directory -Force -Path $folder | Out-Null; [IO.File]::WriteAllText("$folder\ArdiaApp.dll", "old") }
  $p = Start-Process -FilePath "$scratch\Ardia-Setup-shot.exe" -PassThru; Start-Sleep 4
  $w = @(Get-Process | Where-Object { $_.MainWindowTitle -like "*Ardia*" }) | Select-Object -First 1
  (New-Object -ComObject WScript.Shell).AppActivate($w.Id) | Out-Null; Start-Sleep 1
  [Windows.Forms.SendKeys]::SendWait("{ENTER}"); Start-Sleep 5
  $a = [Windows.Forms.Screen]::PrimaryScreen.Bounds; $i = [Drawing.Bitmap]::new($a.Width, $a.Height); [Drawing.Graphics]::FromImage($i).CopyFromScreen(0, 0, 0, 0, $i.Size); $i.Save("$Out\disk-$case.png")
  Get-Process | Where-Object { $_.Id -eq $w.Id -or $_.Id -eq $p.Id } | Stop-Process -Force -ErrorAction SilentlyContinue
}
Remove-Item -LiteralPath $folder, $scratch -Recurse -Force -ErrorAction SilentlyContinue
