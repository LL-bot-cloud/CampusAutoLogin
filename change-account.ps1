# change-account.ps1 —— 修改校园网账号/密码（改完自动重启后台程序）
# 一般由 change-account.bat 调用

[CmdletBinding()]
param(
    [string]$Username = '',
    [string]$Password = '',
    [switch]$NoStart,
    [switch]$Quiet
)

$ErrorActionPreference = 'Continue'
$Root       = Split-Path -Parent $MyInvocation.MyCommand.Path
$ConfigPath = Join-Path $Root 'config.json'
$MainScript = Join-Path $Root 'CampusAutoLogin.ps1'

function Say($m, $color = 'Gray') { if (-not $Quiet) { Write-Host $m -ForegroundColor $color } }

if (-not (Test-Path -LiteralPath $ConfigPath)) { Say "缺少 config.json" 'Red'; exit 1 }
$cfg = Get-Content -LiteralPath $ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json

Say ''
Say '============== 修改校园网账号密码 ==============' 'Cyan'
Say ("当前账号：" + $cfg.username)

if (-not $Username) {
    $input1 = (Read-Host '新账号（直接回车保持不变）').Trim()
    if ($input1) { $Username = $input1 } else { $Username = [string]$cfg.username }
}
if (-not $Password) {
    $p = Read-Host '新密码（直接回车保持不变，输入时不显示）' -AsSecureString
    $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($p)
    try { $plain = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr) }
    finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr) }
    if ($plain) { $Password = $plain } else { $Password = [string]$cfg.password }
}

if ([string]::IsNullOrWhiteSpace($Username) -or [string]::IsNullOrWhiteSpace($Password)) {
    Say '账号或密码为空，未做修改。' 'Red'; exit 1
}

$cfg.username = $Username
$cfg.password = $Password
$json = $cfg | ConvertTo-Json -Depth 6
[System.IO.File]::WriteAllText($ConfigPath, $json, (New-Object System.Text.UTF8Encoding($false)))
Say '已保存。' 'Green'

# 让正在跑的实例退出，再重新拉起（保证用新账号）；没在跑就不等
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
    $waited = 0
    while ($waited -lt 40 -and (Test-Path -LiteralPath $stopFlag)) { Start-Sleep -Seconds 2; $waited += 2 }
    Remove-Item -LiteralPath $stopFlag -Force -ErrorAction SilentlyContinue
}

$runVbs = Join-Path $Root 'run-hidden.vbs'
if ($NoStart) {
    Say '（-NoStart：未重启后台程序）' 'Yellow'
} elseif (Test-Path -LiteralPath $runVbs) {
    Start-Process -FilePath 'wscript.exe' -ArgumentList ('"' + $runVbs + '"')
    Say '已用新账号重新启动后台程序。' 'Cyan'
} else {
    Say '提示：还没运行过 install.bat，所以没有启动器；请先安装。' 'Yellow'
}

Say ''
Say '完成 ✅ 20 秒后可查看 login.log 确认。' 'Green'
exit 0
