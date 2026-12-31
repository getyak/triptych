# Triptych　液态暗房

*Liquid Darkroom · A native iPhone app for Live Photos.*

用系统相机拍下电车驶过、海边回眸和日落。回到「照片」，把 **3–30 张实况照片**交给 Triptych。它在 iPhone 上挑选每段的关键帧，先给出一张电影三联。你可以改动其中一格，保留一段现场原声，再把作品另存到相册。

当前为原生开发版，面向 iOS 26 及以上。下文说明代码已接通的流程。已在一台 iOS 27.2 的 iPhone 上走过系统选片、成片另存与小红书本地实况预览。不同系统、机型及平台处理后的结果仍需验证。

## 从选片到保存

### 任选一个入口

- **手动选片。** 在首页点「从相册选择」，通过系统选择器依次选片。首页标注的样片不会混入作品。
- **今天的照片。** 点「用今天的照片」并授权。App 从允许访问的范围内取今天拍摄的实况照片，最多取最近 30 张，再按拍摄时间排列。
- **从「照片」交接。** 在系统分享菜单选择 Triptych。扩展先检查整组能否读取为实况。预检发现部分或全部素材不能按实况读取时，扩展会提示受影响的张数。通过预检后仍会逐项验证，若实际缺件则提示重选，整组暂不导入。点「重新选择实况」，直接在扩展内通过系统选片器补交完整的一组。显示「已接收」后，请自行打开 Triptych 开始显影。若已有一组正在编辑，点「切换旅程」打开新的一组，原草稿保留。

### 调整和保存

1. **选母版和氛围。** 左右滑动或点底部图标，在电影三联、主次画报、单张救片、接触印相之间切换。滑轨有自动、清透日系、复古胶片、暗夜映画和黑白纪实五档。每种母版分别保留自己的调整和撤销记录。点右上方「看图」收起控件，轻点画面可唤回。
2. **换格和微调。** 轻点一格，轮换画面相近的备选。接触印相里已出现的同组照片可以互换位置。没有备选时会打开关键帧面板，也可从「调帧」选格。拖动九帧胶片条，或用加减键按 1/30 秒的步长微调。金框显示成片的取景范围，确认后点「应用」。可调范围不足一帧时保留当前时刻。
3. **回看。** 先显示静态预览。出现 **LIVE** 后，长按画面或点 LIVE 播放。播放时底部控件暂时隐去，使用旁白、切换控制或辅助功能字号时仍保留。有原声时可切换静音。右上角的救片小票会列出各格缩略图、导入序号、选帧时间和原声来自哪一格。
4. **另存。** 点保存按钮，按需授予添加照片权限。写入成功后，「已存到照片」短暂显示，旁白等辅助功能开启时提示会保留。同一按钮变为系统分享入口，也能从小票点「分享实况照片」。分享面板交付实况，接收方能否保留动态和原声取决于其支持情况。若保存中断并出现确认提示，先在「照片」核对结果，避免重复保存。

原片保持不变。App 在受保护的本地目录中保留导入副本和编辑记录。点左上角关闭并确认「移除本地草稿」会移除这一组的副本和未保存调整，相册里的原片和已存作品仍保留。

## 成像与限制

- **输入。** 每张都需要可读取的静帧和配对视频，动态画面至少 1.8 秒。系统选择器或分享扩展遇到可定位的短片或不可读视频，且跳过后仍有至少 3 张时，可确认跳过并重新检查余下素材。只有静图、重复或缺件时请重新选择。若原件仅在 iCloud，先到「照片」下载完整实况。
- **选帧。** 本地规则结合清晰度、曝光、运动和 Vision 的人物检测结果排序。裁切时保护抽样和手选关键帧中检测到的人物，空间不足时保留整幅画面。非人像画面使用视觉注意力引导取景。抽样可能漏检，请在保存前检查人物和动作。当前未接入云端导演或生成式补画。
- **成片。** Core Image 优先使用 Metal 渲染。三联、画报和接触印相根据竖拍主体调整格子比例。三联的双竖格可按视频方向、宽高比和人物保护范围微调分栏，减小上下留黑。若增加其他格的留黑或影响人物保护，就沿用原版式。颗粒由 Metal 计算，软件回退使用相同整数配方。输出为 1080 × 1920 的 JPEG 和 H.264 MOV，30 帧/秒，按各段共同可用的时长取 1.8–2.4 秒。接触印相只有第一格运动。电影三联取第二格原声，其他母版取第一格，所选格没有音轨时保持无声。若音轨处理失败，可切换静音后重试。
- **实况识别。** 每次渲染生成新的配对标识，静帧取自视频封面时刻。文件结构检查和系统 `PHLivePhoto` 加载均成功后才开放播放与保存。保存通过一次 PhotoKit 事务新增资源，App 不会自动读回相册复验。
- **后台。** 系统允许时，实时活动向锁屏和灵动岛提供阶段与进度，不传照片。进入后台只尝试在系统给出的时间内完成已开始的任务。时间用尽或受保护数据不可用时可能暂停，回到前台继续。快捷指令「打开今日旅程」只打开 App，选片由用户发起。

