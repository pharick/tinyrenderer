@echo off
setlocal

set NAME=tinyrenderer
set FLAGS=-out:build\%NAME%.exe -collection:tr=src -vet -strict-style -warnings-as-errors
rem No -sanitize:address here: on Windows the executable then needs the MSVC ASan runtime DLL on PATH.
set DEBUG_FLAGS=%FLAGS% -debug
set RELEASE_FLAGS=%FLAGS% -o:speed

if not exist build mkdir build

if "%1"=="release" (
    odin build src %RELEASE_FLAGS%
) else (
    odin build src %DEBUG_FLAGS%
)
