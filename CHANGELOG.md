# Changelog

本文件记录 **iwanime** 的主要版本演进，遵循 [Keep a Changelog](https://keepachangelog.com/zh-CN/1.1.0/) 风格。

> **版本约束**：`versionName` 可自由演进，但 `build-number`（Android ARM64 `versionCode = 2000 + buildNumber`）严格单调递增，确保覆盖安装不丢数据。

---

## [v0.9.1+31] - 2027-01-01

### Added
- **推送更新新增「GitHub 镜像更新（无需 VPN）」**：
  - 应用内更新弹窗与「关于」页均新增 **「GitHub 镜像更新（无需 VPN）」** 入口，自动并发竞速优选最快可用的国内 GitHub 加速镜像节点（`hk.gh-proxy.org` / `cdn.gh-proxy.org` / `gh-proxy.org` / `v6.gh-proxy.org` / `hk.gh-proxy.com` / `gh-proxy.com` / `ghproxy.net`），并直接匹配当前平台安装包（Android `.apk` / Windows `.zip` / Linux `.tar.gz` / iOS `.ipa`）高速下载；
  - 版本检测服务（`VersionService`）同步接入免 VPN 镜像 API 自动回退：无 VPN 环境下无法直连 `api.github.com` 时，依然能自动检测到最新 Release 并弹出更新提醒；
  - 应用内「关于」页新增「参考与致谢」清单与完整免责声明。

---

## [v0.9.0+30] - 2027-01-01

### Added
- **全平台发布支持（Android / iOS / Windows / Linux）**：
  - 新增自动化多平台 Release 流水线（`.github/workflows/release.yml`），推送 `v*` 标签即可自动构建并发布 Android ARM64 正式签名 APK、Windows x64 便携 ZIP、Linux x64 tar.gz 与 iOS ad-hoc 预签 `.ipa`（支持 AltStore / SideStore / Sideloadly / TrollStore），附 `SHA256SUMS.txt`；
  - 统一 Windows、Linux、iOS 的应用标题、元信息与 Bundle ID 为 `iwanime`，并补充 Linux 桌面端无内置 WebView 场景的安全降级提示；
  - 新增 CI 与发布前隐私安全体检闸门（自动拦截敏感密钥文件、非 noreply 邮箱提交及本机绝对路径）。
- **关于页开源仓库链接与应用内更新提醒**：
  - 「关于」页新增开源项目仓库链接（支持浏览器直达与一键复制）及全部版本下载入口；
  - 新增 `VersionService` 自动检测 GitHub Releases 新版本（支持 GitHub API 限流自动降级网页 302 检测），每次启动发现新版本弹出提醒，提供 **「前往更新」「取消」「不再提醒」** 三个操作（仅忽略当前版本，后续更高版本仍会提醒）。

### Changed
- **移除「共同喜欢 / 共享赞」，升级自动并入「共同收藏」**：
  - 清理全站所有跨区「共同喜欢 / 共享赞」按钮与页签（保留各原站自带点赞功能不受影响），统一收口为简洁的 **「共同收藏」**；
  - 应用升级启动时通过 `SharedLibraryService.migrateLegacyLikesToFavorites` 自动将旧版所有「共同喜欢」条目无损合并至「共同收藏」并保留时间顺序。

### Fixed
- **修复「共同收藏」封面丢失问题**：
  - 修复此前对 Iwara / Iwara.ai 封面错误附加 Chrome UA 触发 Cloudflare 403 的问题；
  - 将 Hanime1 与多站共同收藏封面统一接入高速 `SiteImageCacheManager`（Conscrypt HTTP/2 + 实时 Cookie + 备用 CDN + 协议相对路径修复）；
  - 为已收藏但缺失/失效封面的历史条目增加一次性静默补图并回写本地数据库。

---

## [v0.8.4+29] - 2026-12-31

### Fixed
- **Hanime1 视频解析四重自愈引擎（彻底修复 2026-12 改版无法播放并防未来改版失效）**：
  - **第一重（DOM 全属性扫描 + 4K/8K 支持）**：优先读取 2026-12 网站改版后的 `<source data-src="...">`（兼容旧版 `src` 与任意 `data-*` 媒体属性通配扫描，自动跳过 `<track>` 与占位地址），支持 `4K (2160P)` / `8K` 动态识别与降序排序，默认选 1080P（无 1080P 则取最高画质）并支持随时切 4K，修复千分位评论数解析；
  - **第二重（内联脚本 / JSON / Base64 / 下载链深度提取）**：全页面支持 `const/let/var`、Plyr/HLS JSON、JSON-LD、转义斜杠 URL、`atob(...)` Base64 与隐藏表单/直链兜底；
  - **第三重（无头 Chromium 运行时 DOM + 网络嗅探自愈兜底）**：当静态解析均未取到播放源时，自动启动隔离无头 Chromium 跑完页面官方脚本，同步提取渲染后 `<video>/<source>` 与实时 `.mp4`/`.m3u8` 请求（捕获后立即 204 拦截省流）并合并进统一播放器；正常命中静态源时 0ms 额外开销；
  - **第四重（备用 CDN 同步生效）**：备用媒体 CDN 策略同步覆盖 `data-src` 与运行时自愈提取的全部播放源。

---

## [v0.8.3+28] - 2026-12-23

### Added
- **新增原生 `Iwara.ai` 站点（全功能对齐 `iwara.tv`）**：
  - 在站点切换面板视频区将 **`Iwara.ai`** 紧跟 **`Hanime1`** 之后放置（同时兼容已有自定义排序老用户自动插入在 Hanime1 后，支持继续拖拽微调）；
  - 完整复用原生 Iwara 的视频、图库、订阅、社区、排行榜、搜索筛选、极速流式代理与视口预取引擎，通过 `x-site: www.iwara.ai` 动态请求；
  - 新增无重启无缝切站（`AppService.switchIwaraSiteSeamless`），在 `Iwara` / `Iwara.ai` / `Hanime1` / 其余多站间秒级切换且不销毁 Hanime1 与多站保活状态；
  - 跨区共享收藏与点赞新增 `Iwara.ai` 独立来源标识与筛选，点击 `Iwara.ai` 收藏条目自动无缝切至 AI 站上下文打开。

---

## [v0.8.2+27] - 2026-12-22

### Fixed
- **JMComicX 评论区加载与展示**：
  - 升级 `JmcomicService` 默认线路与 API 版本至最新活跃节点，并接入 Android 原生 `NativeHttpBridge`（Conscrypt TLS 1.3 + HTTP/2）降低 VPN 断连与超时；
  - `AesEcbPkcs7.decryptBase64ToString` 开启 `allowMalformed: true`，`decodeApiEnvelope` 增加 JSON 控制字符容错，防止异常字符评论导致整页解析失败；
  - 公开 `/forum` 评论读接口不再附带可能过期的 `AVS` 会话 Cookie，支持 `mode=manhua` → `mode=all` 自动兜底，并在界面展示真实报错与「重试加载 / 自动测速切线」按钮；
  - 完整清洗评论 HTML 壳标签（`<div style=...>`/`<br>`），正确展示昵称、头像、等级、剧透折叠、表情图片与楼中楼回复，并支持点击单条评论直接回复。

### Changed
- **JMComicX 评论区独立成页**：在漫画详情页顶部新增独立可切换标签页（手机端「详情与目录 / 评论区 (N)」，平板横屏右侧「章节与预览 / 评论区 (N)」），同时在顶栏与操作栏提供一键直达入口，无需再滑到页面底部；评论页支持下滑自动加载更多与底部常驻发评/回复栏。
- **Iwara 搜索筛选前置**：将 Iwara 搜索页（入口页与结果页，兼顾手机窄屏与平板宽屏）的「筛选」按钮（含生效条件数角标）直接放到搜索栏右侧紧邻位置，不再沉到底部角落或二级工具行。

---

## [v0.8.1+26] - 2026-12-16

### Fixed
- **WNACG**：新增移动版 HTML（`#classify_container > li` / `ul.col_2` / 搜索 `a.ImgA > span`）与详情页解析，同步兼容桌面版 `.gallary_item`；修复 `////t4.qy0.ru/...` 四斜杠协议相对地址规范化；新增备用镜像 `https://www.wnacg.ru` 并接入自动容灾。
- **CosplayTele**：实现 `cossora.stream` 本地原生 AES-256-CBC（前 16 字节 IV）毫秒级直解，补齐 `Origin/Referer` 请求头；解除 8 条视频上限至 50 条，支持完整文章页与 WordPress 分页补抓；区分多段独立嵌入与站方合并长流标注；修复多视频播放页请求头错位与刷新报错，并在播放器下方新增多视频切换栏。
- **左上角站点切换**：将 `StatefulShellRoute` 的分区同步移至帧后执行并加入 900ms 过渡保护窗口，彻底消除切站回弹至 Iwara；切站自动收起覆盖二级路由与全局抽屉，保证单次点击生效；切换面板运行期记住滚动位置，仅重启应用时复位回 Iwara。

### Added
- CosplayTele 新增官方「视频专区」（分类 850）Tab 与筛选选项。
- `test/multisite_test.dart` 扩充至 37 项单元测试（覆盖 WNACG 移动版、CosplayTele AES-256-CBC 真实负载与多视频提取、`AppZoneService` 过渡保护）。

---

## [v0.8.0+25] - 2026-12-15

### Added
- Android 原生 `NativeHttpBridge.kt`（Conscrypt TLS 1.3 + HTTP/2 回环加速桥）与 `SiteImageCacheManager`（20 线程并发图片缓存池）。
- `SiteHttpClient` 域名限流、GET 请求去重、45s 响应缓存、HTTP 429 `Retry-After` 自动重试、瞬断自动重试与已验证 WebView 会话复用。

### Fixed
- **Gelbooru**：静态 CDN URL 推导避免详情页触发 429 限流，移除单图页并发 HTML 预取。
- **yande.re**：默认秒开高清晰 `sample_url` 并支持一键切换原图，详情零网络即时展示。
- **PornPics**：修复上游提前断开 TCP 连接导致的 `Connection closed before full header`。
- **CosplayTele**：保留 `cossora.stream` 内嵌播放器入口并支持按需提取播放流。

---

## [v0.7.1+24] - 2026-12-14

### Added
- 全面平板漫画适配：横屏双页对开模式（自动 / 始终 / 关闭）、RTL/LTR 方向切换、封面单页与宽跨页自动独页、详情页左右双栏布局、单图站右侧停靠简介面板、平板弹窗式站点切换面板。

---

## [v0.7.0+23] - 2026-12-13

### Added
- 全新 31 站点精简整合与自定义站点拖拽排序（自动持久化）。
- 完整集成 JMComicX 原生 API（发现、排行、搜索、登录与账号片单、多线路测速、离线缓存与自由缩放触屏翻页阅读器）。
- 全站统一 3×3 紧凑网格、单图站上下滑无缝切作、站点筛选系统与共同收藏/点赞。

---

## [v0.3.1+15] - 2026-12-10

### Added
- **Iwara 播放极速引擎**：`NativeVideoProxy.kt`（Conscrypt TLS 1.3 + HTTP/2 回环代理、分片热节点池与 650ms 对冲竞速）、`IwaraViewportPrefetchService` 单线程串行头部预缓与 `IwaraFileSourceClient`。
- **纯内部持久音量**：彻底移除 `volume_controller`，绝不读写系统媒体音量。
- **Hanime1 专区融合**：预热双引擎防盾与统一播放器接入，支持类 PiliPlus 双区平板左侧 `NavigationRail` 布局。
