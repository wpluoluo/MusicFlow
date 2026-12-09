# 引用与致谢

MusicFlow 自己没有实现任何音乐平台的接口，也没有自己写音频解码。这两件事都站在别人的工作之上。下面是实际用到的项目，以及它们各自承担什么。

## 核心依赖

### 音乐平台客户端（Go）

**[`github.com/guohuiyuan/music-lib`](https://github.com/guohuiyuan/music-lib)**

整个引擎最关键的依赖。网易云、QQ、酷狗、酷我、咪咕五个平台的搜索、歌单、榜单、播放地址解析、歌词都由它提供。没有它就没有这个项目——引擎自己的代码主要在聚合、去重、缓存、库管理和网络适配。

该项目的许可证见其仓库，使用与分发时请一并遵守。

### 音频播放（Flutter）

| 项目 | 作用 |
| --- | --- |
| [`just_audio`](https://github.com/ryanheise/just_audio) | 播放器抽象层，统一播放控制与状态流 |
| [`media_kit`](https://github.com/media-kit/media-kit) / libmpv | 桌面端实际解码后端，同时提供均衡器所需的音频滤镜链 |
| [`just_audio_media_kit`](https://github.com/media-kit/just_audio_media_kit) | 把 media_kit 接到 just_audio 上 |
| [`audio_service`](https://github.com/ryanheise/audio_service) | 安卓后台播放与媒体会话，车机通过它拿到曲名与封面 |
| [`audio_session`](https://github.com/ryanheise/audio_session) | 音频焦点与中断处理（来电、其他应用播放） |
| [`wakelock_plus`](https://github.com/fluttercommunity/wakelock_plus) | 车载模式下保持屏幕常亮 |

### 界面与基础库（Flutter）

| 项目 | 作用 |
| --- | --- |
| [`provider`](https://github.com/rrousselGit/provider) | 状态管理 |
| [`shared_preferences`](https://github.com/flutter/packages/tree/main/packages/shared_preferences) | 轻量偏好存储 |
| [`cached_network_image`](https://github.com/Baseflow/flutter_cached_network_image) | 封面加载与磁盘缓存 |
| [`palette_generator`](https://github.com/flutter/packages/tree/main/packages/palette_generator) | 从专辑封面提取主色 |
| [`window_manager`](https://github.com/leanflutter/window_manager) | 桌面端无边框窗口与自定义标题栏 |
| [`http`](https://github.com/dart-lang/http) | 与本地引擎通信 |

## 设计来源

**主题配色**取自这些成熟的开源配色方案，方便用户在自己的编辑器和播放器之间保持一致的观感：

[Catppuccin](https://github.com/catppuccin/catppuccin) · [Tokyo Night](https://github.com/enkia/tokyo-night-vscode-theme) · [Dracula](https://draculatheme.com) · [Nord](https://www.nordtheme.com) · [Gruvbox](https://github.com/morhetz/gruvbox) · [Rosé Pine](https://rosepinetheme.com) · [Everforest](https://github.com/sainnhe/everforest) · [Monokai](https://monokai.pro) · [Solarized](https://ethanschoonover.com/solarized) · [One Dark](https://github.com/atom/one-dark-syntax)

配色方案的版权归各自作者，此处仅借鉴其色值。

## 资源

**字体**：Noto Sans SC（思源黑体），由 Google 与 Adobe 提供，以 **SIL Open Font License 1.1** 授权，允许随软件一同分发。三种字重（常规/中等/粗体）已内嵌在安装包中。

**图标**：Material Icons，Apache License 2.0。

**根证书**：内嵌的 CA 证书集来自 [Mozilla 的 CA 证书库](https://curl.se/ca/cacert.pem)，以 **MPL 2.0** 授权。安卓上系统根证书对独立二进制不可读，因此必须自带一份。

## 界面设计参考

桌面端的导航结构与信息布局参考了 [Feishin](https://github.com/jeffvli/feishin) 与飞牛音乐；手机端参考了网易云音乐的操作习惯。均未使用其任何代码或素材，只借鉴了交互组织方式。

## 许可证边界

本项目代码以 **AGPL-3.0** 授权，与核心依赖 `music-lib` 保持一致。

| 项目 | 许可证 | 与本项目的关系 |
| --- | --- | --- |
| `music-lib` | AGPL-3.0 | 静态链接进引擎二进制，与本项目同协议 |
| 其余 Go 依赖 | BSD / MIT 类 | 与本项目兼容 |
| 其余 Flutter 依赖 | MIT / BSD / Apache | 与本项目兼容 |
| Noto Sans SC | SIL OFL 1.1 | 允许随软件分发 |
| Material Icons | Apache 2.0 | 允许随软件分发 |
| Mozilla CA 证书集 | MPL 2.0 | 允许随软件分发 |

### 分发时的义务

- 提供完整源代码，包括对依赖所做的修改
- 衍生作品以 AGPL-3.0 授权，不附加额外限制
- 保留全部版权声明与许可声明

### 许可不覆盖的内容

音频、歌词、专辑封面与商标不在许可范围内。这些内容来自第三方平台，著作权归各自
权利人所有。

### 依赖清单可能变化

本文列出的许可证以撰写时为准。二次分发前请核对各依赖当前版本的许可证。
