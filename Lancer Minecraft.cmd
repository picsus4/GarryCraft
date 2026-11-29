@echo off
chcp 65001 >nul
title Minecraft GarryCraft
rem Lance seulement Minecraft (instance "GarryCraft" de Prism Launcher).
set "PRISMDIR=%LOCALAPPDATA%\GarryCraft\prism"
set "PRISMEXE=%LOCALAPPDATA%\GarryCraft\outils\prism-11.1.1\prismlauncher.exe"

rem Raccourci "Minecraft GarryCraft" sur le bureau (recree s'il a disparu).
set "LNK=%USERPROFILE%\Desktop\Minecraft GarryCraft.lnk"
if not exist "%LNK%" powershell -NoProfile -Command "$s=(New-Object -ComObject WScript.Shell).CreateShortcut($env:LNK); $s.TargetPath='%~f0'; $s.WorkingDirectory='%~dp0'; $s.IconLocation='%PRISMEXE%,0'; $s.Save()" >nul 2>&1

if not exist "%PRISMEXE%" (
  echo Prism Launcher introuvable : lance d'abord "Installer GarryCraft".
  pause
  exit /b 1
)
start "" "%PRISMEXE%" --dir "%PRISMDIR%" --launch GarryCraft
