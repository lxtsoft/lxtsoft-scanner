# Windows 侧签名安装指南（无需苹果电脑）

本指南配合 `.github/workflows/ios-build.yml` 使用：云端 macOS 编译出 `LXTsoftScan-unsigned.ipa` 后，在你的 Windows 电脑上用 Sideloadly 以**自己的 Apple ID** 签名并安装到 iPhone。全程不需要 Mac，也不需要付费开发者账号。

## 1. 前置准备

| 项目 | 要求 |
|---|---|
| 电脑 | Windows 7 及以上（建议 Windows 10/11 64 位），可联网 |
| 手机 | iPhone，iOS 15.0 及以上，未越狱 |
| 数据线 | 可传输数据的 USB 线 |
| Apple ID | 任意正常状态的个人账号；开启双重认证的需能接收验证码 |
| 驱动 | 安装 Apple 官网版 iTunes（**不要**用 Microsoft Store 版；如已装 Store 版请先卸载） |
| 签名工具 | Sideloadly 官网下载 `SideloadlySetup64.exe`：https://sideloadly.me/start/ |

> 说明：Sideloadly 仅用于以你自己的 Apple ID 为自编译 App 签名；请勿向第三方提供 Apple ID 密码。

## 2. 获取未签名 IPA

**方式 A（推荐）：固定直链，免登录、地址永久不变**

每轮构建成功后，CI 自动把最新 IPA 覆盖发布到同一个地址，直接下载即可（无需登录 GitHub）：

```
https://github.com/lxtsoft/lxtsoft-scanner/releases/download/latest/LXTsoftScan-unsigned.ipa
```

也可打开 Release 页面查看说明：https://github.com/lxtsoft/lxtsoft-scanner/releases/tag/latest

> 该地址始终指向最新一次成功构建；每轮推送后自动更新，无需更换链接、无需每次去 Actions 页面找 Artifact。

**方式 B：GitHub Actions Artifact（需登录仓库账号）**

1. 将本工程目录推送到你自己的 GitHub 公开仓库（标准 macOS runner 对公开仓库免费）。
2. 进入仓库 **Actions** → 选择 **构建未签名 IPA（LXTsoft全能扫描）** → 点击 **Run workflow**。
3. 构建完成后，在运行详情页底部 **Artifacts** 下载 `LXTsoftScan-unsigned-ipa`，解压得到 `LXTsoftScan-unsigned.ipa`。
   - Artifact 保留期 30 天，且下载需要登录 GitHub 账号；**日常安装请优先用方式 A**。

> 补充：若不便登录 GitHub，也可用第三方免登录镜像服务 `https://nightly.link/<owner>/<repo>/actions/runs/<run_id>/LXTsoftScan-unsigned-ipa.zip` 下载对应运行轮的 Artifact（ZIP，需解压）；此服务非官方，仅作备用。

## 3. 签名并安装到 iPhone

1. 用 USB 连接 iPhone，解锁手机；弹出「信任此电脑」时点**信任**并输入锁屏密码。
2. 打开 Sideloadly：
   - **iDevice**：选择识别到的 iPhone；
   - **Apple account**：填写你的 Apple ID 邮箱；
   - 将 `LXTsoftScan-unsigned.ipa` 拖入 IPA 选择框。
3. 点击 **Start**，按提示输入 Apple ID 密码与双重认证验证码。
4. 等待签名与安装完成（通常 1–3 分钟）。
5. 在 iPhone 上进入 **设置 → 通用 → VPN 与设备管理**，点击你的 Apple ID 对应描述文件，选择**信任**。
6. 回到主屏幕打开「LXTsoft全能扫描」，允许相机与照片访问权限。

## 4. 签名时效与自动续签

| 账号类型 | 有效期 | 说明 |
|---|---|---|
| 免费 Apple ID | **7 天** | 同时最多安装 3 个自签 App；7 天后 App 无法打开，需重签 |
| 付费 Apple Developer 账号 | **1 年** | 无 3 个 App 上限；在 Sideloadly 登录付费账号即可 |

**开启自动刷新（免费账号推荐）**：Sideloadly 内置后台自动刷新服务，可在 Settings 中启用并设置刷新周期（建议设为每 6 天一次），到期前自动重签，无需手动干预；保持电脑开机并联网，USB 首次配对后可切换 Wi-Fi 刷新。若多日未开机导致过期，重新插线打开 Sideloadly 再点一次 **Start** 即可恢复，**无需卸载 App，已保存的扫描文档通常保留**（建议重要文档仍及时导出备份）。

**离线使用不受影响**：重签需要电脑联网连接 Apple 签名服务器；App 日常运行、扫描、增强、对比与 PDF 导出均可完全离线（飞行模式）使用。

## 5. 常见问题

| 现象 | 处理 |
|---|---|
| Sideloadly 识别不到 iPhone | 确认已安装官网版 iTunes 而非 Microsoft Store 版；重插数据线并在手机上点「信任此电脑」 |
| Apple ID 登录报 401 / 验证码失败 | 升级到最新版 Sideloadly（v0.70.1 及以上已修复相关认证问题） |
| 提示 `com.lxtsoft.scanner` 已存在或冲突 | 该 Bundle ID 被其他自签 App 占用；可在 Sideloadly 中修改 Bundle ID，或删除旧的自签 App |
| 打开 App 闪退 | 先检查是否到期重签；仍闪退请把手机系统版本、Sideloadly 日志反馈，由我定位修复 |
| 免费账号提示 App 数量已达上限 | 删除一个已自签 App 后再安装，或改用付费开发者账号 |
| 云端构建失败 | 在 Actions 日志中复制 `xcodebuild error:` 附近的完整报错反馈给我，由我修复源码并重新触发 |

## 6. 与验收清单的衔接

安装成功后，按 `docs/ACCEPTANCE_CHECKLIST.md` 的 28 条逐条实测，将「编号 + 通过/失败 + 现象」反馈给我；失败项由我修复源码并重新触发云端构建，下载新 IPA 后覆盖安装即可。
