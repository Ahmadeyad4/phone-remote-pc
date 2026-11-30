@echo off
chcp 65001 >nul
python -m pip install -q aiohttp pynput qrcode pillow pystray androidtvremote2 zeroconf
python "%~dp0server.py"
