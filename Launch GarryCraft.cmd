@echo off
chcp 65001 >nul
title GarryCraft
rem Launches GarryCraft: Minecraft ("GarryCraft" Prism Launcher instance), then Garry's Mod.
set "PRISMDIR=%LOCALAPPDATA%\GarryCraft\prism"
set "PRISMEXE=%LOCALAPPDATA%\GarryCraft\outils\prism-11.1.1\prismlauncher.exe"

rem "GarryCraft" desktop shortcut (created only once).
set "LNK=%USERPROFILE%\Desktop\GarryCraft.lnk"
if not exist "%LNK%" powershell -NoProfile -Command "$s=(New-Object -ComObject WScript.Shell).CreateShortcut($env:LNK); $s.TargetPath='%~f0'; $s.WorkingDirectory='%~dp0'; $s.IconLocation='%PRISMEXE%,0'; $s.Save()" >nul 2>&1

if not exist "%PRISMEXE%" (
  echo Prism Launcher not found: run "Install GarryCraft" first.
  pause
  exit /b 1
)
echo Launching Minecraft (GarryCraft instance)...
start "" "%PRISMEXE%" --dir "%PRISMDIR%" --launch GarryCraft
echo Launching Garry's Mod (gm_flatgrass)...
start "" "steam://run/4000//+map gm_flatgrass/"
echo.
echo Here we go! Join your Minecraft world, GMod will follow by itself.
timeout /t 5 >nul
