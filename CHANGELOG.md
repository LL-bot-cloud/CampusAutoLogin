# 更新日志

## v1.1.0 — 2026-11-28

> **已在真实校园网环境验证通过**：此前稳定报 `53：不存在该热点bras配置` 的机器，升级到本版本后恢复正常自动登录。

### 修复

- **网关跳转解析失败，导致认证报错 `53：认证失败，不存在该热点bras配置`**

  部分环境下认证网关不返回 302，旧逻辑只能退回「门户根地址」。这样生成的动态参数（如 `paramStr`）不含接入设备（BRAS/AC）信息，提交时服务端直接拒绝。

  现在会：

  - 依次尝试多个连通性探测地址（小米 204 / 微软 connecttest / 谷歌 204 / 1.1.1.1）
  - 允许跟随跳转，并从**跳转后的最终 URL** 里提取参数
  - 解析页面内的 `meta refresh`、`location.href`、`location.replace` 等跳转
  - 兼容以异常形式返回的 `302 Location`

- **中文 SSID 读成乱码，误判「当前连的不是目标网络」**

  `netsh wlan show interfaces` 的输出是系统 OEM 编码（中文系统为 GBK）。未按 GBK 解码时中文 SSID 会变成乱码，脚本比对失败就"保持不动"，不会去连目标网络。

  现在读取前会把 `[Console]::OutputEncoding` 切到 936，读完还原；并且对乱码结果做了容错，不会再因为编码问题误判。

### 新增

- **`-Probe` 诊断模式**

  一次性打印各探测地址的真实返回（状态码、跳转后的地址、页面文字），以及最终能否解析到带参数的门户地址。用来快速判断问题出在网关、账号还是配置。

  ```powershell
  powershell -NoProfile -ExecutionPolicy Bypass -File .\CampusAutoLogin.ps1 -Probe
  ```

  输出示例：

  ```
  [PROBE] http://connect.rom.miui.com/generate_204 -> HTTP 302  Location=http://<portal>/?wlanuserip=...
  [PROBE] http://www.msftconnecttest.com/connecttest.txt -> HTTP 200  最终地址=...
  ✅ 能解析到带参数的门户地址: http://<portal>/?wlanuserip=...
  ```

### 建议

排查认证失败时，先跑 `-Probe`，再跑 `-Once -DryRun`，最后才跑 `-Once` 真登录。三层顺序能把「网络层 / 参数层 / 账号层」的问题分开。

---

## v1.0.0 — 初始版本

- profile 驱动的六步认证流程：探测 → 网关跳转 → 动态参数 → POST 登录 → 结果判定 → 常驻守护
- 开机自启（启动文件夹，无需管理员权限）、断线自动重连、单实例保护、连续失败冷却
- 安装 / 修改账号密码 / 卸载 三个交互脚本
- 学校差异全部放在 `profiles.json`，主程序不随学校变化
