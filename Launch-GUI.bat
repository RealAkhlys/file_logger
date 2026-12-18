@echo off
title InstallTrace Launcher
powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "%~dp0InstallTrace-GUI.ps1"
