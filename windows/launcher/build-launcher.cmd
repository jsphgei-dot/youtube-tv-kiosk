@echo off
rem Builds youtube-tv-kiosk.exe (the Steam shortcut target) into the folder
rem above this one, using the C# compiler that ships with Windows (.NET 4).
setlocal
set CSC=%WINDIR%\Microsoft.NET\Framework64\v4.0.30319\csc.exe
if not exist "%CSC%" set CSC=%WINDIR%\Microsoft.NET\Framework\v4.0.30319\csc.exe
"%CSC%" /nologo /optimize+ /target:winexe /platform:anycpu /reference:System.Windows.Forms.dll /out:"%~dp0..\youtube-tv-kiosk.exe" "%~dp0youtube-tv-kiosk.cs"
