<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="MyWallpaperX/AppIcon.icon/Assets/MyWallpaperXIconDark.png">
    <source media="(prefers-color-scheme: light)" srcset="MyWallpaperX/AppIcon.icon/Assets/MyWallpaperXIconLight.png">
    <img src="MyWallpaperX/AppIcon.icon/Assets/MyWallpaperXIconLight.png" width="112" height="112" alt="MyWallpaperX 应用图标">
  </picture>
</p>

<h1 align="center">MyWallpaperX</h1>

<p align="center"><strong>初心至简，保持纯粹。</strong></p>
<p align="center">抛却任何复杂操作的 Wallpaper Engine 壁纸引擎，上手即用。<br>原生体验 · 动态壁纸 · 开源自由</p>

<p align="center">
  <a href="README.md">简体中文</a> ·
  <a href="README.en.md">English</a>
</p>

<p align="center">
  <a href="https://github.com/songziqiang9512/MyWallpaperX/releases/latest"><img src="https://img.shields.io/github/v/release/songziqiang9512/MyWallpaperX?style=flat-square&color=5b6ee1" alt="最新正式版本"></a>
  <img src="https://img.shields.io/badge/macOS-26.0%2B-24292f?style=flat-square&logo=apple&logoColor=white" alt="macOS 26.0 或更新版本">
  <img src="https://img.shields.io/badge/Apple_Silicon-arm64-24292f?style=flat-square" alt="Apple Silicon">
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-GPL--3.0-167d5b?style=flat-square" alt="GNU GPL 3.0 许可证"></a>
</p>

<p align="center">
  <a href="https://github.com/songziqiang9512/MyWallpaperX/releases/latest">下载正式版</a> ·
  <a href="docs/releases/2.13.0.md">2.13.0 更新说明</a> ·
  <a href="https://www.mwpx.me">官方网站</a> ·
  <a href="https://github.com/songziqiang9512/MyWallpaperX/issues">问题反馈</a>
</p>

---

**MyWallpaperX** 是一款为 Apple Silicon Mac 开发的开放源代码壁纸引擎。它按 Wallpaper Engine 官方作品的语义在 macOS 上实现，兼容受支持的场景壁纸与 Web 壁纸；也可以导入本地视频和图片，建立自己的播放列表，定时切换、跟随屏保。主交互以 macOS 原生风格构建，让浏览与日常控制自然融入系统。

## 看见喜欢的桌面

<table align="center">
  <tr>
    <td width="50%" align="center">
      <a href="Screenshot/local-videos.png"><img src="Screenshot/local-videos.png" width="480" alt="本地视频资料库与播放列表"></a>
      <br><sub>本地视频 · 收藏与整理喜欢的影像</sub>
    </td>
    <td width="50%" align="center">
      <a href="Screenshot/workshop.png"><img src="Screenshot/workshop.png" width="480" alt="Steam 创意工坊浏览与作品详情"></a>
      <br><sub>创意工坊 · 发现与下载更多作品</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" align="center">
      <a href="Screenshot/desktop-menu-bar.png"><img src="Screenshot/desktop-menu-bar.png" width="480" alt="动态桌面效果与菜单栏播放控制"></a>
      <br><sub>动态桌面 · 常用控制触手可及</sub>
    </td>
    <td width="50%" align="center">
      <a href="Screenshot/desktop-properties.png"><img src="Screenshot/desktop-properties.png" width="480" alt="Scene 壁纸属性调节与菜单栏面板"></a>
      <br><sub>作品属性 · 调整属于自己的桌面</sub>
    </td>
  </tr>
</table>

<p align="center"><sub>点击图片查看大图，具体效果以版本与作品为准。</sub></p>

## 选择你的壁纸方式

| 类型 | 你可以做什么 |
| --- | --- |
| **视频壁纸** | 导入任何本地影像，调整填充方式、播放速度和音量，以循环、顺序或随机方式播放。 |
| **互动网页** | 播放 Web 壁纸，调整作者提供的属性，体验时钟、鼠标交互、音频可视化与受支持的歌曲信息展示。 |
| **实时场景** | 以 Metal 渲染 Scene 壁纸中的图层、粒子、文字，以及已支持的模型动画、视频纹理与脚本交互。 |
| **静态图片** | 导入本地图片，或下载在线作品，预览后设为系统桌面。通过应用自动切换能力，自动轮换。 |

Scene 兼容范围在持续扩展：以 Wallpaper Engine 官方作品为对照逐项校准，覆盖材质、光照、粒子与脚本交互。部分复杂作品仍可能存在特效、动画或交互差异；支持某类能力不代表所有同类作品均已兼容。遇到差异时，欢迎带作品 ID 与截图反馈。

### 从发现到收藏

- **本地资料库**：用搜索、收藏、标签和最近使用整理素材，切换网格与列表，查看详情；本地图片和视频支持系统 Quick Look 快速预览。
- **播放列表**：将喜欢的动态壁纸加入播放列表，统一整理与轮换，在已安装的视频、Web 和 Scene 作品间切换。
- **Steam 创意工坊**：浏览与搜索作品、查看作者主页、订阅和收藏；登录自己的 Steam 账号后下载可访问的内容，统一管理下载队列和本地作品。
- **在线发现**：从 Pixabay 寻找视频，也可浏览 Wallhaven 和 Pixiv 图片，搜索、预览并下载喜欢的作品。账号能力、可见内容与下载条件取决于对应来源。
- **作品属性**：用原生面板调整作者开放的颜色、数值、选项、文字及受支持的文件属性，让兼容作品更贴合个人喜好。

### 常用操作，触手可及

