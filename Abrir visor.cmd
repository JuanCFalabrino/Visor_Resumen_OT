@echo off
title Visor de OT
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0servidor.ps1" %*
