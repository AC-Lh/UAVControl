﻿﻿﻿param(
    [ValidateSet("start", "stop", "vision")]
    [string]$Mode = "start"
)

# 统一按 UTF-8 解码子进程输出，避免 WSL 中文乱码
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$OutputEncoding = [System.Text.Encoding]::UTF8

$distro = "Ubuntu-24.04"

switch ($Mode) {
    "start" {
        Write-Host ""
        Write-Host "============================================" -ForegroundColor Cyan
Write-Host "   ArduPilot + Gazebo 仿真启动" -ForegroundColor Cyan
        Write-Host "============================================" -ForegroundColor Cyan
        Write-Host ""
        Write-Host "  正在启动 Gazebo、SITL、mavlink-router，约需 45 秒..." -ForegroundColor Yellow
        Write-Host ""

        wsl -d $distro -u root -- bash /root/start_sim.sh
        $code = $LASTEXITCODE

        if ($code -ne 0) {
            Write-Host ""
            Write-Host "  启动失败（退出码 $code），请查看 WSL 内 /root/gz.log /root/sitl.log" -ForegroundColor Red
            exit $code
        }

        Write-Host ""
        Write-Host "  等待 Gazebo 界面渲染..." -ForegroundColor Yellow
        Start-Sleep -Seconds 3
        & (Join-Path $PSScriptRoot "focus_gazebo.ps1")
        Write-Host ""
        Write-Host "  仿真已在后台运行，关闭本窗口不影响。" -ForegroundColor Green
    }

    "stop" {
        Write-Host ""
        Write-Host "正在停止 Gazebo、SITL、mavlink-router..." -ForegroundColor Yellow
        Write-Host ""
        wsl -d $distro -u root -- bash /root/stop_sim.sh
        Write-Host ""
        Write-Host "结束。" -ForegroundColor Green
    }

    "vision" {
        Write-Host ""
        Write-Host "============================================" -ForegroundColor Cyan
        Write-Host "   视觉识别（Ctrl+C 停止）" -ForegroundColor Cyan
        Write-Host "============================================" -ForegroundColor Cyan
        Write-Host ""
        Write-Host "  订阅 iris 云台相机，检测红/绿/蓝目标" -ForegroundColor Gray
        Write-Host "  标注图: WSL 内 /root/vision_result.jpg" -ForegroundColor Gray
        Write-Host ""
        wsl -d $distro -u root -- bash -c "cd /root && python3 -u /root/vision_detect.py"
    }
}
