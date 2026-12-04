@echo off
setlocal
cd /d "%~dp0"
set "NUVORA_NODE="
for /f "delims=" %%I in ('where node.exe 2^>nul') do if not defined NUVORA_NODE set "NUVORA_NODE=%%I"
if not defined NUVORA_NODE (
  for /d %%D in ("%ProgramFiles%\WindowsApps\OpenAI.CodexPrimaryRuntime.v*") do (
    if exist "%%~fD\dependencies\node\bin\node.exe" set "NUVORA_NODE=%%~fD\dependencies\node\bin\node.exe"
  )
)
if not defined NUVORA_NODE if exist "%ProgramFiles%\WindowsApps\OpenAI.CodexPrimaryRuntime.v26-1201-1055-0_26.1201.1055.0_x64__3k8sg7r9htsxt\dependencies\node\bin\node.exe" set "NUVORA_NODE=%ProgramFiles%\WindowsApps\OpenAI.CodexPrimaryRuntime.v26-1201-1055-0_26.1201.1055.0_x64__3k8sg7r9htsxt\dependencies\node\bin\node.exe"
if not defined NUVORA_NODE (
  echo No se encontro Node.js. Instala Node.js 24 y vuelve a abrir este archivo.
  pause
  exit /b 1
)
if not exist "node_modules\vite\bin\vite.js" (
  echo Faltan las dependencias. Ejecuta npm ci en esta carpeta.
  pause
  exit /b 1
)
set "NUVORA_ROUTE=%~1"
if not defined NUVORA_ROUTE set "NUVORA_ROUTE=/"
"%NUVORA_NODE%" "%~dp0scripts\launch.mjs" "%NUVORA_NODE%" "%NUVORA_ROUTE%"
if errorlevel 1 pause
