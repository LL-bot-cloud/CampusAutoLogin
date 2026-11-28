# CampusAutoLogin.ps1
# 通用校园网「网页认证门户」自动登录引擎（profile 驱动）
#
# 用法：
#   -Once -DryRun          只抓门户/取动态参数，不提交账号密码
#   -Once                  只跑一轮
#   -Once -Force           跳过在线检测，强制提交一次（排查用）
#   （无参数）             常驻：在线时安静待着，掉线自动重连

[CmdletBinding()]
param(
    [switch]$Once,
    [switch]$DryRun,
    [switch]$Force,
    [switch]$Probe,
    [switch]$Quiet,
    [string]$Profile = '',       # 覆盖 config.json 里的 profile
    [string]$PortalUrl = '',     # 手动指定门户地址（排查用）
    [string]$ConfigPath = ''
)

$ErrorActionPreference = 'Continue'
$Root       = Split-Path -Parent $MyInvocation.MyCommand.Path
if (-not $ConfigPath) { $ConfigPath = Join-Path $Root 'config.json' }
$LogPath    = Join-Path $Root 'login.log'
$CachePath  = Join-Path $Root 'last-portal.txt'
$PidPath    = Join-Path $Root 'pid.txt'
$ProfileDir = Join-Path $Root 'profiles'

function Write-Log {
    param([string]$Message, [string]$Level = 'INFO')
    $line = '{0} [{1}] {2}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Level, $Message
    try { Add-Content -LiteralPath $LogPath -Value $line -Encoding UTF8 } catch { }
    if (-not $Quiet) { Write-Host $line }
}

function Get-Cfg {
    if (-not (Test-Path -LiteralPath $ConfigPath)) { throw "找不到配置文件 $ConfigPath" }
    return (Get-Content -LiteralPath $ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json)
}

# 加载学校 profile：优先 profiles/<name>.json，其次根目录 profiles.json（多学校合集）
function Get-Profile {
    param($Cfg)
    $name = $Profile
    if (-not $name) { $name = [string]$Cfg.profile }
    if (-not $name) { throw 'config.json 里没有指定 profile' }

    $file = Join-Path $ProfileDir ($name + '.json')
    if (Test-Path -LiteralPath $file) {
        $p = Get-Content -LiteralPath $file -Raw -Encoding UTF8 | ConvertFrom-Json
    } else {
        $bundle = Join-Path $Root 'profiles.json'
        if (-not (Test-Path -LiteralPath $bundle)) {
            throw ("找不到 profile '$name'（既没有 profiles/$name.json，也没有 profiles.json）")
        }
        $all = Get-Content -LiteralPath $bundle -Raw -Encoding UTF8 | ConvertFrom-Json
        $hit = $all.PSObject.Properties | Where-Object { $_.Name -eq $name }
        if (-not $hit) {
            $avail = ($all.PSObject.Properties | Where-Object { $_.Name -notlike '_*' } | ForEach-Object { $_.Name }) -join ', '
            throw ("profiles.json 里没有 '$name'。可用：" + $avail)
        }
        $p = $hit.Value
    }

    $p | Add-Member -NotePropertyName _name -NotePropertyValue $name -Force
    return $p
}

function Test-Online {
    param([string]$Url, [int]$TimeoutSec = 8)
    try {
        $r = Invoke-WebRequest -Uri $Url -UseBasicParsing -TimeoutSec $TimeoutSec -MaximumRedirection 0 -ErrorAction Stop
        return ($r.StatusCode -eq 204)
    } catch {
        $resp = $_.Exception.Response
        if ($resp -and ([int]$resp.StatusCode -eq 204)) { return $true }
        return $false
    }
}

