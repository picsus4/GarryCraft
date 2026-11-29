@echo off
chcp 65001 >nul
title GarryCraft
rem Lance GarryCraft : Minecraft (instance "GarryCraft" de Prism Launcher) puis Garry's Mod.
set "PRISMDIR=%LOCALAPPDATA%\GarryCraft\prism"
set "PRISMEXE=%LOCALAPPDATA%\GarryCraft\outils\prism-11.1.1\prismlauncher.exe"

rem Raccourci "GarryCraft" sur le bureau (cree une seule fois).
set "LNK=%USERPROFILE%\Desktop\GarryCraft.lnk"
if not exist "%LNK%" powershell -NoProfile -Command "$s=(New-Object -ComObject WScript.Shell).CreateShortcut($env:LNK); $s.TargetPath='%~f0'; $s.WorkingDirectory='%~dp0'; $s.IconLocation='%PRISMEXE%,0'; $s.Save()" >nul 2>&1

if not exist "%PRISMEXE%" (
  echo Prism Launcher introuvable : lance d'abord "Installer GarryCraft".
  pause
  exit /b 1
)
echo Lancement de Minecraft (instance GarryCraft)...
start "" "%PRISMEXE%" --dir "%PRISMDIR%" --launch GarryCraft
echo Lancement de Garry's Mod (gm_flatgrass)...
start "" "steam://run/4000//+map gm_flatgrass/"
echo.
echo C'est parti ! Entre dans ton monde Minecraft, GMod suivra tout seul.
timeout /t 5 >nul
