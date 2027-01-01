<div align="center">

<img src="assets/icon/launcher_icon_v2.png" alt="iwanime logo" width="96"/>

# iwanime

**基于 Flutter 与原生高速代理构建的跨平台多站点视频 · 漫画 · 写真聚合客户端**

![Version](https://img.shields.io/badge/version-v0.9.1%2B31-FF4081?style=flat)
![Flutter](https://img.shields.io/badge/Flutter-3.50.1-02569B?style=flat&logo=flutter&logoColor=white)
![Dart](https://img.shields.io/badge/Dart-%5E3.8-0175C2?style=flat&logo=dart&logoColor=white)
![Platforms](https://img.shields.io/badge/Platforms-Android%20%7C%20iOS%20%7C%20Windows%20%7C%20Linux-3DDC84?style=flat)
![License](https://img.shields.io/badge/License-MIT-0877d2?style=flat)

</div>

---

## 简介

**iwanime** 是一款基于 **Flutter** 构建的开源跨平台多站点视频 · 漫画 · 写真聚合客户端（支持 Android / iOS / Windows / Linux），采用统一播放器、统一漫画/单图阅读器、跨站 **共同收藏**、**共同下载**、全站排行榜、应用内更新检测与平板/桌面端大屏自适应布局。

> [!WARNING]
> **R-18 提示与核心免责**：本项目仅用于学习交流与技术研究，不托管任何媒体资源。部分第三方站点可能包含仅限成年人浏览的内容，使用前请务必完整阅读下方 [免责声明](#免责声明disclaimer)。

---

## 参考与致谢（Referenced Projects）

本项目在架构设计、站点协议、交互体验与大屏适配过程中，参考并借鉴了以下优秀开源与社区作品，谨向各项目作者及贡献者致谢：

| 项目名称 | 开源协议 / 类型 | 参考内容 |
| :--- | :---: | :--- |
| **[LoveIwara](https://github.com/FoxSensei001/LoveIwara)** | MIT | 本项目的核心上游基础架构，提供 Flutter 跨平台工程框架、原生 Iwara 完整功能模块、统一 `media_kit` 播放器及桌面端基础能力 |
| **[Han1meViewer](https://github.com/YenalyLiew/Han1meViewer)**（及社区维护分支） | GPL-3.0 | Hanime1 专区的数据模型、搜索筛选项结构与页面解析协议参考 |
| **[JMComicX](https://github.com/Sakura-TWT/JMComicX)** | 开源项目 | JMComic（禁漫）原生 API 协议、图片反混淆还原逻辑、评论区交互及自由缩放/点按翻页漫画阅读器体验参考 |
| **[PiliPlus](https://github.com/bggRGjQaUbCoE/PiliPlus)** | GPL-3.0 | 平板与桌面大屏响应式布局思路参考（左侧 `NavigationRail`、多列自适应网格与横屏双栏详情页） |
| **[Hentai-Park](https://github.com/twobirdsfly/Hentai-Park)** | 开源项目 | 多站点媒体聚合目录、跨站统一浏览与排行榜组织方式参考 |
| **Rule34Video / R34V 等社区客户端** | 社区作品 | 多站点切换面板分组展示与常见站点防盾访问思路参考 |

同时感谢 `Flutter`、`media_kit`（`libmpv`）、`Dio`、`flutter_inappwebview`、`Conscrypt`、`photo_view`、`sqlite3` 等底层开源生态项目。

> 如上述列举存在遗漏或署名需要调整，欢迎提交 Issue 告知，我们将第一时间补充修正。

---

## 下载安装

前往 [Releases](https://github.com/DANZIPIZI/iwanime/releases/latest) 下载对应平台安装包：

| 平台 | 安装包 | 说明 |
| :--- | :--- | :--- |
| **Android (ARM64)** | `iwanime_v*_android_arm64.apk` | 正式签名包，支持直接覆盖安装不丢数据 |
| **iOS (ARM64)** | `iwanime_v*_ios_unsigned.ipa` | 已做内嵌框架 ad-hoc 预签，可使用 AltStore / SideStore / Sideloadly / TrollStore 自签安装 |
| **Windows (x64)** | `iwanime_v*_windows_x64.zip` | 便携版，解压后直接运行 |
| **Linux (x64)** | `iwanime_v*_linux_x64.tar.gz` | 解压后运行，需系统已安装 GTK3 与 `libmpv` |

---

## 核心特性

### 1. 多站点统一架构（共 32 个内置站点）
通过顶部 / 左侧统一站点切换面板一键切换（支持自定义拖拽排序、分组置顶、会话期位置记忆，重启应用自动复位至 Iwara）：

| 分区 | 数量 | 内置站点 |
| :--- | :---: | :--- |
| **视频区** | 16 | Rule34Video、Hanime1（四重自愈解析 + 预热双引擎）、Iwara.ai（原生全功能对齐 iwara.tv）、Iwara（原生完整保活）、MissAV、Jable、rou.video、Pornhub、HentaiHaven、123AV、SupJav、xHamster、SpankBang、Thumbzilla、KoreanBJ、CamWhoresBay |
| **漫画 / 二次元单图** | 9 | E-Hentai、ExHentai、nhentai、Hitomi、WNACG（移动/桌面双解析 + 镜像容灾）、JMComic（完整 JMComicX 原生 API 与独立评论页）、哔咔漫画、yande.re、Gelbooru |
| **写真区** | 7 | 4KHD、Everia、4KUp、GalleryEpic、CosplayTele（本地 AES-256-CBC 秒解内嵌视频 + 视频专区）、NudeCosplay、PornPics |

- 每个站点均内置 **发现 / 排行榜 / 搜索 / 筛选 / 共同收藏** 完整功能。
- 跨站 **共同收藏**（`SharedLibraryPage`，自动修复失效封面）与统一 **我的下载** 中心。
- **应用内更新检测**：启动自动检查 GitHub Releases 新版本（支持国内免 VPN 镜像回退检查），更新弹窗提供 **「GitHub 镜像更新（无需 VPN）」**（自动竞速优选最快可用镜像直链下载）、**「前往更新（GitHub 官方）」**、**「取消」** 与 **「不再提醒」**。

### 2. 统一极速播放器与纯内部音量
- 全部视频站点统一复用 `MyVideoScreen` / `MyVideoStateController`（`media_kit` / `libmpv`）：支持手势调节、倍速、全屏横屏、多线路/选集切换与自动容灾。
- **纯内部持久音量**：绝不读写系统媒体音量，物理音量键完全归系统原生控制；内部采用非线性音量曲线（`1%` 极轻、默认 `20%`、`100%` 满格）跨视频持久化。
- **Iwara / Iwara.ai 播放极速引擎**：
  - `NativeVideoProxy.kt`：Android 原生 Conscrypt TLS 1.3 + HTTP/2 回环代理，按分片自学习热节点并冷却坏节点，单流竞速 + 650ms 对冲。
  - `IwaraViewportPrefetchService`：滑动停顿轻量元数据预取 + 单线程串行头部预缓，点按即时取消无关任务，切区自动暂停。
- **全站原生加速网络栈**：
  - `NativeHttpBridge.kt`：Android 原生 Conscrypt TLS 1.3 + HTTP/2 回环桥接与 `SiteImageCacheManager` 20 线程图片并发池（14 天 1800 张磁盘缓存）。
  - `SiteHttpClient`：按域名限流、同 URL 请求去重、HTTP 429 自动退避重试、瞬断自动重试与已验证 WebView 会话复用。

### 3. 漫画阅读器与平板/桌面大屏适配
- **JMComicX 级阅读体验**：支持从任意预览图定位起读、自由双指/双击焦点缩放、左半屏上一页 / 右半屏下一页点按翻页、单图站上下滑动无缝切换作品。
- **大屏适配（类 PiliPlus + 平板漫画布局）**：
  - 默认屏幕宽度 `>= 600dp` 自动启用（可在「布局设置」切换自动/强制开启/关闭与网格密度）。
  - 左侧统一 `NavigationRail`、多列自适应网格、视频/画廊横屏双栏详情页、平板漫画横屏智能双页对开（自动/始终/关闭、RTL/LTR 翻页、封面单页、宽跨页自动单页显示）。

---

## 目录结构

```text
.
├── .github/workflows/
│   ├── ci.yml                        # 隐私体检、静态分析与单元测试 CI
│   └── release.yml                   # Android / iOS / Windows / Linux 全平台自动发布
├── android/app/src/main/kotlin/m/c/g/a/i_iwara/
│   ├── MainActivity.kt               # 主 Activity 与原生桥生命周期管理
│   ├── NativeVideoProxy.kt           # Iwara 原生 Conscrypt HTTP/2 视频代理与热节点池
│   └── NativeHttpBridge.kt           # 多站原生 TLS 1.3 / HTTP/2 通用请求与图床加速桥
├── lib/
│   ├── app/
│   │   ├── hanime/                   # Hanime1 独立专区（保活壳层、四重自愈解析与双引擎）
│   │   ├── multisite/                # 29 个扩展站点适配器、JMComicX 引擎、通用阅读器与详情页
│   │   ├── services/                 # AppZoneService、SharedLibraryService、VersionService 等
│   │   ├── ui/                       # Iwara 主体 UI、统一播放器、跨区组件与大屏布局
│   │   └── utils/                    # TabletLayoutUtils 等公共工具
│   └── utils/mpv_tuning.dart         # libmpv 播放调优参数
├── test/
│   ├── hanime_integration_test.dart  # Hanime1、升级迁移与版本检测集成测试
│   └── multisite_test.dart           # 32 站点解析、代理、阅读器与切区单元测试
├── CHANGELOG.md                      # 版本变更日志
├── CONTRIBUTING.md                   # 开发规范与工程红线
├── SECURITY.md                       # 安全与隐私策略
└── LICENSE                           # MIT 开源许可证
```

---

## 本地构建与打包

### 环境要求
- **Flutter**：`3.50.1`（Dart `^3.8.0`）
- **Android**：JDK 21 + Android SDK（`compileSdk 36` / `build-tools 36.0.0` / `NDK 27.0.12077973`）
- **Windows**：Visual Studio 2022 Desktop C++ workload
- **Linux**：`clang cmake ninja-build pkg-config libgtk-3-dev liblzma-dev libsecret-1-dev libasound2-dev libmpv-dev mpv libnotify-dev`
- **iOS**：macOS + Xcode 26+

### 静态检查与单元测试
```bash
flutter analyze --no-pub --no-fatal-infos
flutter test --no-pub test/hanime_integration_test.dart test/multisite_test.dart
```

### 发布流程（全平台自动构建）
1. 递增 `pubspec.yaml` 中的 `version: x.y.z+N`（`N` 严格单调递增），同步更新 `lib/common/constants.dart` 与 `CHANGELOG.md`。
2. 推送带 `v` 前缀的标签（如 `git tag -a v0.9.0 -m "iwanime v0.9.0+30" && git push origin v0.9.0`），GitHub Actions 将自动执行隐私体检、单元测试并构建发布 Android / Windows / Linux / iOS 全平台安装包。

---

## 免责声明（Disclaimer）

1. **项目性质与学习用途**：本软件（**iwanime**）及本仓库全部源代码仅用于个人学习、跨平台客户端技术研究与开源交流，**严禁用于任何商业盈利、非法分发或违反法律法规的用途**。
2. **非官方与无隶属声明**：本项目为独立的第三方开源客户端，与上述任何参考项目以及应用内可访问的任何第三方网站均无隶属、合作、官方授权或背书关系。
3. **内容不托管与版权归属**：本软件与本仓库**不制作、不上传、不托管、不存储、不传播**任何音视频、漫画、图片、字幕或评论资源。应用内展示的所有内容均由用户主动通过公开网络实时请求对应第三方站点获取，全部内容的版权、商标权与合法性均归原站点及原作者所有。若任何权利人或站点认为本项目中的适配逻辑存在不妥，请通过 GitHub Issues 联系我们，我们将在核实后第一时间移除相关适配代码。
4. **年龄限制与合规自负**：部分第三方站点可能包含仅限成年人（18+ / R-18）浏览的内容。使用者必须确保已年满所在国家或地区的法定成年年龄，并严格遵守当地法律法规及目标站点服务条款。因使用本软件访问、浏览、下载、缓存或二次传播第三方内容所引起的一切法律责任、纠纷与后果，均由使用者自行承担，开发者不承担任何直接或间接的法律责任。
5. **隐私与本地数据边界**：本软件不内置任何广告、数据分析或远程遥测，**不收集、不回传**任何用户身份信息或账号凭证；所有登录 Cookie、浏览历史、共同收藏与下载文件均仅保存在用户个人设备的本地沙盒中。
6. **使用即同意**：下载、编译、分发或运行本软件，即视为您已完整阅读、理解并同意本免责声明的全部条款；如您不同意其中任何内容，请立即停止使用并彻底删除本软件及相关源码。

---

## 开源许可

- 本项目遵循 [MIT License](LICENSE) 开源协议发布。
- 上游及第三方依赖各自保留其原有版权与开源许可证。
