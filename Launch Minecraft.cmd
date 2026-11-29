@echo off
chcp 65001 >nul
title Minecraft GarryCraft
rem Launches only Minecraft ("GarryCraft" Prism Launcher instance).
set "PRISMDIR=%LOCALAPPDATA%\GarryCraft\prism"
set "PRISMEXE=%LOCALAPPDATA%\GarryCraft\outils\prism-11.1.1\prismlauncher.exe"

rem "Minecraft GarryCraft" desktop shortcut (recreated if it is missing).
set "LNK=%USERPROFILE%\Desktop\Minecraft GarryCraft.lnk"
if not exist "%LNK%" powershell -NoProfile -Command "$s=(New-Object -ComObject WScript.Shell).CreateShortcut($env:LNK); $s.TargetPath='%~f0'; $s.WorkingDirectory='%~dp0'; $s.IconLocation='%PRISMEXE%,0'; $s.Save()" >nul 2>&1

if not exist "%PRISMEXE%" (
  echo Prism Launcher not found: run "Install GarryCraft" first.
  pause
  exit /b 1
)
start "" "%PRISMEXE%" --dir "%PRISMDIR%" --launch GarryCraft
