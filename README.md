# CampusAutoLogin · 校园网网页认证自动登录（Windows / PowerShell）

开机自动完成校园网 **Web 强制门户（captive portal）** 认证，掉线自动重连。
不弹浏览器、不开窗口、不占内存，一份脚本 + 一个 JSON 适配文件即可。

> ⚠️ **免责声明**：本项目仅供学习与个人自用。使用前请确认你所在学校的网络使用规定，
> 自动化登录与你本人在浏览器里点「登录」等价，但**请勿用于共享账号、多设备蹭网或绕过计费**。
> 请自行承担使用风险。

---

## 它解决什么问题

很多学校的校园网是「连上 WiFi → 浏览器自动弹出认证页 → 填账号密码 → 联网」。
每天开机都要重复一次，掉线更要重来。本项目把这一步自动化：

```
开机 → Windows 自动连 WiFi → 本工具发现未认证 → 自动提交账号密码 → 联网
                                          ↓
                                    掉线后自动重连
```

---

## 工作原理

核心思路是**复刻浏览器点「登录」那一下发出的 HTTP 请求**，而不是去操作浏览器界面。

### 1. 判断是否已认证

向 `http://connect.rom.miui.com/generate_204`（安卓/小米的连通性探测地址）发一个请求：

- 返回 **204** → 网络已放行，已经在线，什么都不用做
- 返回 **302 / 200 + 一段 HTML** → 被强制门户拦截了，需要登录

### 2. 从网关跳转里拿「带参数的」门户地址

关键点：认证网关（BRAS / AC）拦截时会把你重定向到形如

```
http://<门户IP:端口>/?wlanuserip=10.x.x.x&wlanacname=XXX-ME60-校园&nasip=...&usermac=...
```

**必须用这个带参数的地址**去打开门户页。因为门户会据此生成一个绑定了接入设备（BRAS/AC）信息的加密串（各家叫法不同：`paramStr`、`challenge`、`page` 等）。

> 踩过的坑：如果直接打开门户根地址，拿到的加密串不含 BRAS 信息，提交后服务端会报
> `53：认证失败，不存在该热点bras配置`。这是本项目最容易被忽略的一步。

### 3. 解析门户页，取出动态参数

门户页通常是 frameset / iframe 结构（登录框在 `mainFrame` 里）。用 profile 里配置的正则，
从 HTML 中提取本次连接的动态参数（每次连接都不一样，不能写死）：

```json
"paramRegex": "paramStr=([^\"'&\\s<>]+)"
```

### 4. 按表单字段 POST 登录接口

浏览器里点「登录」时，表单会 POST 到登录接口。本项目用 profile 描述的字段原样提交：

```json
"submit": {
  "path": "/page_auth.jsp",
  "method": "POST",
  "fields": {
    "UserType": "1",
    "paramStr": "{param}",
    "UserName": "{username}",
    "PassWord": "{password}"
  }
}
```

`{param}` / `{username}` / `{password}` 会在运行时替换成真实值，其余字段原样发送。

### 5. 用返回文字判断结果

不同厂商的返回值五花八门（JSON、跳转、页面文字都有），所以 profile 里配了三组正则：

| 字段 | 作用 |
|---|---|
| `successRegex` | 出现即视为成功（例：`登录成功`） |
| `alreadyOnlineRegex` | 已经在线，视为成功（例：`已在线`） |
| `failRegex` + `failReasonRegex` | 失败，并提取失败原因写进日志 |

三组都没命中时，再探测一次 204 兜底。

### 6. 常驻守护

```
每 20 秒探测一次 → 在线就安静待着（约 15 分钟记一次心跳）
                 → 离线就登录；连续失败 3 次冷却 5 分钟（防止把账号试锁）
```

单实例保护（Mutex）、`stop.flag` 优雅退出、`pid.txt` 便于卸载脚本判断是否在运行。

---

## 支持范围（重要）

**本仓库不附带任何真实学校的配置和真实 IP**。`profiles.json` 里只有一个**占位示例**（地址 `10.0.0.1:8080`，字段是虚构的），只用来演示格式；
**它不是通用工具**，其他学校需要自己加一个 profile（见下节）。

为什么不能通用？因为不同厂商的门户在这些地方完全不同：

| 环节 | 深澜 Srun | 锐捷 ePortal | Dr.COM | 本项目（运营商 JSP 门户） |
|---|---|---|---|---|
| 动态参数 | 加密 `challenge` + 自定义算法 | `page` 参数 | `0MKKey` | `paramStr` |
| 提交地址 | `/srun_portal_pc` | `/eportal/portal/login` | `/drcom/login` | `/page_auth.jsp` |
| 字段名 | `username` / `password` + 一堆加密字段 | `user_account` / `user_password` | `DDDDD` / `upass` | `UserName` / `PassWord` |
| 成功判断 | JSON `res:"ok"` | JSON `result:"success"` | JSON `result:1` | 页面文字「登录成功」 |
| 验证码 | 多数无 | 部分有图形码 | 部分有 | 账号密码通道无验证码 |

