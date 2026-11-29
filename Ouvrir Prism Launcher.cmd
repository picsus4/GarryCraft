@echo off
rem Ouvre Prism Launcher (celui de GarryCraft) et met un raccourci "Prism Launcher" sur le Bureau.
set "PRISMDIR=%LOCALAPPDATA%\GarryCraft\prism"
set "PRISMEXE=%LOCALAPPDATA%\GarryCraft\outils\prism-11.1.1\prismlauncher.exe"
if not exist "%PRISMEXE%" (
  echo Prism Launcher introuvable : lance d'abord "Installer GarryCraft".
  pause
  exit /b 1
)
powershell -NoProfile -Command "$q=[char]34; $s=(New-Object -ComObject WScript.Shell).CreateShortcut([Environment]::GetFolderPath('Desktop') + '\Prism Launcher.lnk'); $s.TargetPath=$env:PRISMEXE; $s.Arguments='--dir ' + $q + $env:PRISMDIR + $q; $s.WorkingDirectory=(Split-Path $env:PRISMEXE); $s.IconLocation=$env:PRISMEXE + ',0'; $s.Save()" >nul 2>&1
start "" "%PRISMEXE%" --dir "%PRISMDIR%"
