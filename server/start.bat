@echo off
chcp 65001 >nul
python -m pip install -q aiohttp pynput qrcode pillow
python "%~dp0server.py"