# 让认证网关跳一次，拿到带客户端参数的门户地址（多数 portal 都这样）
function Find-PortalUrlFromGateway {
    param([string]$CheckUrl, [string]$PortalHost, [string]$UrlPattern)
    if (-not $UrlPattern) { $UrlPattern = 'wlanuserip|nasip|paramStr|portal' }

    $probes = @()
    if ($CheckUrl) { $probes += $CheckUrl }
    $probes += 'http://www.msftconnecttest.com/connecttest.txt'
    $probes += 'http://connectivitycheck.gstatic.com/generate_204'
    $probes += 'http://1.1.1.1/'

    foreach ($probe in $probes) {
        if ([string]::IsNullOrWhiteSpace($probe)) { continue }

        # 方式一：允许跟随跳转，跳完之后的最终地址里通常就带网关参数
        try {
            $r = Invoke-WebRequest -Uri $probe -UseBasicParsing -TimeoutSec 8 -MaximumRedirection 5 -ErrorAction Stop
            $final = ''
            try { $final = [string]$r.BaseResponse.ResponseUri } catch { }
            if ($final -and ($final -match $UrlPattern)) {
                Write-Log ('网关跳转（跟随跳转）: ' + $final)
                return $final
            }
            $hit = Get-UrlFromHtml -Html ([string]$r.Content) -Pattern $UrlPattern
            if ($hit) { Write-Log ('网关跳转（页面内）: ' + $hit); return $hit }
        } catch {
            # 方式二：有些网关在 PowerShell 里以异常形式给出 302
            $resp = $_.Exception.Response
            if ($resp) {
                try {
                    $loc = [string]$resp.Headers['Location']
                    if ($loc) {
                        if ($loc -match '^/') { $loc = 'http://' + $PortalHost + $loc }
                        if ($loc -match $UrlPattern) {
                            Write-Log ('网关跳转（Location）: ' + $loc)
                            return $loc
                        }
                    }
                } catch { }
                try {
                    $sr = New-Object System.IO.StreamReader($resp.GetResponseStream())
                    $body = $sr.ReadToEnd(); $sr.Close()
                    $hit = Get-UrlFromHtml -Html $body -Pattern $UrlPattern
                    if ($hit) { Write-Log ('网关跳转（异常页内）: ' + $hit); return $hit }
                } catch { }
            }
        }
    }
    return $null
}

# 从 HTML 里挖出带网关参数的地址：meta refresh / JS 跳转 / 裸 URL
function Get-UrlFromHtml {
    param([string]$Html, [string]$Pattern)
    if ([string]::IsNullOrWhiteSpace($Html)) { return $null }
    $h = $Html -replace '&amp;', '&'

    $m = [regex]::Match($h, '(?i)<meta[^>]+http-equiv\s*=\s*["'']?refresh["'']?[^>]*content\s*=\s*["''][^"'']*url=([^"'']+)')
    if ($m.Success) {
        $u = $m.Groups[1].Value.Trim()
        if ($u -match $Pattern) { return $u }
    }

    foreach ($mm in [regex]::Matches($h, '(?i)location(?:\.href)?\s*=\s*["'']([^"'']+)["'']|location\.replace\s*\(\s*["'']([^"'']+)["'']')) {
        $u = $null
        if ($mm.Groups[1].Success) { $u = $mm.Groups[1].Value } else { $u = $mm.Groups[2].Value }
        if ($u -and ($u -match $Pattern)) { return $u }
    }

    $mm2 = [regex]::Match($h, 'https?://[^\s"''<>]+')
    if ($mm2.Success -and ($mm2.Value -match $Pattern)) { return $mm2.Value }
    return $null
}

# 打开门户页，用 profile 里的正则取出本次连接的动态参数
function Get-PortalPages {
    param($Cfg, $P)
    $session = New-Object Microsoft.PowerShell.Commands.WebRequestSession
    $tried = @()
    $urls = @()

    if ($PortalUrl) { $urls += $PortalUrl }
    if (($Force -or $DryRun) -and (Test-Path -LiteralPath $CachePath)) {
        try {
            $c = (Get-Content -LiteralPath $CachePath -Raw).Trim()
            if ($c) { $urls += $c }
        } catch { }
    }

    $gw = Find-PortalUrlFromGateway -CheckUrl $Cfg.checkUrl -PortalHost $P.portalHost -UrlPattern $P.portalUrlPattern
    if ($gw) {
        Write-Log ('网关跳转地址: ' + $gw)
        $urls = @($gw) + $urls
        try { Set-Content -LiteralPath $CachePath -Value $gw -Encoding UTF8 } catch { }
    }
    $urls += ('http://' + $P.portalHost + '/')

    $pages = @()
    foreach ($u in $urls) {
        if ($tried -contains $u) { continue }
        $tried += $u
        try {
            $r = Invoke-WebRequest -Uri $u -UseBasicParsing -TimeoutSec 12 -WebSession $session -ErrorAction Stop
            $m = [regex]::Match($r.Content, $P.paramRegex)
            if (-not $m.Success) { continue }
            $raw = [System.Net.WebUtility]::UrlDecode($m.Groups[1].Value)
            $base = ''
            try { $base = ([uri]$r.BaseResponse.ResponseUri).GetLeftPart([System.UriPartial]::Authority) } catch { }
            if (-not $base) { $base = 'http://' + $P.portalHost }
            $withParam = ($u -match $P.portalUrlPattern)
            Write-Log ('门户来源: ' + $u)
            Write-Log ('动态参数长度 ' + $raw.Length + $(if ($withParam) { '（含网关/BRAS 参数）' } else { '（未带网关参数，可能被服务端拒绝）' }))
            $pages += [pscustomobject]@{ BaseUrl = $base; ParamStr = $raw; Session = $session; Source = $u; WithParam = $withParam }
        } catch {
            Write-Log ('打开 ' + $u + ' 失败: ' + $_.Exception.Message) 'WARN'
        }
    }
    # 优先用带网关参数的页面
    return @($pages | Sort-Object -Property @{Expression={ if ($_.WithParam) { 0 } else { 1 } } })
}

