<#
.SYNOPSIS
    把 tools\sim 下的仿真脚本部署到 Ubuntu 仿真机。

.DESCRIPTION
    仿真脚本的权威副本在仓库里（tools\sim），VM 上 ~/ 下的是部署产物。
    本脚本负责：

      1. 把 .sh 的行尾规范化为 LF —— scp 是逐字节拷贝，不会替你改行尾，
         用记事本编辑过的脚本传到 Linux 会报 "bad interpreter: /bin/bash^M"。
      2. 首次部署时把 VM 上的旧脚本备份为 *.bak-<日期>。
      3. scp 到 VM 的 /home/yxh/，chmod +x。
      4. 建立 ~/start_sitl.sh -> ~/start_sim.sh 兼容软链（保留原有使用习惯）。

.EXAMPLE
    .\deploy-to-vm.ps1
    .\deploy-to-vm.ps1 -Vm yxh@192.168.150.101
#>
[CmdletBinding()]
param(
    [string]$Vm        = 'yxh@192.168.150.101',
    [string]$RemoteDir = '/home/yxh',
    [switch]$BackupLegacy
)

$ErrorActionPreference = 'Stop'
$src = $PSScriptRoot
$stamp = Get-Date -Format 'yyyyMMdd'

$scripts = @('start_sim.sh', 'start_multi_sim.sh', 'stop_sim.sh', 'check_sim.sh', 'uninstall-gazebo.sh', 'cleanup-artifacts.sh')
$extras  = @{ 'README.md' = 'sim-README.md' }

Write-Host "部署源 : $src"
Write-Host "目标   : ${Vm}:${RemoteDir}"
Write-Host ""

# ---- 1. 检查 + 行尾规范化 ----
foreach ($f in $scripts) {
    $p = Join-Path $src $f
    if (-not (Test-Path -LiteralPath $p)) { throw "缺少文件：$p" }
    $text = [System.IO.File]::ReadAllText($p)
    $lf   = $text.Replace("`r`n", "`n").Replace("`r", "`n")
    if ($lf -ne $text) { Write-Host "  规范化行尾(CRLF->LF): $f" }
    [System.IO.File]::WriteAllText($p, $lf, (New-Object System.Text.UTF8Encoding($false)))
}
Write-Host "  行尾检查完成（.sh 均为 LF）"
Write-Host ""

# ---- 2. 备份 VM 上的旧脚本（仅在显式指定 -BackupLegacy 时执行） ----
# 2026-09-30 的迁移备份已完成，且原脚本本身仍留在 ~/ 下，所以默认不再备份。
# 若做成"没有 .bak-* 就备份"，则用户清理掉备份后下一次部署又会重建，等于撤销清理
# （2026-09-30 实际踩到过这个循环）。要在新机器上首次接管旧脚本，加 -BackupLegacy。
if ($BackupLegacy) {
    $backupCmd = @(
        "cd $RemoteDir || exit 1"
        "for f in start_sitl.sh start-sitl.sh start-gazebo-sim.sh; do if [ -f `"`$f`" ]; then cp -p `"`$f`" `"`$f.bak-$stamp`"; echo `"backed up: `$f -> `$f.bak-$stamp`"; fi"
        "done"
    ) -join '; '
    Write-Host "备份 VM 上的旧脚本："
    & ssh $Vm $backupCmd
    if ($LASTEXITCODE -ne 0) { throw "ssh 备份步骤失败（退出码 $LASTEXITCODE）" }
    Write-Host ""
} else {
    Write-Host "跳过旧脚本备份（默认行为；需要时加 -BackupLegacy）"
    Write-Host ""
}

# ---- 3. 传输 ----
foreach ($f in $scripts) {
    Write-Host "  scp $f"
    & scp (Join-Path $src $f) "${Vm}:${RemoteDir}/$f"
    if ($LASTEXITCODE -ne 0) { throw "scp 失败：$f（退出码 $LASTEXITCODE）" }
}
foreach ($f in $extras.Keys) {
    Write-Host "  scp $f -> $($extras[$f])"
    & scp (Join-Path $src $f) "${Vm}:${RemoteDir}/$($extras[$f])"
    if ($LASTEXITCODE -ne 0) { throw "scp 失败：$f（退出码 $LASTEXITCODE）" }
}
Write-Host ""

# ---- 4. 授权 + 兼容软链 + 复核 ----
Write-Host "chmod +x 并建立兼容软链："
$finishCmd = "chmod +x $RemoteDir/*.sh; " +
             "ln -sfn $RemoteDir/start_sim.sh $RemoteDir/start_sitl.sh; " +
             "ls -l $RemoteDir/start_sim.sh $RemoteDir/start_multi_sim.sh $RemoteDir/stop_sim.sh $RemoteDir/check_sim.sh $RemoteDir/uninstall-gazebo.sh $RemoteDir/cleanup-artifacts.sh $RemoteDir/start_sitl.sh; " +
             "for s in start_sim.sh start_multi_sim.sh stop_sim.sh check_sim.sh uninstall-gazebo.sh cleanup-artifacts.sh; do bash -n $RemoteDir/`$s || exit 1; done && echo 'syntax check: OK'"
& ssh $Vm $finishCmd
if ($LASTEXITCODE -ne 0) { throw "最终步骤失败（退出码 $LASTEXITCODE）" }

Write-Host ""
Write-Host "部署完成。"
Write-Host "  ssh $Vm '~/start_sim.sh'                   # 启动纯 SITL（单机）"
Write-Host "  ssh $Vm 'N=3 ~/start_multi_sim.sh'         # 启动 3 架多实例 SITL"
Write-Host "  ssh $Vm '~/check_sim.sh'                   # 链路诊断"
Write-Host "  ssh $Vm '~/stop_sim.sh'                    # 停止"
Write-Host "  ssh $Vm '~/cleanup-artifacts.sh'           # 预览可清理的运行残留"
Write-Host "  ssh $Vm '~/cleanup-artifacts.sh --all --yes'  # 执行清理"
