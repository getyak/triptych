# Triptych　液态暗房

*Liquid Darkroom · A native iOS director for Live Photos.*

拍照时留在系统相机。回到相册，把旅途中的 3–30 张实况交给 Triptych。我们希望把电车、回眸和退潮各自最好的瞬间，洗成一张能按住、能听到原声的电影三联。

**现在可以体验**　下载或克隆后，直接打开[单文件交互稿](docs/design/05-design-showcase.html)。点 LIVE 重播显影，横滑切换四种母版，轻点换格，拖动五档氛围，点右上角查看救片小票。样片由本项目用图像生成工具创作并内嵌，无第三方资源请求。GitHub 的文件页仅展示源文件，需在浏览器中打开本地 HTML。

```sh
open docs/design/05-design-showcase.html
```

## 本次交付范围

| 已可运行 | 设计合同，尚未实现 |
|---|---|
| iPhone 主 App 的系统实况选择器与 3–30 数量反馈、打开今日旅程的快捷指令 | 自动整理今日素材、每晚排程、持续后台处理 |
| Share Extension 附件计数预览，关闭不导入；WidgetKit / ActivityKit 布局和进度模型 | 真实共享队列、启动与更新 Live Activity、真机岛验收 |
| 六个 Swift 6 模块、确定性评分、时间轴、提案验证和资源协议 | 实况提取与合成写回、光流、Metal / 十套 LUT 和 AHAP 资源、三层模型执行与付费 |
| HTML 的三套交互样例、四母版、色调、小票和模拟吐片 | 真实视频、触觉、原声音轨、社交渠道实收、15–30 秒性能目标 |

工程没有外部模型凭据或云端调用。Picker 只检查选择，原生壳不会导出作品。样稿不处理用户照片。可用的第一版必须通过真机原生相册往返验证。

## 快速运行

macOS 上使用完整 Xcode、iOS 26+ SDK、Swift 6.2+ 和 XcodeGen。初始化验证环境为 Xcode 27.3、Swift 6.4.4、XcodeGen 2.46.0、iOS 26.5 模拟器。Swift Package 的 macOS 26 平台仅供宿主测试。

```sh
# 没有 XcodeGen 时先安装
brew install xcodegen
xcodegen generate
open Triptych.xcodeproj
```

在 Xcode 选 **Triptych** scheme 和 iPhone 模拟器运行。工程文件、用户设置与生成目录已忽略。更新 target 或签名配置只改 `project.yml`、`Config/`，重新生成检查。真机需要自己的开发团队、唯一 `PRODUCT_PREFIX` 及主 App / Share 对应的 App Group 配置。Activity 扩展无共享盘权限。不要将开发者身份、签名材料或团队专属路径提交到本仓库。

```sh
# 一般开发机。共享 Mac 按 AGENTS.md 使用受管目录和设备会话
swift test --package-path Packages/TriptychKit
xcodebuild -project Triptych.xcodeproj -scheme Triptych \
  -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
```

## 工程地图

| 目录 | 入口 |
|---|---|
| [App](App) · [Extensions](Extensions) · [Config](Config) | 系统选片、入口装配、Share、Widget 与权限声明 |
| [MediaEngine](Packages/TriptychKit/Sources/MediaEngine) | 批次、剪辑、配对租约和时间轴 |
| [AgentHarness](Packages/TriptychKit/Sources/AgentHarness) | 本地评分、模型结构与提案验证 |
| [FilmRenderer](Packages/TriptychKit/Sources/FilmRenderer) | 渲染计划、片种与 LUT 协议 |
| [DesignSystem](Packages/TriptychKit/Sources/DesignSystem) | 色彩、排版、玻璃与交互协议 |
| [LiveActivityKit](Packages/TriptychKit/Sources/LiveActivityKit) · [AppIntentsKit](Packages/TriptychKit/Sources/AppIntentsKit) | 进度快照和自动化合同 |
| [Swift Testing](Packages/TriptychKit/Tests/TriptychKitTests) | 纯值边界、时间对齐、预算和错误提案回归 |

## 设计与工程阅读顺序

1. [产品宪章](docs/design/01-vision-and-product-charter.md) · 五次旅行任务、一步交互、分享与购买边界。
2. [设计系统](docs/design/02-liquid-darkroom-design-system.md) · 光、版式、触觉、几何和逐屏状态。
3. [原生架构](docs/design/03-ios-native-architecture.md) · 并发、共享队列、Live 配对、三轨和色彩管线。
4. [导演与审片](docs/design/04-agent-harness-spec.md) · 公式、结构化约束、费用、回退与盲评。
5. [离线设计样稿](docs/design/05-design-showcase.html) · 用同一组画面对照母版、氛围、换格和小票。

贡献前请读 [AGENTS.md](AGENTS.md)。第一个媒体里程碑是让**一份有声 Live** 从读取、重新配对、写入到系统相册长按播放完整通过，再扩展到三联。