function Get-ResponseText {
    param([string]$Html)
    $t = $Html -replace '(?s)<script.*?</script>', ' ' -replace '(?s)<style.*?</style>', ' ' -replace '<[^>]+>', ' ' -replace '&nbsp;', ' '
    return ($t -replace '\s+', ' ').Trim()
}

# 用 profile 描述的字段拼表单体
function Build-Body {
    param($P, [string]$Param, [string]$User, [string]$Pass)
    $parts = @()
    foreach ($prop in $P.submit.fields.PSObject.Properties) {
        $v = [string]$prop.Value
        $v = $v.Replace('{param}', $Param).Replace('{username}', $User).Replace('{password}', $Pass)
        $parts += ($prop.Name + '=' + [System.Net.WebUtility]::UrlEncode($v))
    }
    return ($parts -join '&')
}

function Invoke-Login {
    param($Cfg, $P)
    $pages = Get-PortalPages -Cfg $Cfg -P $P
    if (-not $pages -or $pages.Count -eq 0) {
        Write-Log ('没能从门户页取到动态参数（profile: ' + $P._name + '），本轮放弃') 'WARN'
        return $false
    }

    $user = [string]$Cfg.username
    $pass = [string]$Cfg.password
    $url  = ''

    foreach ($page in $pages) {
        $body = Build-Body -P $P -Param $page.ParamStr -User $user -Pass $pass
        $url  = $page.BaseUrl.TrimEnd('/') + [string]$P.submit.path

        if ($DryRun) {
            $preview = $body -replace '(?i)(pass(word)?=)[^&]*', '$1***'
            if ($preview.Length -gt 240) { $preview = $preview.Substring(0, 240) + '...' }
            Write-Log ('DryRun 请求体: ' + $preview)
            Write-Log 'DryRun: 抓门户 + 拼请求体 通过（未提交）✅'
            return $true
        }

        $text = ''
        try {
            $r = Invoke-WebRequest -Uri $url -Method $P.submit.method -Body $body `
                 -ContentType 'application/x-www-form-urlencoded' -UseBasicParsing `
                 -TimeoutSec 20 -WebSession $page.Session -ErrorAction Stop
            Write-Log ('POST ' + $P.submit.path + ' -> HTTP ' + $r.StatusCode)
            $text = Get-ResponseText -Html $r.Content
        } catch {
            Write-Log ('登录请求出错: ' + $_.Exception.Message) 'ERROR'
            $resp = $_.Exception.Response
            if ($resp) {
                Write-Log ('HTTP ' + [int]$resp.StatusCode) 'ERROR'
                try {
                    $sr = New-Object System.IO.StreamReader($resp.GetResponseStream())
                    $text = Get-ResponseText -Html $sr.ReadToEnd(); $sr.Close()
                } catch { }
            }
        }

        if ($text) {
            $show = $text
            if ($show.Length -gt 160) { $show = $show.Substring(0, 160) + '...' }
            Write-Log ('返回: ' + $show)
        }

        if ($P.successRegex -and $text -match $P.successRegex) { Write-Log '✅ 认证成功（门户提示成功）'; return $true }
        if ($P.alreadyOnlineRegex -and $text -match $P.alreadyOnlineRegex) { Write-Log '✅ 账号已在线，无需重复登录'; return $true }
        if ($P.failRegex -and $text -match $P.failRegex) {
            $reason = ''
            if ($P.failReasonRegex) {
                $rm = [regex]::Match($text, $P.failReasonRegex)
                if ($rm.Success -and $rm.Groups.Count -gt 1) { $reason = $rm.Groups[1].Value.Trim() }
            }
            Write-Log ('❌ 认证失败：' + $reason) 'WARN'
            if ($reason -match 'bras|热点') {
                Write-Log '提示：门户页没带网关参数（wlanuserip/nasip），正常掉线时网关会自动跳转。' 'WARN'
            }
            continue   # 换下一个候选门户页再试
        }

        # 文字判断不了，就探测真实连通性
        for ($i = 1; $i -le 6; $i++) {
            Start-Sleep -Seconds 2
            if (Test-Online -Url $Cfg.checkUrl) { Write-Log '✅ 认证成功（外网已连通）'; return $true }
        }
    }
    Write-Log '❌ 所有候选门户页都未确认成功' 'WARN'
    return $false
}