所以：**如果你学校用的不是同一套门户，直接改 `profiles/_template.json` 加一个自己的 profile**，
主程序不用动。这也是本项目和其他同类项目的根本区别——把「学校差异」抽成数据，而不是代码。

> 已知覆盖不了的情况：需要执行页面 JS 才能算出签名的门户、强制图形验证码或短信验证码的门户。
> 这类只能改用浏览器自动化（Playwright 一类），本项目不做。

---

## 使用方法（Windows）

### 1. 准备

- Windows 10 / 11
- 无需安装任何东西（纯 PowerShell，系统自带）
- 无需管理员权限

### 2. 安装

1. 把整个文件夹放好（建议纯英文路径，如 `D:\CampusAutoLogin`；**移动后需重新安装**）
2. 双击 **`install.bat`**
3. 按提示：选择学校 profile → 输入账号 → 输入密码（不显示）→ 可选填 WiFi 名称
4. 安装脚本会：
   - 生成 `config.json`
   - 在 Windows「启动」文件夹放一个 3 行的 `CampusAutoLogin.vbs`
   - 立刻在后台启动一次

### 3. 日常

| 想做什么 | 操作 |
|---|---|
| 什么都不做 | 开机登录后自动运行 |
| 改账号密码 | 双击 `change-account.bat` |
| 立刻手动启动 | 双击 `start-now.bat` |
| 看是否在工作 | 打开 `login.log` |
| 关闭自启 | 双击 `uninstall.bat` |

### 4. 验证自启是否生效

重启电脑后看 `login.log` 最后几行有没有 `=== CampusAutoLogin 启动 (profile=...)`。
没有的话多半是安全软件拦了 PowerShell（见「常见问题」）。

---

## 新增一个学校的 profile

### 步骤

1. **抓包**：在浏览器里连上校园网，等认证页出现，按 `F12` → `Network`
   - 勾选 `Preserve log`
   - 输入账号密码点「登录」
   - 找到那条 **POST** 请求（通常叫 `login` / `page_auth.jsp` / `srun_portal_pc` 之类）
   - 右键 → `Copy` → `Copy as cURL`，把内容留好
2. **看三个东西**：
   - 请求地址（路径部分）→ `submit.path`
   - 表单提交了哪些字段、哪些是固定值、哪个是动态参数、账号密码字段叫什么 → `submit.fields`
   - 登录成功 / 失败时页面上有什么字 → `successRegex` / `failRegex`
3. **找动态参数**：在你抓到的认证页 HTML 源码里搜索那个参数名（如 `paramStr=`），
   确认它的值每次连接都会变 → 写进 `paramRegex`
4. **写配置**：两种方式任选
   - 在根目录 `profiles.json` 里加一个键（推荐，改一个文件就行）：
     `"your-school": { ...复制 "_template" 那段改... }`
   - 或者新建 `profiles/your-school.json`，内容就是一个 profile 对象

   然后把 `config.json` 的 `profile` 改成 `your-school`
5. **本地验证**：

   ```powershell
   # 只看能不能抓到门户和动态参数（不提交密码）
   powershell -NoProfile -ExecutionPolicy Bypass -File .\CampusAutoLogin.ps1 -Once -DryRun

   # 真正登录一次（需要先断开网络，让网关把你拦下来）
   powershell -NoProfile -ExecutionPolicy Bypass -File .\CampusAutoLogin.ps1 -Once
   ```
6. 成功后把 profile 提 PR，方便同校同学。

### profile 字段说明

| 字段 | 必填 | 说明 |
|---|---|---|
| `name` | ✅ | 展示用名称 |
| `portalHost` | ✅ | 门户地址，`IP:端口` 或域名（不带 `http://`） |
| `portalUrlPattern` | ✅ | 用来识别「带网关参数的门户地址」的正则 |
| `paramRegex` | ✅ | 从门户页 HTML 提取动态参数的正则（第 1 个捕获组） |
| `submit.path` | ✅ | 登录接口路径，拼接在门户地址后面 |
| `submit.method` | ✅ | 目前只支持 `POST` |
| `submit.fields` | ✅ | 表单字段；支持 `{param}` / `{username}` / `{password}` 占位符 |
| `successRegex` | ✅ | 成功标识 |
| `alreadyOnlineRegex` | ⬜ | 已在线标识（建议填） |
| `failRegex` | ⬜ | 失败标识 |
| `failReasonRegex` | ⬜ | 从失败页提取原因的捕获正则 |
| `notes` | ⬜ | 备注，写你踩过的坑 |

---

## 本项目版本 vs 本地专用版

最初这只是一个给自己学校写的脚本，字段、地址全部写死在代码里。抽成 profile 架构后，两者有这些区别：