- **菜单栏控制**：查看当前壁纸和封面，直接暂停／继续、调节音量、切换上一张／下一张及轮换方式，快速进入设置和作品属性。
- **全局快捷键**：在设置中分配常用按键，随时控制播放、切换壁纸和静音。
- **恢复与节能**：按需恢复上次播放内容，并根据全屏、焦点、电池供电和电脑不活跃等状态暂停播放。
- **音频与歌曲响应**：兼容的 Web、Scene 作品可响应系统音频；启用歌曲信息后，可按作品实现展示标题、封面与进度。
- **HDR 场景**：在支持的屏幕上呈现兼容 Scene 作品的 HDR 高光，也可切换回普通亮度。
- **视频屏保**：从"锁屏与屏保"设置或本地视频卡片选择视频，保存后在系统设置中启用。可固定视频或跟随最近播放的视频；主 App 退出后仍可独立播放，使用电池时默认显示静帧。

## 技术栈与播放引擎

**技术栈**：界面与播放控制使用 Swift + AppKit；Scene 渲染使用 Metal；视频使用 AVFoundation；Web 壁纸使用 WebKit（WKWebView）；SceneScript 由 QuickJS-NG 执行，作者 shader 经 glslang / SPIRV-Cross 编译为 Metal；Steam 工坊获取由独立的 .NET 10 + SteamKit2 服务完成；应用更新使用 Sparkle。

**播放架构**：主 App 负责界面、资料库、设置与用户意图；桌面窗口、播放时钟、输入和渲染在独立后台播放进程中运行。两者通过有界 IPC 交换启动、停止、属性与状态，主界面的重绘不参与壁纸的逐帧驱动；切换时先准备好新画面，再退休旧画面。

| 引擎 | 播放方式 |
| --- | --- |
| **视频** | 独立播放 helper 使用 AVPlayer / AVPlayerLooper 与 AVPlayerLayer，在桌面窗口内循环或切换；控制与音频策略由主 App 统一下发。 |
| **互动网页** | 专用后台 AppKit 宿主进程运行 WKWebView，每块显示器独立 surface；本地资源通过受控 scheme 提供，属性、输入与音频经版本化 IPC 桥接。 |
| **实时场景** | 独立 Scene 渲染进程把作者项目解析为 typed program、资源与渲染图，QuickJS-NG 执行脚本，Metal 完成逐帧合成；粒子由数据驱动解释器推进。 |
| **静态图片** | 直接通过系统桌面接口设置，不常驻动态渲染进程；自动切换由主 App 调度。 |

## 安装与开始使用

**系统要求：macOS 26.0 或更新版本，Apple Silicon（M 系列芯片）。当前不提供 Intel 版本。**

1. 从 [GitHub Releases](https://github.com/songziqiang9512/MyWallpaperX/releases/latest) 下载正式版 DMG。
2. 打开 DMG，将 `MyWallpaperX.app` 拖入「应用程序」，然后启动应用。
3. 导入本地视频或图片，或从在线来源与 Steam 创意工坊获取作品。
4. 选择壁纸开始使用，按需要调整作品属性、播放列表和节能选项。

正式发行包采用 Developer ID 签名并经过 Apple 公证；应用内可通过「检查更新…」获取后续版本。已发布版本及安装包以 [GitHub Releases](https://github.com/songziqiang9512/MyWallpaperX/releases) 为准。

应用内「帮助」菜单提供随版本更新的离线手册，覆盖三引擎、创意工坊、在线来源、播放与能耗、显示器与系统设置。界面支持简体中文、English、Русский、Deutsch、Français，跟随系统语言切换。

<details>
<summary><strong>使用提示</strong></summary>

- Steam 工坊下载需要自己的账号、可用网络与相应作品访问权限。
- Wallhaven 的账号收藏集等功能需要有效 API Key；Pixiv 需使用自己的登录会话。
- 在线服务及 Web 壁纸的远程资源可能受网络和服务状态影响。
- 歌曲信息默认关闭，按需启用并授予相应权限；可显示内容取决于播放器和作品支持情况。
- 在工坊总榜搜索框输入 `ID=1234567890` 可按作品 ID 查找，将数字替换为实际 ID。
- 更多操作说明可在应用的「帮助」菜单中查看。

</details>

## 开源许可与声明

除另有声明的第三方代码、组件与资源外，**MyWallpaperX 项目自有代码采用 GNU General Public License v3.0（GPL-3.0-only）开源许可**。完整条款见 [LICENSE](LICENSE)，项目与第三方声明见 [NOTICE.md](NOTICE.md)。第三方组件保留各自许可；壁纸、字体、图片及音视频作品的权利归相应权利人所有。

官方源码仓库：[songziqiang9512/MyWallpaperX](https://github.com/songziqiang9512/MyWallpaperX)。本项目是独立开源项目，与 Valve、Steam、Wallpaper Engine、Pixabay、Wallhaven 或 Pixiv 没有隶属或官方合作关系。相关名称、商标和作品归各自权利人所有。

## 交流与支持

欢迎通过 [Issues](https://github.com/songziqiang9512/MyWallpaperX/issues) 提交问题和建议，或加入 QQ 群 **569399751** 交流。反馈时请附上应用与 macOS 版本、芯片型号、复现步骤；作品相关问题请提供链接或 ID。

如果喜欢 MyWallpaperX，欢迎点亮 [Star](https://github.com/songziqiang9512/MyWallpaperX)，让更多人发现它，这对本项目是否能持久开发维护下去至关重要。

<details>
<summary>自愿支持项目开发</summary>

<p align="center">
  <img src="Screenshot/support-1.jpg" width="220" alt="项目支持收款码一">
  <img src="Screenshot/support-2.jpg" width="220" alt="项目支持收款码二">
</p>

感谢支持。赞助完全自愿，不改变开源许可证授予的权利。

</details>
