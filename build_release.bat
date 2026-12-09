@echo off
call "C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools\VC\Auxiliary\Build\vcvars64.bat" >nul 2>&1
set MUSICFLOW_BUILD_TYPE=Release
set GO=F:\Tools\go1.26.5\go\bin\go.exe

echo === engine (windows, gui subsystem) ===
pushd F:\MusicFlow\engine
"%GO%" build -trimpath -ldflags "-s -w -H=windowsgui" -o F:\MusicFlow\build\musicflow-engine.exe ./cmd/server
if errorlevel 1 (echo engine build failed & popd & exit /b 1)
popd

REM A stale Debug cache would silently win, so drop it.
if exist "F:\MusicFlow\app\build\windows\x64\CMakeCache.txt" del /q "F:\MusicFlow\app\build\windows\x64\CMakeCache.txt"
if exist "F:\MusicFlow\app\build\windows\x64\CMakeFiles" rmdir /s /q "F:\MusicFlow\app\build\windows\x64\CMakeFiles"
cd /d F:\MusicFlow\app
"F:\Tools\flutter\bin\flutter.bat" build windows --release
