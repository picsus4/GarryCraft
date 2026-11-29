@echo off
rem Opens Prism Launcher (the GarryCraft one) and puts a "Prism Launcher" shortcut on the desktop.
set "PRISMDIR=%LOCALAPPDATA%\GarryCraft\prism"
set "PRISMEXE=%LOCALAPPDATA%\GarryCraft\outils\prism-11.1.1\prismlauncher.exe"
if not exist "%PRISMEXE%" (
  echo Prism Launcher not found: run "Install GarryCraft" first.
  pause
  exit /b 1
)
powershell -NoProfile -Command "$q=[char]34; $s=(New-Object -ComObject WScript.Shell).CreateShortcut([Environment]::GetFolderPath('Desktop') + '\Prism Launcher.lnk'); $s.TargetPath=$env:PRISMEXE; $s.Arguments='--dir ' + $q + $env:PRISMDIR + $q; $s.WorkingDirectory=(Split-Path $env:PRISMEXE); $s.IconLocation=$env:PRISMEXE + ',0'; $s.Save()" >nul 2>&1
start "" "%PRISMEXE%" --dir "%PRISMDIR%"
