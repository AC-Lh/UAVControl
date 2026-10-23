@echo off
chcp 65001 >nul
title 固定 IP - 数字电台网段

:: ============================================================
::  配置区：只需要改下面几行（其余不用动）
::
::  ADAPTER     目标网卡，当前机器唯一可用网卡是 WLAN
::  STATIC_IP   本机固定 IP：与数字电台同网段、不与电台冲突
::              例：电台是 192.168.2.1 → 本机填 192.168.2.10
::  SUBNET_MASK 一般 255.255.255.0 不用改
::  GATEWAY     网关 = 电台自身 IP（电台做网关时才填；不确定就留空）
::  DNS         电台无外网时留空即可
:: ============================================================
set ADAPTER=WLAN
set STATIC_IP=192.168.2.10
set SUBNET_MASK=255.255.255.0
set GATEWAY=
set DNS=
:: ============================================================

net session >nul 2>&1
if %errorlevel% neq 0 (
    echo [提示] 设置静态 IP 需要管理员权限，正在请求提权（UAC 弹窗点"是"）...
    powershell -NoProfile -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
    exit /b
)

echo ============================================================
echo  目标网卡: %ADAPTER%
echo  当前配置:
netsh interface ipv4 show addresses name="%ADAPTER%"
echo ============================================================
echo.
echo 正在设置静态 IP: %STATIC_IP%  掩码: %SUBNET_MASK% ...
if "%GATEWAY%"=="" (
    netsh interface ipv4 set address name="%ADAPTER%" source=static addr=%STATIC_IP% mask=%SUBNET_MASK%
) else (
    netsh interface ipv4 set address name="%ADAPTER%" source=static addr=%STATIC_IP% mask=%SUBNET_MASK% gateway=%GATEWAY%
)
if errorlevel 1 (
    echo [失败] netsh 设置出错，检查网卡名是否正确（chcp 65001 下中文名网卡需与上面 ADAPTER 一致）
    pause
    exit /b 1
)
if not "%DNS%"=="" (
    netsh interface ipv4 set dnsservers name="%ADAPTER%" source=static address=%DNS% register=primary validate=no
)

echo.
echo ============ 设置完成，当前生效配置 ============
netsh interface ipv4 show addresses name="%ADAPTER%"
echo.
echo 想恢复自动获取 DHCP 时，在管理员终端执行：
echo   netsh interface ipv4 set address name="%ADAPTER%" source=dhcp
echo   netsh interface ipv4 set dnsservers name="%ADAPTER%" source=dhcp
echo.
pause