function Connect-Wifi {
    param([string]$Ssid)
    if ([string]::IsNullOrWhiteSpace($Ssid)) { return }

    # netsh 输出是系统 OEM 编码（中文系统为 GBK），不切编码中文 SSID 会乱码
    $out = ''
    $prevEnc = $null
    try { $prevEnc = [Console]::OutputEncoding } catch { }
    try { [Console]::OutputEncoding = [System.Text.Encoding]::GetEncoding(936) } catch { }
    try { $out = (netsh wlan show interfaces 2>&1 | Out-String) } catch { $out = '' }
    try { if ($prevEnc) { [Console]::OutputEncoding = $prevEnc } } catch { }

    if ([string]::IsNullOrWhiteSpace($out) -or $out -match 'requires elevation|error 5|no wireless') {
        if (-not $script:WifiWarned) {
            Write-Log '读不到无线网卡状态（有线或权限受限），跳过 Wi-Fi 自动连接' 'WARN'
            $script:WifiWarned = $true
        }
        return
    }

    $cur = ''
    $m = [regex]::Match($out, '(?m)^\s*SSID\s*:\s*(.+?)\s*$')
    if ($m.Success) { $cur = $m.Groups[1].Value.Trim() }

    if ($cur -eq $Ssid) { return }
    if ((-not [string]::IsNullOrWhiteSpace($cur)) -and ($cur -notmatch '[\uFFFD?]')) {
        Write-Log ("当前连的是 '" + $cur + "'，不是目标网络，保持不动")
        return
    }
    Write-Log ("无线未连接，尝试连接 '" + $Ssid + "'")
    try { netsh wlan connect name="$Ssid" 2>&1 | Out-Null } catch { }
    Start-Sleep -Seconds 8
}

# ---------------- 主流程 ----------------
try {
    $Cfg = Get-Cfg
    $P   = Get-Profile $Cfg
} catch {
    Write-Host ('初始化失败: ' + $_.Exception.Message)
    exit 1
}

if (-not $Cfg.checkUrl)          { $Cfg | Add-Member -NotePropertyName checkUrl          -NotePropertyValue 'http://connect.rom.miui.com/generate_204' -Force }
if (-not $Cfg.checkIntervalSec)  { $Cfg | Add-Member -NotePropertyName checkIntervalSec  -NotePropertyValue 20  -Force }
if (-not $Cfg.maxAttemptsPerCycle){ $Cfg | Add-Member -NotePropertyName maxAttemptsPerCycle -NotePropertyValue 3 -Force }
if (-not $Cfg.retryCooldownSec)  { $Cfg | Add-Member -NotePropertyName retryCooldownSec  -NotePropertyValue 300 -Force }

Write-Log ('=== CampusAutoLogin 启动 (profile=' + $P._name + ', Once=' + $Once + ', DryRun=' + $DryRun + ', Force=' + $Force + ', Probe=' + $Probe + ') ===')
if ($P.name) { Write-Log ('适配目标: ' + $P.name) }

