# 构建与自行签名说明

## 1. 环境与条件

| 项目 | 要求 |
|---|---|
| 操作系统 | macOS（本机为 Windows，未执行任何编译） |
| 开发工具 | Xcode 13.0 及以上（建议 Xcode 15），含 iOS 15.0 SDK |
| 最低部署目标 | iOS 15.0 |
| 设备范围 | iPhone（`TARGETED_DEVICE_FAMILY = 1`） |
| Bundle ID | `com.lxtsoft.scanner` |
| 签名 | Apple ID 个人免费签名（7 天有效）、付费开发者账号或企业证书；亦可导出未签名 `.app` 交给第三方自签工具 |
| Swift 版本 | Swift 5.0 语言模式，兼容 Xcode 13–15 |

## 1.5 方案 A：无苹果电脑的云端构建 + Windows 自签（当前选定）

无需拥有 Mac 或安装 Xcode，按以下链路即可产出可安装的未签名 IPA：

1. 将工程推送至你自己的 GitHub **公开仓库**（标准 macOS runner 免费；私有仓库消耗每月免费分钟额度，超出后按分钟计费）。
2. 在仓库 **Actions → 构建未签名 IPA（LXTsoft全能扫描）→ Run workflow** 手动触发。
3. 工作流在 `macos-15` runner 上调用共享 Scheme `LXTsoft全能扫描` 执行 `xcodebuild`（`CODE_SIGNING_ALLOWED=NO`），再由 `docs/package_unsigned_ipa.sh` 打包为 `LXTsoftScan-unsigned.ipa` 并上传为 Artifact。
4. 下载 IPA，在 Windows 上用 Sideloadly 以免费 Apple ID 签名安装（有效期 7 天，可开启自动刷新续签）。
5. 详细步骤与常见问题见 `docs/WINDOWS_SIDELOAD_GUIDE.md`；构建报错请将 Actions 日志中的完整错误反馈修复。

共享 Scheme 位于 `LXTsoft全能扫描.xcodeproj/xcshareddata/xcschemes/LXTsoft全能扫描.xcscheme`，由 `docs/generate_pbxproj.py` 一并生成，重新生成工程索引时会自动同步。

## 2. 打开与首次配置

1. 在 macOS 上双击打开 `LXTsoft全能扫描.xcodeproj`。
2. 选中 Target「LXTsoft全能扫描」→ **Signing & Capabilities**：
   - 勾选 **Automatically manage signing**，选择你的 **Team**；确认 Bundle Identifier 为 `com.lxtsoft.scanner`。若该 ID 已被占用，可改为未被占用的反向域名（如 `com.<你的标识>.scanner`）。
   - 若使用第三方自签工具且要求未签名包，则取消自动签名或在导出时选择不嵌入 provisioning profile。
3. 连接 iPhone，在 Scheme 选择器中选择你的设备，点击 **Run** 进行首次编译与安装。
4. 若后续新增或删除 `.swift` 文件，可在工程目录运行 `python3 docs/generate_pbxproj.py` 重新生成 `project.pbxproj` 文件索引。

## 3. 生成标准 IPA

图形界面方式：
1. Scheme 选择 **Any iOS Device (arm64)**。
2. 菜单 **Product → Archive**。
3. 归档完成后点击 **Distribute App** → 选择 **Development** 或 **Ad Hoc** → 按向导选择签名与导出，得到 `.ipa`。

命令行方式（在 `LXTsoft全能扫描/` 目录执行）：

```bash
xcodebuild -project "LXTsoft全能扫描.xcodeproj" \
  -scheme "LXTsoft全能扫描" \
  -configuration Release \
  -sdk iphoneos \
  -destination 'generic/platform=iOS' \
  -archivePath ./build/LXTsoftScan.xcarchive archive

cat > ./ExportOptions.plist <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key><string>development</string>
  <key>signingStyle</key><string>automatic</string>
  <key>teamID</key><string>请填写你的 Team ID</string>
  <key>stripSwiftSymbols</key><true/>
</dict>
</plist>
EOF

xcodebuild -exportArchive \
  -archivePath ./build/LXTsoftScan.xcarchive \
  -exportOptionsPlist ./ExportOptions.plist \
  -exportPath ./build/ipa
```

## 4. 生成未签名 `.app`

部分自签工具要求未签名的 `.app` 目录而非 IPA：

1. 先按上述步骤 Archive。
2. **Distribute App → Development → Distribution Options** 中按工具要求选择不包含代码签名资源；或在 Xcode **Products** 目录直接取得构建后的 `.app`。
3. 按你所用工具（AltStore / Sideloadly / 爱思助手等）的说明，移除 `embedded.mobileprovision` 与 `Entitlements.plist`（如工具要求）后打包。
4. **注意**：不同工具对目录结构与签名状态的要求并不一致，请以实际工具说明为准；本工程不预设任何特定第三方工具的私有格式。

## 5. 权限与隐私配置

`Info.plist` 已声明：

- `NSCameraUsageDescription`：用于拍摄纸质文档并生成扫描件，照片仅在设备本地处理。
- `NSPhotoLibraryUsageDescription`：用于从相册导入文档照片。
- `NSPhotoLibraryAddUsageDescription`：用于将扫描结果与导出图片保存到相册。

应用默认在设备本地处理所有文件，不上传云端，不强制登录，无广告，无第三方分析 SDK。

## 6. 构建限制声明

本源码工程在 Windows 环境下编写，未经过 Xcode 编译、归档或真机安装验证。首次打开工程如遇编译器报错、Swift 版本差异或签名配置问题，请将完整报错反馈，以便逐项修复。
