# DSH Go 1.9.2 · Windows / Android 验证构建

基于上游 v1.9.x 的分支构建产物，供切机验证使用。

## 本次变更

- **移除 HTTP Basic 认证**：旧的 fork 自有 HTTP(S)+Basic 认证主机路径已删除，不再使用用户名/密码。
- **官方远程接入**：并入上游 ds-harness-remote（账号登录、Noise IK 端到端加密、设备配对、Server Control dsh.r2049.cn）。远程主机页置顶「DSH Remote 账号」区。
- **直连 HTTP(S) 主机**（官方认证，无中继）：
  - **配对码**（默认）：填服务器地址 → 申请配对 → 呈现 8 位码 → 已登录设备批准 → 自动登录
  - **Token**：粘贴 `https://server/?token=xxx` 链接
  - 注意：launch token 绑定签发 host:port；反向代理后的服务器请用配对码。
- **Windows 桌面保留**：main_desktop / WebView2 / 托盘 / 通知 完整保留。

## 下载

| 平台 | 文件 | 说明 |
|---|---|---|
| Android | app-arm64-release.apk | release 签名 |
| Windows x64 | dsh-windows-x64 | DSH Go.exe |
| Windows ARM64 | dsh-windows-arm64 | DSH Go.exe |

## 迁移

- 旧 HTTP Basic 主机配置失效（已移除），重新添加（配对码 / token / DSH Remote 账号）。
- 无数据迁移（主机配置重新添加）。

## 已知限制

- 设备名：原生 App 设备显示 kind 级名（"手机"），model 名需服务端支持。
- 代理后服务器：token 登录 401（host:port 绑定），用配对码。
