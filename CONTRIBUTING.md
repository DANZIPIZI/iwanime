# Contributing & Engineering Guidelines

本文档记录维护 **iwanime** 时必须遵守的工程规范与红线约束。

## 工程红线（严禁破坏）

1. **禁止改动 Hanime1 播放逻辑**：`lib/app/hanime/` 保持预热双引擎与 `isExternalStreamMode == true` 的单流直连，避免破坏过盾与起播稳定性。
2. **禁止读写手机系统媒体音量**：所有音量调节严格限制在播放器内部 `libmpv` 曲线内，物理音量键归系统原生管理。
3. **禁止在 `IwaraFileSourceClient` 伪造 Chrome UA**：Dart BoringSSL 配合浏览器 UA 访问 `filesq.iwara.tv` 会触发 Cloudflare 延迟或 403，必须保持默认 UA。
4. **禁止恢复多线程并发后台视频预取**：后台预缓必须保持单线程串行、启动保护期及切区自动暂停，防止拥塞 VPN 链路。
5. **禁止将密钥、本地配置、产物与个人隐私提交入库**：`android/app/keystore.jks`、`android/local.properties`、`key.properties`、`*.apk`、`*.aab`、`*.ipa` 与 `.env*` 严禁进入 Git 历史；提交者邮箱必须使用 `@users.noreply.github.com`。

## 版本号规范

- 每次正式构建必须**严格递增** `build-number`（例如 `+29` → `+30`，对应 ARM64 `versionCode` 递增），确保 Android 覆盖安装不丢失用户数据。
- 需同步更新 `pubspec.yaml` 的 `version:`、`lib/common/constants.dart` 的 `VERSION` / `BUILD_NUMBER` 与本地 `android/local.properties` 中的 `flutter.versionName` / `flutter.versionCode`。
- 发布产物文件名可携带版本与平台后缀（如 `iwanime_v0.9.0_android_arm64.apk`），但安装后的应用名始终保持纯 `iwanime`。

## 提交前检查清单

1. 运行静态分析，确保修改文件无 error 与 warning：
   ```bash
   flutter analyze --no-pub --no-fatal-infos <changed_files>
   ```
2. 运行核心单元测试，确保全部通过：
   ```bash
   flutter test --no-pub test/hanime_integration_test.dart test/multisite_test.dart
   ```
3. 更新 [CHANGELOG.md](CHANGELOG.md) 对应条目。
4. 确认 `git status` 中不含任何 `.jks`、`local.properties`、`.apk` 或隐私配置。