## 构建与验证

调试构建在本地缓存中保留最近 32 次匿名采样，记录首套、调整和播放期间的耗时、显示回调间隔和系统热状态。首套计时从领取素材后开始。显示回调不能证明视频帧率、实际温度或原声同步。这项采样不进入 Release 构建。

使用完整 Xcode、iOS 26+ SDK、Swift 6.2+ 和 XcodeGen。工程配置以 [project.yml](project.yml) 与 [Package.swift](Packages/TriptychKit/Package.swift) 为准。生成的 Xcode 工程不提交。

```sh
xcodegen generate
open Triptych.xcodeproj
```

在 Xcode 选择 **Triptych** scheme。签名时为三个目标配置开发团队和唯一的 `PRODUCT_PREFIX`。主 App 和分享扩展共用 `group.$(PRODUCT_PREFIX)`，实时活动扩展不访问共享目录。签名材料和本机设置留在仓库外。

```sh
# 共享开发机请先读 AGENTS.md 的资源和设备约定
swift test --package-path Packages/TriptychKit
xcodebuild -project Triptych.xcodeproj -scheme Triptych \
  -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
```

| 验证范围 | 能确认的内容与待验项 |
|---|---|
| [宿主测试](Packages/TriptychKit/Tests/TriptychKitTests) | Swift Package 的 macOS 26 目标用于测试。合成夹具覆盖队列恢复、选帧与换格、撤销、裁切、配对标识、封面时间和音画对齐。 |
| [离线交互稿](docs/design/05-design-showcase.html) | 用浏览器打开本地 HTML，对照四种母版、五档氛围、换格、小票和显影动画。内嵌合成样片，独立于原生 App。稿中点 LIVE 重播动画，再点同一格可换回原图。 |
| 真机抽测 | 一台 iPhone 15 上，系统「照片」的自动和当前格式分享均仅交付静图。已验证扩展内重选、跳过短片、主应用接收和后台灵动岛进度。另从系统选择器导入并另存三联，系统将其列为实况。在「照片」与 Triptych 各长按 2.1 秒，录像可见三格同步运动。该次渲染的 1.8 秒视频有 54 帧，配有非静音 AAC，静图与 0.9 秒标记对应帧最接近。锁屏、原声听感、机械触觉、长期帧率、内存与温升仍待实测。 |
| 渠道抽测 | 从小红书本地相册的 Live Photos 分类打开上述成片，看到 LIVE 标记与三格动态。未发布，不能据此确认上传后或其他设备上的播放效果。 |

## 工程地图

| 入口 | 职责 |
|---|---|
| [App](App) · [Config](Config) | SwiftUI 页面、系统选片、任务与草稿、实况预检、播放、写回、分享和 Core Haptics |
| [Share](Extensions/Share) · [LiveActivity](Extensions/LiveActivity) | 接收用户交接的素材，展示匿名显影进度 |
| [MediaEngine](Packages/TriptychKit/Sources/MediaEngine) | 实况资源核验、App Group 与 SQLite 队列、批次占用和恢复、各母版编辑历史 |
| [AgentHarness](Packages/TriptychKit/Sources/AgentHarness) | 视频抽样、人物保护区域、评分、相似候选、编排和提案校验 |
| [FilmRenderer](Packages/TriptychKit/Sources/FilmRenderer) | 画面布局、裁切、调色与颗粒光晕、时间对齐、音轨、编码和配对检查 |
| [DesignSystem](Packages/TriptychKit/Sources/DesignSystem) | 暗房色彩、排版、玻璃控件和共用导入进度视图 |
| [LiveActivityKit](Packages/TriptychKit/Sources/LiveActivityKit) · [AppIntentsKit](Packages/TriptychKit/Sources/AppIntentsKit) | 实时活动状态和快捷指令接口，具体入口由主 App 装配 |

贡献前请读 [AGENTS.md](AGENTS.md)。[产品宪章](docs/design/01-vision-and-product-charter.md)、[设计系统](docs/design/02-liquid-darkroom-design-system.md)、[原生架构](docs/design/03-ios-native-architecture.md)与[导演规范](docs/design/04-agent-harness-spec.md)记录设计目标和验收标准，包含尚未实现的方案。
