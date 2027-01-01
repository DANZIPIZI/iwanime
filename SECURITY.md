# Security & Privacy Policy

## 仓库与构建安全

- **本仓库为公开开源仓库**，请勿在任何提交、Issue 或 PR 中粘贴真实签名密码、个人邮箱、个人 Cookie、代理订阅链接或账号凭证。
- Git 提交与标签统一启用 `@users.noreply.github.com` 隐私邮箱，且 CI / Release 流水线内置 **Privacy & Secret Audit** 自动化闸门，强制拦截敏感密钥文件、非 noreply 邮箱提交、本机绝对路径与令牌泄漏。
- Android 发布签名密钥（`android/app/keystore.jks`）与本地路径配置（`android/local.properties`）已通过 `.gitignore` 强制排除；GitHub Actions 自动发布统一通过加密 Repository Secrets（`ANDROID_KEYSTORE_BASE64`、`KEYSTORE_PASSWORD`、`KEY_ALIAS`、`KEY_PASSWORD`）在构建期临时注入并在签名完成后立即销毁。

## 客户端隐私边界

- 所有用户登录态、站点 Cookie、浏览历史、共同收藏与下载记录仅存储在目标设备的应用私有沙盒目录中，**绝不会打入任何平台发布包**。
- 发布包仅包含应用代码与公开资源，Android 签名证书使用不含个人身份信息的通用字段。
- 分享安装包时仅分享 Releases 中的干净构建产物（如 `iwanime_v*_android_arm64.apk` / `iwanime_v*_windows_x64.zip` / `iwanime_v*_linux_x64.tar.gz` / `iwanime_v*_ios_unsigned.ipa`），切勿分享含应用数据的整包备份或签名密钥文件。

## 问题反馈

如发现依赖漏洞或意外的敏感信息暴露，请通过 GitHub Security Advisory（私密漏洞报告）或仓库 Issues 反馈并及时轮换对应凭证。