| 对比项 | 本地专用版（最初） | 本仓库版（profile 驱动） |
|---|---|---|
| 适配范围 | 只有自己学校，换学校要改代码 | 一个 JSON = 一个学校，主程序不动 |
| 代码结构 | 单文件，字段名硬编码在 `Build-Body` 里 | 引擎 + `profiles.json`（或 `profiles/*.json`），字段由配置描述 |
| 门户发现 | 固定顺序：网关跳转 → 根地址 | 收集所有候选（网关跳转 / 缓存 / 根地址），**逐个尝试直到成功** |
| 动态参数 | 正则写死 `paramStr` | `paramRegex` 可配，任何参数名都行 |
| 结果判断 | 固定匹配「登录成功 / 已在线 / 登录失败」 | 三组正则全部可配 |
| 安装流程 | 直接问账号密码 | 先列 profile 让你选，再问账号密码 |
| 配置文件 | `config.json` 里直接放账号密码 | 仍有 `config.json`（已加入 `.gitignore`），仓库只给 `config.example.json` |
| 支持范围声明 | 无 | README 明确「只提供占位示例，真实适配需自行添加」 |
| 许可证 | 无 | MIT |
| 行为差异 | 只试一个门户地址，失败就重试 | 一次尝试多个候选地址，抗「网关不跳转」的情况 |
| 体积/依赖 | 无依赖 | 同样无依赖，纯 PowerShell + JSON |

**功能上没有缩水**：`example` 的登录逻辑与原版（作者自用版）完全一致，只是从「写死在代码里」搬到了「JSON 里」。

---

## 常见问题

**Q：日志出现 `53：认证失败，不存在该热点bras配置`**

A：这是本项目最容易踩的坑，原因只有一个——**用到了不带网关参数的门户地址**。

认证网关（BRAS/AC）拦你时，会把你重定向到形如 `http://<门户>/?wlanuserip=…&nasip=…&usermac=…` 的地址，门户据此生成一个**绑定接入设备信息**的动态参数（如 `paramStr`）。如果直接打开门户根地址，拿到的参数不含这些信息，提交后服务端就会返回 53。

判断方法：跑一次诊断，看能否解析到带参数的门户地址。

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\CampusAutoLogin.ps1 -Probe
```

- 显示 `✅ 能解析到带参数的门户地址` → 网关能被正常识别，登录应该没问题
- 显示 `❌ 解析不到…` → 网关跳转方式不在支持范围内，或当前其实已经在线（在线时网关不会拦你）
- 日志里动态参数长度偏短（例如 300 字符左右）通常就是没带网关参数；带参数的常见在 450 以上

临时兜底：用 `-PortalUrl` 手动指定带 `wlanuserip`/`nasip` 的完整地址。

**Q：日志出现「读不到无线网卡状态」**
A：当前是有线网，或执行环境权限受限。不影响认证本身（`ssid` 留空即可）。

**Q：开机没有自动登录**
A：先看 `login.log` 有没有新记录。没有的话：
1. 确认「启动」文件夹里有 `CampusAutoLogin.vbs`（`Win+R` 输入 `shell:startup`）
2. 安全软件（卡巴斯基、360、火绒等）可能拦了 PowerShell 脚本执行
   → 把本文件夹加入排除项，并允许 `powershell.exe` 执行脚本
3. 确认文件夹没被移动（移动后自启里的绝对路径失效，重跑 `install.bat`）

**Q：会不会把账号试锁？**
A：连续失败 3 次会冷却 5 分钟（`retryCooldownSec`），不会无限重试。但账号密码填错时仍可能触发学校策略，请先确认密码正确。

**Q：账号密码安全吗？**
A：明文保存在本机 `config.json`，不会上传任何地方。`config.json`、`login.log` 已加入 `.gitignore`。
请不要把这个文件发给别人，也不要提交到仓库。

**Q：为什么不用现成的 XX 项目？**
A：深澜/锐捷/Dr.COM 都有成熟项目（`BitSrunLoginGo`、`zu1k/srun` 等），
本项目针对的是这类**运营商自定义 JSP 门户**，没有现成通用方案。

---

## 目录结构

```
CampusAutoLogin-OSS/
├─ CampusAutoLogin.ps1      主引擎（profile 驱动）
├─ install.ps1 / .bat       安装
├─ change-account.ps1 / .bat  改账号密码
├─ uninstall.ps1 / .bat     关闭自启
├─ start-now.bat            手动启动
├─ config.example.json      配置模板
├─ profiles.json            学校适配合集（含 _template 与占位 example）
├─ LICENSE
└─ README.md
```

> 也支持「一所学校一个文件」：新建 `profiles/<名字>.json`，程序会优先用它。

运行时生成（已忽略）：`config.json`、`login.log`、`pid.txt`、`stop.flag`、`last-portal.txt`、`run-hidden.vbs`

---

## 致谢与相关项目

- 思路参考：[`BitSrunLoginGo`](https://github.com/Mmx233/BitSrunLoginGo)（深澜）、
  [`zu1k/srun`](https://github.com/zu1k/srun)（深澜）、
  [`Campus-Auth`](https://github.com/Misyra/Campus-Auth-rs)（通用门户，浏览器自动化路线）
- 如果你学校是深澜/锐捷/Dr.COM 且能找到对应成熟项目，优先用它们的，比本项目稳。

## License

MIT
