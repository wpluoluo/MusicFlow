@echo off
setlocal
REM Release build + portable package.
REM Portable means: a single folder the user can copy anywhere, no installer,
REM no registry, no admin rights. All state lives beside the executable.

call "C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools\VC\Auxiliary\Build\vcvars64.bat" >nul 2>&1

set FLUTTER=F:\Tools\flutter\bin\flutter.bat
set GO=F:\Tools\go1.26.5\go\bin\go.exe

echo === engine (windows) ===
pushd F:\MusicFlow\engine
"%GO%" build -trimpath -ldflags "-s -w -H=windowsgui" -o F:\MusicFlow\build\musicflow-engine.exe ./cmd/server
if errorlevel 1 (echo engine build failed & popd & exit /b 1)
popd

echo === flutter release ===
cd /d F:\MusicFlow\app
call "%FLUTTER%" build windows --release
if errorlevel 1 (echo flutter build failed & exit /b 1)

echo === packaging portable folder ===
REM Single-config Ninja installs into runner/ itself; runner\Release never exists.
set SRC=F:\MusicFlow\app\build\windows\x64\runner
REM Flutter has emitted into runner\Release as well as runner\ itself depending on
REM the toolchain version. Copying the wrong one shipped a previous build's UI, so
REM pick whichever actually contains the executable.
if exist "%SRC%\Release\MusicFlow.exe" set SRC=%SRC%\Release
set OUT=F:\MusicFlow\build\portable\MusicFlow
if exist "%OUT%" rmdir /s /q "%OUT%"
mkdir "%OUT%"

REM Everything the app needs at runtime, nothing it does not.
if not exist "%SRC%\musicflow_app.exe" (echo 找不到编译产物 %SRC% & exit /b 1)
copy /y "%SRC%\musicflow_app.exe" "%OUT%\MusicFlow.exe" >nul
copy /y "F:\MusicFlow\build\musicflow-engine.exe" "%OUT%\musicflow-engine.exe" >nul
xcopy /e /i /q /y "%SRC%\data" "%OUT%\data" >nul
if exist "%SRC%\*.dll" copy /y "%SRC%\*.dll" "%OUT%\" >nul

REM A short readme so the folder is self-explanatory.
> "%OUT%\使用说明.txt" echo MusicFlow 便携版
>> "%OUT%\使用说明.txt" echo.
>> "%OUT%\使用说明.txt" echo 双击 MusicFlow.exe 运行，无需安装。
>> "%OUT%\使用说明.txt" echo 整个文件夹可以复制到任意位置或 U 盘。
>> "%OUT%\使用说明.txt" echo.
>> "%OUT%\使用说明.txt" echo 数据位置：
>> "%OUT%\使用说明.txt" echo   musicflow-data\library.json   歌单、喜欢、收听记录
>> "%OUT%\使用说明.txt" echo   musicflow-data\downloads       下载的歌曲
>> "%OUT%\使用说明.txt" echo   musicflow-data\backups         备份文件

REM Prove the packaged snapshot is the one just built. A stale copy here once
REM shipped a whole day-old interface because the exit code still looked fine.
powershell -NoProfile -Command "$a=Get-Item '%SRC%\data\app.so'; $b=Get-Item '%OUT%\data\app.so'; if (-not $b -or $a.Length -ne $b.Length -or [math]::Abs(($a.LastWriteTime - $b.LastWriteTime).TotalSeconds) -gt 5) { exit 1 }"
if errorlevel 1 (echo PACKAGE VERIFY FAILED: packaged snapshot is not this build & exit /b 1)

echo === done ===
echo Portable folder: %OUT%
dir /b "%OUT%"
endlocal