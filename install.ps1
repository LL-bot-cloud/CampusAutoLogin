# install.ps1 —— 交互式安装：选学校 profile、填账号密码、装进「启动」文件夹
# 一般由 install.bat 调用

[CmdletBinding()]
param(
    [string]$Profile = '',
    [string]$Username = '',
    [string]$Password = '',
    [string]$Ssid = '',
    [string]$StartupDir = '',
    [switch]$NoStart,
    [switch]$Quiet
)

$ErrorActionPreference = 'Continue'
$Root       = Split-Path -Parent $MyInvocation.MyCommand.Path
$ConfigPath = Join-Path $Root 'config.json'
$Example    = Join-Path $Root 'config.example.json'
$MainScript = Join-Path $Root 'CampusAutoLogin.ps1'
$ProfileDir = Join-Path $Root 'profiles'

function Say($m, $color = 'Gray') { if (-not $Quiet) { Write-Host $m -ForegroundColor $color } }

if (-not (Test-Path -LiteralPath $MainScript)) { Say '缺少 CampusAutoLogin.ps1' 'Red'; exit 1 }

# 没有 config.json 就从示例复制一份
if (-not (Test-Path -LiteralPath $ConfigPath)) {
    if (-not (Test-Path -LiteralPath $Example)) { Say '缺少 config.example.json' 'Red'; exit 1 }
    Copy-Item -LiteralPath $Example -Destination $ConfigPath -Force
    Say '已从 config.example.json 创建 config.json' 'Green'
}

$cfg = Get-Content -LiteralPath $ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json

# ---- 收集可用 profile（profiles/*.json 和根目录 profiles.json 都支持）----
$items = @()
$seen = @()
if (Test-Path -LiteralPath $ProfileDir) {
    foreach ($f in @(Get-ChildItem -LiteralPath $ProfileDir -Filter *.json | Where-Object { $_.BaseName -notlike '_*' })) {
        $title = $f.BaseName
        try {
            $j = Get-Content -LiteralPath $f.FullName -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($j.name) { $title = $j.name }
        } catch { }
        $items += [pscustomobject]@{ Name = $f.BaseName; Title = $title }
        $seen += $f.BaseName
    }
}
$bundlePath = Join-Path $Root 'profiles.json'
if (Test-Path -LiteralPath $bundlePath) {
    try {
        $all = Get-Content -LiteralPath $bundlePath -Raw -Encoding UTF8 | ConvertFrom-Json
        foreach ($prop in $all.PSObject.Properties) {
            if ($prop.Name -like '_*') { continue }
            if ($seen -contains $prop.Name) { continue }
            $title = $prop.Name
            if ($prop.Value.name) { $title = $prop.Value.name }
            $items += [pscustomobject]@{ Name = $prop.Name; Title = $title }
            $seen += $prop.Name
        }
    } catch { }
}
if ($items.Count -eq 0) { Say '没有找到可用的学校 profile' 'Red'; exit 1 }

if (-not $Profile) { $Profile = [string]$cfg.profile }
if ($items.Count -eq 1 -and -not $Profile) { $Profile = $items[0].Name }

if (-not $Profile -or -not ($items | Where-Object { $_.Name -eq $Profile })) {
    Say ''
    Say '请选择你学校（可用 profile）：' 'Cyan'
    for ($i = 0; $i -lt $items.Count; $i++) {
        Say ("  [{0}] {1}  ({2})" -f ($i + 1), $items[$i].Title, $items[$i].Name)
    }
    $sel = Read-Host '输入编号（直接回车 = 第一个）'
    if ([string]::IsNullOrWhiteSpace($sel)) { $Profile = $items[0].Name }
    else {
        $idx = 0
        if ([int]::TryParse($sel.Trim(), [ref]$idx) -and $idx -ge 1 -and $idx -le $items.Count) {
            $Profile = $items[$idx - 1].Name
        } else {
            Say '编号无效' 'Red'; exit 1
        }
    }
}
$cfg.profile = $Profile
Say ("使用 profile：" + $Profile) 'Green'

# ---- 账号密码 ----
if (-not $Username) { $Username = [string]$cfg.username }
if (-not $Password) { $Password = [string]$cfg.password }

if (-not $Username) { $Username = (Read-Host '校园网账号（手机号或学号）').Trim() }
if (-not $Password) {
    $sec = Read-Host '校园网密码（输入时不显示）' -AsSecureString
    $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($sec)
    try { $Password = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr) }
    finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr) }
}
if ([string]::IsNullOrWhiteSpace($Username) -or [string]::IsNullOrWhiteSpace($Password)) {
    Say '账号或密码为空，安装中止。' 'Red'; exit 1
}

if (-not $Ssid -and -not $cfg.ssid) {
    $in = Read-Host '要自动连接的 Wi-Fi 名称（可直接回车跳过）'
    if ($in) { $Ssid = $in.Trim() }
}
if ($Ssid) { $cfg.ssid = $Ssid }

$cfg.username = $Username
$cfg.password = $Password
$json = $cfg | ConvertTo-Json -Depth 6
[System.IO.File]::WriteAllText($ConfigPath, $json, (New-Object System.Text.UTF8Encoding($false)))
Say ("账号已保存：" + $Username) 'Green'

# ---- 启动器 ----
$launcher = 'Set sh = CreateObject("WScript.Shell")' + "`r`n" +
            'sh.Run "powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File ""' + $MainScript + '""", 0, False' + "`r`n"
$vbsEnc = 'ASCII'
if ($MainScript -match '[^\x00-\x7F]') { $vbsEnc = 'Unicode' }

$runVbs = Join-Path $Root 'run-hidden.vbs'
Set-Content -LiteralPath $runVbs -Value $launcher -Encoding $vbsEnc

if (-not $StartupDir) { $StartupDir = [Environment]::GetFolderPath('Startup') }
try {
    Set-Content -LiteralPath (Join-Path $StartupDir 'CampusAutoLogin.vbs') -Value $launcher -Encoding $vbsEnc
    Say '已加入开机自启（启动文件夹）' 'Green'
} catch {
    Say ('写入启动文件夹失败：' + $_.Exception.Message) 'Red'
}

if (-not $NoStart) {
    try {
        Start-Process -FilePath 'wscript.exe' -ArgumentList ('"' + $runVbs + '"')
        Say '已在后台启动，20 秒内会完成一次检测/登录。' 'Cyan'
    } catch { }
}

Say ''
Say '安装完成 ✅' 'Green'
Say ("  程序目录：" + $Root)
Say ("  运行日志：" + (Join-Path $Root 'login.log'))
Say '  开机登录后自动连接；改账号：change-account.bat；关自启：uninstall.bat'
Say '  注意：移动本文件夹后需要重新运行 install.bat' 'Yellow'
exit 0