# 诊断模式：把各探测地址的真实返回打出来，用来判断网关到底怎么拦的
if ($Probe) {
    Write-Log '=== 网关探测诊断 ==='
    $probeUrls = @()
    if ($Cfg.checkUrl) { $probeUrls += $Cfg.checkUrl }
    $probeUrls += 'http://www.msftconnecttest.com/connecttest.txt'
    $probeUrls += 'http://connectivitycheck.gstatic.com/generate_204'
    $probeUrls += 'http://1.1.1.1/'
    $probeUrls += ('http://' + $P.portalHost + '/')

    foreach ($u in $probeUrls) {
        try {
            $r = Invoke-WebRequest -Uri $u -UseBasicParsing -TimeoutSec 8 -MaximumRedirection 5 -ErrorAction Stop
            $final = ''
            try { $final = [string]$r.BaseResponse.ResponseUri } catch { }
            Write-Log ('[PROBE] ' + $u + ' -> HTTP ' + $r.StatusCode + '  最终地址=' + $final)
            if ($r.Content -and ([string]$r.Content).Length -lt 4000) {
                $t = Get-ResponseText -Html ([string]$r.Content)
                if ($t.Length -gt 150) { $t = $t.Substring(0, 150) }
                if ($t) { Write-Log ('        页面文字: ' + $t) }
            }
        } catch {
            $resp = $_.Exception.Response
            if ($resp) {
                $loc = ''
                try { $loc = [string]$resp.Headers['Location'] } catch { }
                Write-Log ('[PROBE] ' + $u + ' -> HTTP ' + [int]$resp.StatusCode + '  Location=' + $loc)
            } else {
                Write-Log ('[PROBE] ' + $u + ' -> 失败: ' + $_.Exception.Message) 'WARN'
            }
        }
    }

    $gw = Find-PortalUrlFromGateway -CheckUrl $Cfg.checkUrl -PortalHost $P.portalHost -UrlPattern $P.portalUrlPattern
    if ($gw) { Write-Log ('✅ 能解析到带参数的门户地址: ' + $gw) }
    else { Write-Log '❌ 解析不到带参数的门户地址（这会导致认证失败）' 'WARN' }
    exit 0
}

if (-not ($Once -or $DryRun -or $Force)) {
    $script:Mutex = New-Object System.Threading.Mutex($false, 'CampusAutoLoginMutex')
    if (-not $script:Mutex.WaitOne(0)) { Write-Log '已有一个实例在运行，本次退出'; exit 0 }
    try { Set-Content -LiteralPath $PidPath -Value $PID -Encoding ASCII } catch { }
}

if ($DryRun) { [void](Invoke-Login -Cfg $Cfg -P $P); exit 0 }

if ([string]::IsNullOrWhiteSpace([string]$Cfg.username) -or [string]::IsNullOrWhiteSpace([string]$Cfg.password)) {
    Write-Log 'config.json 里账号或密码为空，已停止（不做任何登录尝试）。' 'WARN'
    exit 1
}

if ($Force) {
    Write-Log 'Force 模式：跳过在线检测，直接提交一次登录'
    [void](Invoke-Login -Cfg $Cfg -P $P)
    exit 0
}

$failCount = 0
$wasOnline = $null
$quietCycles = 0
$StopFlag = Join-Path $Root 'stop.flag'
do {
    if (Test-Path -LiteralPath $StopFlag) {
        Write-Log '检测到 stop.flag，正常退出'
        Remove-Item -LiteralPath $StopFlag -Force -ErrorAction SilentlyContinue
        break
    }
    try {
        Connect-Wifi -Ssid $Cfg.ssid
        if (Test-Online -Url $Cfg.checkUrl) {
            if ($wasOnline -ne $true) { Write-Log '网络已在线'; $quietCycles = 0 }
            else {
                $quietCycles++
                if ($quietCycles -ge 45) { Write-Log '网络在线（心跳）'; $quietCycles = 0 }
            }
            $wasOnline = $true
            $failCount = 0
        } else {
            $wasOnline = $false
            Write-Log '检测到未认证，开始自动登录'
            if (Invoke-Login -Cfg $Cfg -P $P) { $failCount = 0 } else { $failCount++ }
        }
    } catch {
        Write-Log ('循环异常: ' + $_.Exception.Message) 'ERROR'
        $failCount++
    }

    if ($Once) { break }

    if ($failCount -ge [int]$Cfg.maxAttemptsPerCycle) {
        Write-Log ('连续失败 ' + $failCount + ' 次，冷却 ' + [int]$Cfg.retryCooldownSec + ' 秒再试') 'WARN'
        Start-Sleep -Seconds ([int]$Cfg.retryCooldownSec)
        $failCount = 0
    } else {
        Start-Sleep -Seconds ([int]$Cfg.checkIntervalSec)
    }
} while ($true)

Remove-Item -LiteralPath $PidPath -Force -ErrorAction SilentlyContinue
