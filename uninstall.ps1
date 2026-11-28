# uninstall.ps1 —— 关闭开机自启并结束后台程序（不删配置和日志）
# 一般由 uninstall.bat 调用

[CmdletBinding()]
param(
    [string]$StartupDir = '',
    [switch]$Quiet
)

$ErrorActionPreference = 'Continue'
$Root = Split-Path -Parent $MyInvocation.MyCommand.Path

function Say($m, $color = 'Gray') { if (-not $Quiet) { Write-Host $m -ForegroundColor $color } }

if (-not $StartupDir) { $StartupDir = [Environment]::GetFolderPath('Startup') }
$startupVbs = Join-Path $StartupDir 'CampusAutoLogin.vbs'

Say ''
Say '============== 关闭校园网自动登录 ==============' 'Cyan'

if (Test-Path -LiteralPath $startupVbs) {
    Remove-Item -LiteralPath $startupVbs -Force -ErrorAction SilentlyContinue
    Say '已移除开机自启。' 'Green'
} else {
    Say '启动文件夹里没有自启项（可能本来就没装）。' 'Yellow'
}

# 兼容清理可能存在的同名计划任务
schtasks.exe /Delete /TN CampusAutoLogin /F 2>&1 | Out-Null

# 通知运行中的实例退出（有 pid.txt 且进程还活着才等）
$stopFlag = Join-Path $Root 'stop.flag'
$pidPath  = Join-Path $Root 'pid.txt'
$alive = $false
if (Test-Path -LiteralPath $pidPath) {
    try {
        $p = (Get-Content -LiteralPath $pidPath -Raw).Trim()
        if ($p -match '^\d+$') {
            if (Get-Process -Id ([int]$p) -ErrorAction SilentlyContinue) { $alive = $true }
        }
    } catch { }
}
if ($alive) {
    Set-Content -LiteralPath $stopFlag -Value 'stop' -Encoding ASCII
    Say '正在通知后台程序退出（最多 40 秒）……'
    $waited = 0
    while ($waited -lt 40 -and (Test-Path -LiteralPath $stopFlag)) { Start-Sleep -Seconds 2; $waited += 2 }
    Remove-Item -LiteralPath $stopFlag -Force -ErrorAction SilentlyContinue
} else {
    Say '当前没有在运行的后台程序。'
}

Say '完成 ✅ 配置和日志都保留，随时可以重新 install.bat。' 'Green'
exit 0
