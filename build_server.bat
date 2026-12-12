@echo off
REM Compile le serveur Rust (developpement) et le copie dans le dossier bin du mod.
cd /d "%~dp0"
cargo build --release -p bmulti-server
if errorlevel 1 (
    echo La compilation a echoue. Rust est-il installe ? https://rustup.rs
    pause
    exit /b 1
)
copy /Y "target\release\bmulti-server.exe" "BalatroMulti\bin\bmulti-server.exe"
echo Serveur pret : BalatroMulti\bin\bmulti-server.exe
pause
