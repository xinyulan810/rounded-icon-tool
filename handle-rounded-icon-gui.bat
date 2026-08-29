@echo off
rem Rounded icon tool launcher (GUI drag & drop mode)
rem Drag .lnk / .url / .exe / .dll / .ico / .png onto the window
powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File "%~dp0handle-rounded-icon-gui.ps1" %*
