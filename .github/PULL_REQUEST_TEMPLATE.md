## 变更摘要
-

## 工程红线自检
- [ ] 未改动 `lib/app/hanime/` 的核心播放逻辑
- [ ] 未读写手机系统媒体音量
- [ ] 未提交 `keystore.jks`、`local.properties`、`.apk` 等敏感或产物文件
- [ ] 若涉及发版，已严格递增 `pubspec.yaml` 的 `build-number` 并同步更新 `CHANGELOG.md`

## 验证记录
- [ ] `flutter analyze --no-pub --no-fatal-infos`
- [ ] `flutter test --no-pub test/hanime_integration_test.dart test/multisite_test.dart`
