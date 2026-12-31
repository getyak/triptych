# 03　原生工程与成像管线

**架构决定**　一个 iPhone App，两个扩展，一个本地 Swift Package，六个可独立导入的库。XcodeGen 维护可重建的工程；Swift 6 隔离域与显式所有权维护运行时边界。产品在没有网络、没有语言模型或没有灵动岛的情况下仍应能完成主流程。

本文件是从可编译骨架到首个真机闭环的实施规范。`Journey`、`Cut`、`Timeline`、`RenderPlan`、`Evidence`、`Proposal`、`Development` 和各层协议已进入包；以下描述的素材落盘、编码器、Metal 资源、App Group 消费者、模型调用和后台排程是要实现并验证的适配器。不要把接口存在当作设备能力。

## 1　Build graph 和所有权

```mermaid
flowchart TD
    App[Triptych App] --> DS[DesignSystem]
    App --> AH[AgentHarness]
    App --> FR[FilmRenderer]
    App --> AI[AppIntentsKit]
    App --> LA[LiveActivityKit]
    App --> ME[MediaEngine]
    Share[TriptychShare] --> DS
    Share --> ME
    Widget[TriptychActivity] --> LA
    DS --> ME
    AH --> ME
    FR --> ME
    AI --> ME
    Share -. 文件和提交记录 .-> Queue[(App Group Inbox)]
    App -. 领取和确认 .-> Queue
    App -. ActivityKit 的匿名快照 .-> Widget
```

| 模块 | 稳定入口 | 内部实现责任 | 不能拥有的东西 |
|---|---|---|---|
| MediaEngine | `JourneyInbox`、`ResourceLoading`、`LibraryWriting`、`LivePair`、`Cut`、`Timeline` | 授权、配对清单、文件租约、时间基、PhotoKit 往返、媒体错误映射 | UI、云调用、编辑偏好推断 |
| AgentHarness | `FrameAnalyzing`、`Directing`、`Verifying`、`Evidence`、`Proposal`、`SheetPermit` | Vision、Core AI、Foundation Models、受限候选、验证、回退 | 相册写权限、原始资源外发、直接驱动 GPU |
| FilmRenderer | `FilmRendering`、`CubeLoading`、`RenderPlan`、`FilmStock` | 帧读取、三轨合成、颜色、音频与编码，产出尚未入库的文件 | UI、保存授权、全库遍历 |
| DesignSystem | `Darkroom`、`FeedbackPlaying`、`ProofControlling` | 控件行为、Token、无障碍、触觉事件调度 | 私有素材持久化、任务重试 |
| LiveActivityKit | `Development.ContentState`、`ProgressPublishing` | 匿名进度 DTO 与系统桥接，Widget 只读小快照 | 路径、标题、缩略图、模型、App Group 访问 |
| AppIntentsKit | `DarkroomIntents`、`TodaySubmitting`、`Submission` | 入口参数、日期范围与可读返回值；具体 Intent 在 App 装配 | UI 自动点击、额外照片权限、自动对外发送 |

项目由 `project.yml` 定义，参考 [XcodeGen ProjectSpec](https://github.com/yonaskolb/XcodeGen/blob/master/Docs/ProjectSpec.md)。同一包共享测试和编译设置，六个 product 为独立 target。域值放在 MediaEngine 的轻量文件里，避免六个包互相依赖。App 决定具体适配器并依赖注入。若未来 PhotoKit 实现显著增加分享扩展链接体积，再将实现移到 App 侧，不能用反向依赖穿透边界。

- **iOS 26+**，主语言 Swift 6。SPM tools 6.2，macOS 26 平台只供宿主合同测试，产品不含 WebView、跨平台运行时或 Mac 发行目标。使用 `#if os(iOS)` 隔离 ActivityKit；编译期 SDK 与运行时 `#available` 要分别判断。
- **三个签名身份**。`PRODUCT_PREFIX` 派生主 App、`.share`、`.activity`。主 App 与 Share 共享 `group.$(PRODUCT_PREFIX)`。Widget 无需读图库或共享盘。Xcode 自动生成的 Info 与两个扩展 plist 合并，必须检查产物各自的版本和 extension point。真实签名需为相应 App ID 和 Team 配置 App Groups，不能仅添加 entitlement 字符串。
- **功能开关**。首个真机版本依次放行 Picker → Live 配对写回 → Share 队列 → 受控后台 → PCC / 第三方。未获 entitlement 不实例化 PCC，无签名能力不请求后台 GPU。App Store 包禁止保留“工程预览”入口。

## 2　Swift 6 并发拓扑

```mermaid
sequenceDiagram
    participant V as MainActor / View
    participant J as JobCoordinator
    participant I as InboxStore
    participant A as AnalyzerPool
    participant D as Director
    participant R as RenderSession
    participant W as LibraryWriter
    V->>J: submit(batchID, revision)
    J->>I: claimNext(worker)
    I-->>J: Journey + lease
    J->>A: 有界分析 只发送资源句柄
    A-->>J: Evidence + source PTS
    J->>D: 请求受限方案
    D-->>J: 已验证 Cut
    J->>R: render(冻结的计划)
    R-->>J: LivePair
    J->>J: 结构与系统加载预检
    J-->>V: ready(jobID, revision, proof)
    V->>J: 用户保存当前 revision
    J->>W: save(pair)
    W-->>J: 事务结果与本地标识
    J->>I: 提交终态并释放租约
    J-->>V: saved 或可重试错误
```

1. `@MainActor` 只持有可观察的页面状态和系统呈现对象。`PhotosPickerItem`、`PHLivePhotoView` 的实际使用保留在适配器隔离域。手势提交不可变请求，`AsyncStream` 的展示进度采用 `bufferingNewest(1)`。终态先落盘再通知，不依赖可能丢弃的进度流。
2. `JobCoordinator` 每个任务一个状态机，根 Task 由场景之上的 JobRegistry 持有。进程级调度只允许一条重渲染，多次提交按批次键合并。`actor` 保证同一个隔离域内的互斥，跨 `await` 有重入，跨进程没有互斥。领取、切版、取消、编码结束都检查 `(jobID,revision,leaseEpoch)`。
3. `InboxStore` 隔离 SQLite 连接。`PhotoSource` 隔离 PH 请求令牌、临时 URL 与读租约。CVPixelBuffer、MTLCommandBuffer、AVAssetReader/Writer、CIContext、Vision 请求和模型会话按所有者封闭；跨域只送 Sendable 值和不可变文件引用。除非 SDK 明示安全且所有权有证据，不跨 actor 传可变框架对象。禁止新加 `@unchecked Sendable`、`nonisolated(unsafe)` 或整体关闭诊断。
4. `AnalyzerPool` 用结构化任务组，默认同时 2 个缩略解码、1 个时序光流，完成一个再补一个。每条状态型 Vision 请求绑定一段，不共享前一条素材状态。不可在 UI actor 推断执行线程；CPU 热点显式用隔离 worker 或 Swift 6.2 `@concurrent`，同步阻塞 I/O 放专用有界队列。禁止每帧新建 detached task。
5. `RenderSession` 独占一条导出时间线，GPU 提交上限 2，状态通过已完成的 fence 回收。`LibraryWriter` 串行化同一修订的保存。对 PhotoKit 多次回调只在非 degraded 的终态 resume 一次，用加锁状态合并 token 发布前的取消、回调和超时；取消向资源管理器、reader、writer 传播。
6. 取消从根任务向下传递，释放前等待 GPU 完成与 provider 回调退出。不得把 Swift 任务取消误当作已撤销 PhotoKit 提交。取消晚于 `performChanges` 时记录实际事务结果，如已成功展示「已存到照片」，不能擅自删除。

**状态账本**　`staging → queued → analyzing → directed → rendering → preflight → ready → saving → saved`。任一可暂停状态可转 `waitingForSource / waitingForForeground / waitingForSpace`，无需重算已核验的阶段。`failed` 记录错误类与下一步，`cancelled` 为明确取消。每个持久化转移检查预期版本、递增 revision 或事件序号、写入原子检查点。用户调整生成新 revision，旧回调丢弃展示但仍负责释放文件。ready 的作品可以不保存，下一套是独立子任务，不能回退第一套的 100%。

## 3　Share → App Groups → 恢复

### 3.1 零拷贝的边界

目标为**交接后不再复制原件**。系统 provider 管理的临时 URL 可能在 completion 返回时失效，不能只把 URL 放 UserDefaults。对 `NSItemProvider` 检查 Live 表示、附件的 UTType 和配对信息；系统可能只交静图或转码后的影片。可拿到资源对时在有效期内将内容文件化到共享容器。同卷且提供方允许时协调原子移动，否则流式复制一次，安全作用域访问严格成对。禁止把导入写成全批 Data、UIImage 或 Base64，禁止为了补齐附件偷偷请求全库权限。由 PhotoKit 可重新获取的资源可以只存本地 opaque 引用，消费时重新核验授权。

```text
App Group / Library / Application Support / Darkroom /
  inbox.sqlite                 jobs / resources / leases / exports
  incoming/<random>.partial/   001.heic  001.mov  manifest.json
  committed/<job>/             不可变已验证输入与版本化 manifest
  scratch/<job>/<revision>/    仅 owner 持有的中间文件
  proofs/<job>/<revision>/     封面、影片和预检结果
```

1. 扩展只在 `FileManager.containerURL(forSecurityApplicationGroupIdentifier:)` 返回的真实共享容器内工作，失败即不入队。每次导入生成随机目录名，忽略用户文件名，拒绝出界路径、符号链接与非普通文件。记录相对路径、字节数、内容类型、版本、源配对证据、来源范围、时区与期限。不把媒体和相册标识写入日志。
2. 对每份配对做存在性、大小、方向、时长与可读性校验。容量不足则暂停或返回，清理未提交临时目录。导入文件开启完整保护并排除系统备份，锁屏无法读取时等待解锁。扩展不得为了缩短时间静默把 MOV 丢弃。
3. 写临时清单、同步并原子重命名，在同卷将完整目录移到 committed，最后在 SQLite 短事务中写 `queued`。文件系统与 SQLite 无分布式事务，启动时必须修复“有目录无行”和“有行无目录”。仅完整清单、有效授权和版本都满足时才重建行，撤销标志优先。`completeRequest` 只能发生在持久化成功后。
4. SQLite 使用 WAL、外键、busy timeout 与有界重试。`BEGIN IMMEDIATE` 选择最早的就绪项，条件更新 `owner,lease_epoch,expires,state`，确认影响一行再提交。租约建议 60 秒，每 15 秒续约，epoch 防失效 worker 回写。进程挂起失租后须重新领取。不要跨 `await` 持有事务，也不要用进程内 Actor 当作分布式锁。参考 [Apple TN2408](https://developer.apple.com/library/archive/technotes/tn2408/)。
5. 任务指纹仅保存在设备端，由已授权资产修订或输入摘要、顺序、日期范围、方案版本生成；不同来源可命中同一已有草稿。每个输出另用唯一键 `(job, revision, variant)`。不得外发素材指纹。已领取消费中的文件用引用计数或租约保护；异常退出后按账本和活跃租约共同判断。
6. 用户撤回授权立即停读、取消未完成请求、清除相应可重建缓存。明确删除草稿即清理其非共享资源，绝不操作图库原件。无活跃引用的半成品建议 1 小时清理，成功临时原件在不再需要时释放，未保存草稿如需限期保留须提前展示到期日并提供保存选项。导入范围与图库授权分别管理。

### 3.2 后台执行的契约

Share 只接收和交接，不调用私有 UIApplication 跳转，不依赖宿主延长生命。主 App 在前台领取消费，在用户明确启动且系统允许的场景申请 [BGContinuedProcessingTask](https://developer.apple.com/documentation/backgroundtasks/performing-long-running-tasks-on-ios-and-ipados)。注册与提交使用匹配的标识，检查 supportedResources 与 GPU 权益。过期先停止新帧、取消 writer、记录可恢复点，再报告系统完成状态。不能从半截 MOV 直接续写，重新编码当前变体。普通调度只作机会性工作。

个人自动化由用户在 Shortcuts 建立。App Intent 查询授权、去重、入队并尽快返回。确需前台才返回可恢复提示，不能宣称定时器保证每晚完成。根据 [ActivityKit 的启动限制](https://developer.apple.com/documentation/activitykit/activity)，常规路径由前台启动，在符合条件的意图场景独立评估 `LiveActivityIntent`。每次检查 `ActivityAuthorizationInfo`，设置 staleDate，按任务阶段合并更新，应用启动时核对遗留活动。锁屏只发布匿名 ID、枚举与有界百分比，远小于 4 KB，无服务器推送依赖。岛是进度显示面，不提供计算时间。

## 4　Live Photo 从输入到写回

### 4.1 选对一对

- Picker / 有限权限取得可用标识后，以 `PHAsset.fetchAssets` 再核对 `mediaType == .image` 和 `mediaSubtypes.contains(.photoLive)`。仅 Picker 授权不一定有可重新 fetch 的资产，走 provider 表示，不假设标识永远存在。今日旅程才按需申请 readWrite，保存优先 addOnly。
- 枚举 `PHAssetResource.assetResources(for:)`。未经调整优先 `.photo + .pairedVideo`；已编辑资产优先同一版本的 `.fullSizePhoto + .fullSizePairedVideo`，尊重用户当前可见修改。资源不完整时请求可验证的当前表示，不能拿编辑后的静图配原始 MOV，也不能擅自恢复用户移除的内容。
- `PHAssetResourceManager.writeData` 直写临时文件，或用 `requestData` 流式落盘以获得取消令牌。先关网络探测本地可用性，用户允许下载后才开启 iCloud 读取，分别报告等待与处理耗时。Live 被关闭、只剩静图、视频受损、音轨被用户静音均有明确状态。不能复活用户已关闭的声音。
- `AVAsset.load` 异步查轨道、时长、首个可显示 PTS、edit list、首选变换、色彩、HDR 与音频格式。读取源封面时间，无法确认时保留 unknown，严禁将默认中点说成原始关键帧。解析原图方向后写正向像素，输出 orientation=1。

### 4.2 一个输出，一个全新配对标识

三条素材原本拥有不同身份。每次新输出生成单独 UUID 字符串，保留**配对机制与可用原声**；绝不把任何一个源标识冒充为合成作品的身份。重试同一组临时文件可复用当前输出 ID。影片与照片同时通过以下条件才可进入写入。

| 载体 | 条件 | 失败处理 |
|---|---|---|
| HEIC，兼容档 JPEG | ImageIO 写出同一输出时刻的静帧、方向、ICC；`kCGImagePropertyMakerAppleDictionary` 的字符串键 `"17"` 存 UUID | 关闭文件后重新读元数据；不支持的编码器回退 JPEG 并重新预检 |
| QuickTime MOV 全局元数据 | `AVMetadataIdentifier.quickTimeMetadataContentIdentifier` 即 `com.apple.quicktime.content.identifier`，UTF-8 值与照片一致 | 重建 writer，不能只改文件名 |
| MOV 定时元数据轨 | `mdta/com.apple.quicktime.still-image-time`，有符号 8 位样本，兼容基线 −1 即 0xFF。时间由 timed group 的 PTS 表达，持续一帧 | sample 不在视频有效区间、缺轨或多个冲突标记均拒绝 |
| 画面与声音 | 正向编码、共享构图和色彩管线；原声轨跟随被选主格的剪入点 | 有声计划却缺声音就失败，无声输入明确标明无声 |

Apple 的[捕获与保存说明](https://developer.apple.com/documentation/avfoundation/capturing-and-saving-live-photos)给出配对资源和图库事务模式。自制文件的 MakerApple 17 与 timed metadata 细节参考 [LimitPoint/LivePhoto 的互操作记录](https://github.com/LimitPoint/LivePhoto)，仅借鉴数据约定，未引入其代码。它们不是 Apple 对任意编码配置的长期保证。不要修改不明私有字段来模拟系统相机。每次 SDK 大版本和新机型均须用系统实际识别重验。

**编码次序**

1. 在资产私有目录创建 writer。先准备 H.264/HEVC 视频、可选 AAC 与带 format description 的 metadata input，并设置全局 content identifier。按 SDK 选用相应的像素与定时元数据写入 API，避免在已启动后添加轨道。
2. `startWriting → startSession(atSourceTime: .zero)`。按显示时间顺序推进 writer，受背压时等待可写，不堆积样本。封面取输出时间 T 的同一渲染结果，编码前分叉给 ImageIO。定时样本的区间为 `[T,T+frameDuration)`。严禁把浮点秒数写成标记的数值。
3. 音视频和元数据各自结束，确认全部完成后 finishWriting。任何 append、结束或磁盘错误都丢弃本次不完整输出，并保留可恢复源。输出时不保留精确定位、设备序号和无关私密描述；保留必要色彩、配对和合规来源信息。原件只读。
4. **预检**。分别重开 ImageIO 和 AVAsset 读取 ID、视频/decode、timed group、音轨长度、方向、头尾与封面。调用 [PHLivePhoto.request(withResourceFileURLs:…)](https://developer.apple.com/documentation/photos/phlivephoto/request%28withresourcefileurls%3Aplaceholderimage%3Atargetsize%3Acontentmode%3Aresulthandler%3A%29)，忽略 degraded 回调，确认最终非空、无 error/cancel。主界面使用 `PHLivePhotoView` 验证按住播放。验证失败不能进入 ready。

### 4.3 用户确认才创建相册资产

```swift
// 写入核心片段。外层 LibraryWriter 负责授权、文件租约、去重、占位标识和取消对账。
try await PHPhotoLibrary.shared().performChanges {
    let creation = PHAssetCreationRequest.forAsset()
    let photo = PHAssetResourceCreationOptions()
    photo.shouldMoveFile = false
    let video = PHAssetResourceCreationOptions()
    video.shouldMoveFile = false
    creation.addResource(with: .photo, fileURL: pair.still, options: photo)
    creation.addResource(with: .pairedVideo, fileURL: pair.movie, options: video)
}
```

同一 `PHAssetCreationRequest` 添加两份资源，严禁分两次创建。保留 proof 供预览与失败重试。提交前记录 saving，变化块内通过同步隔离的结果容器取得 `placeholderForCreatedAsset?.localIdentifier`。事务抛错不返回成功。若 App 在提交与落账之间崩溃，状态置 `needsReconciliation`，有读权限才用标识查询并核对；仅添加权限下展示「保存结果待确认」，请用户查看后决定是否重存，不盲目自动再写。

**验收层级**　A 文件对完整 → B 系统预加载成功 → C 写入事务成功 → D 有权限时重新 fetch，确认 `.photoLive`、资源对及匹配标识 → E 真机系统相册按住播放有正确声音且封面不跳 → F 目标社交客户端接收端回放。每一级单独记结果。addOnly 只承诺到 C，不能因不可回读就强要读权限。

## 5　三轨光流对齐与原声

### 5.1 时间基与峰值

使用 `CMTime` 有理数，工作时基 60,000 ticks/s。30 fps 每帧 2,000 ticks，29.97 实际为 30,000/1,001 fps 时每帧 2,002 ticks。48 kHz 音轨使用自身时基，边界从源 PTS 一次换算，不在逐帧循环累加 Double。保留 edit list 和非零起始时间，先将每段映射到以 0 为原点的有效可显示区间。VFR 按样本时间查找，不能用 nominalFrameRate 反推帧序号。

- 两阶段定位。缩略图在长边 384–512 px，以约 6 Hz 抽样。对入围素材在候选峰值前后各 250 ms 按实际样本细查；`TrackOpticalFlowRequest` 在统一朝向的帧上执行，估计全局相机运动并从局部位移中扣除。运动低纹理、遮挡或镜头切换时降低置信度。
- 主体区域优先脸、手与显著区域并做时间一致跟踪；背景稳态像素拟合全局平移或仿射，残差速度除以帧间隔和图像对角线。`M(t)` 取主体残差幅度的第 75 百分位，短窗中位平滑。快不等于好，避开失焦、明显眨眼、剧烈旋转和切镜。
- 候选峰值得分 `0.36·动作显著 + 0.28·主体清晰 + 0.20·表情适宜 + 0.16·稳定`，分量预归一到 0…1，未知表情取 0.5。静景用最清晰的稳态帧，平分优先离源封面近的样本。**毫秒级指时间计算精度**，实际呈现受源和输出帧间隔限制，不能宣传每次误差 <1 ms。

### 5.2 可复算剪辑

默认输出 D=2.4 s，共 72 帧 @30 fps，封面 T=1.2 s。设第 i 格有效源长 `Lᵢ`、峰值 `pᵢ`、目标 `tᵢ=T+δᵢ`，计算

```text
sᵢ = clamp(pᵢ − tᵢ, 0, Lᵢ − D)
eᵢ = pᵢ − sᵢ − tᵢ
用于时间 u 的源 PTS = sourceOriginᵢ + sᵢ + u，0 ≤ u < D
```

| 格 | L | p | 同步目标 | 剪入 s | 实际峰值 | 残差 e |
|---|---:|---:|---:|---:|---:|---:|
| 电车 | 3.0 | 1.50 | 1.20 | .30 | 1.20 | 0 |
| 回眸 | 2.8 | 1.26 | 1.20 | .06 | 1.20 | 0 |
| 浪花 | 3.0 | 2.10 | 1.20 | .60 | 1.50 | +.30 |

例中第三格**不能**标记同步成功。可行目标区间为 `[pᵢ−(Lᵢ−D),pᵢ]` 与输出时间范围的交；扣除各自 δ 后求交集，在可行范围内选离 T 最近的输出帧。交集为空先试同组下一峰或另一条实况，再将 D 按整帧向下收短，初始下限 1.8 秒，重新计算 T。仍不满足则切换节奏或改用 Best。短于 D 的 `Timeline` 直接拒绝。禁止拉伸人物脸部、倒放说话、随意补帧或把未对齐描述为已对齐。

| 播法 | 峰值偏移 | 封面与安全验证 |
|---|---|---|
| 同步高潮 | `[0,0,0]` | 三格近同一拍，按实际采样重新测残差，目标每格 ≤ 1 输出帧 |
| 阶梯呼吸 | `[−.20,0,+.20]` s，30 fps 恰为六帧间隔 | 首尾错开，不做整幅缩放呼吸；三格在 T 都要可见、清晰且不闭眼 |
| Cinemagraph | 主格原速，另两格冻结 T；可选主格内局部运动 | 先稳像，求时间一致掩膜，人物及边缘保护，羽化 4–12 输出 px。周期端点不相容则一次自然播放，漏边退回整格原速 |

**AVFoundation 路线**　`AVMutableComposition` 装配三条选定 timeRange 的视频轨与一条同步音轨，输出时间从 0 开始。经典 `AVMutableVideoComposition` 的 frameDuration / renderSize / instructions 设计对应 [AVVideoComposition.Configuration](https://developer.apple.com/documentation/avfoundation/avvideocomposition/configuration) 和不可变指令。iOS 26 SDK 已标记旧类弃用，新实现走配置 API；避免并行修改共享 mutable composition。自定义 `AVVideoCompositing` 按 requiredSourceTrackIDs 与 compositionTime 构造 Metal 渲染，处理 context change、取消和每个请求**恰好一次** finish。Reader 的 videoComposition 输出送 Writer，以便控制配对元数据。Contact 六格先解出冻结关键帧，只对活动格解码，不能同时跑六条全分辨率视频管线。

**声音选择**　默认主叙事格有声且未被用户静音时取其原声，否则只在符合预先说明的取声规则时选另一条可用原声并标明来源，无声就无声。单张模式只取本张源。保持选中源的时间关系与有效内容，切入同一个 s，音频起始 PTS 独立换算；不混三段不同现场，不配乐，不生成、不上传语音。兼容时直通，需重编码时按真实声道输出 AAC 48 kHz，检查 priming、首尾裁切和声画偏差，边缘必要时做 ≤10 ms 去爆音。验收用拍板标靶测相对偏差 ≤ 一帧；“保留声音”指保留同步原声内容，不承诺音频位流相同。

## 6　Metal 与 Core Image

```text
HEIC / MOV → 色彩标签和方向 → Y'CbCr 解码 → 线性工作空间 RGBA16Float
    → 每格裁切 / 稳像 / 冻结掩膜 → 高光提取与半分辨率模糊
    → 线性 halation → 映射到 LUT 定义域 → 3D LUT → 回线性
    → 合成至共同画布 → 亮度相关细颗粒 → 目标传递函数 / 抖动
    → 同一个 T 的静帧分支 + 逐帧视频分支 → 元数据与编码
```

**色彩契约**　从附件读取 primaries、transfer、Y′CbCr matrix、full/video range、位深，未知时记录降级，使用明确的 SDR 解释。输入 P3、Rec.709、HLG、PQ 不可按同一 gamma 读取。v1 以可预测的 SDR 为交付目标，HDR 先在扩展线性空间做 roll-off。静帧 sRGB ICC，视频 Rec.709 及对应传递函数，使用同一参考白和可比的色域映射。HDR 直通另做 EDR、10-bit、元数据与跨端回归后才放行。

**资源组织**　`FilmRenderer` 拥有每设备一个 `MTLDevice`、命令队列、纹理缓存和复用的 CIContext。用 `CVMetalTextureCache` 包装 IOSurface 支持的像素缓冲，遇到不兼容格式一次性转换。输出池以 writer 接收的格式为准。pipeline state、LUT、采样器按设备与配方版本缓存，切屏不重复编译。Core Image 用于方向、色彩匹配、缩略和兼容降级，禁每帧 CI → CGImage → UIImage → Texture 往返。

**十种内部片种，五个对外停点**。每个 .cube 必须有来源、允许再分发的许可、自建或校准记录、版本、校验值、色域和测试色卡。此处是制作清单；代码只有名称和装载协议，未打包任何未获授权的商业 LUT。

| 停点 | 内部配方 | 选择规则 | 保护 |
|---|---|---|---|
| 自动 | Daylight / Mist | 日间中性或雾天低对比；自动也可由导演选下列已验证片种 | 三格共享主色表，不给每格随意换片 |
| 清透日系 | Linen / Cyan | 浅调高键或海岸冷色，白位柔和、阴影轻提 | 避免天空断层、白衫溢出、肤色偏青 |
| 复古胶片 | Amber / Negative | 暖光与阴天分流，轻暖中间调、压低高饱和红 | 不在红灯与脸边重复叠加溢光 |
| 暗夜映画 | Tungsten / Midnight | 混合色温或蓝调夜景，压制高光彩噪 | 保留灯牌纹理和黑发层次 |
| 黑白纪实 | Silver / Carbon | 柔和人像或高反差建筑，先按通道混合再定曲线 | 黑白仍要区分红绿相近亮度的主体 |

**LUT**　v1 使用自制 33³ RGB 表，文件头声明 `LUT_3D_SIZE`、`DOMAIN_MIN/MAX` 和编码约定。按 red-fastest 解析 35,937 个三元组，拒绝 NaN、Inf、维度错、逆域或意外 1D shaper。转换为 RGBA16Float 体纹理，三线性采样，格心坐标 `(saturate(u)·(N−1)+0.5)/N`。表前处理超域高光，表后只进行一次逆传递。缺表退中性配方并提示，不用未定义的纹理内容。单表约 281 KiB，默认只保留当前与待切换两张。

**Halation**　在单格内用线性亮度软阈值提取高光，半分辨率分离高斯核，按输出短边缩放 σ，减去锐利核心保留环带。红通道略强，亮度拐点、强度和肤色保护由校准决定。边界 clamp 到格内，不能在缝里漏光。颗粒按相当于 35 mm 细颗粒的屏幕尺度生成，使用 `jobSeed + variant + outputFrameIndex` 作为可重复相位，弱化深黑、高光与平坦肤色；静帧和影片关键帧共用同一 seed，禁每次视图刷新改变纹理。

```metal
// 单格显色中心公式。输入 working 为线性光，encodeLook 与 decodeLook
// 由已校准片种定义；haloRing 已扣除高光核心。
float3 exposed = working + haloRing * float3(1.0, 0.35, 0.12) * haloAmount;
float3 u = (encodeLook(exposed) - domainMin) / (domainMax - domainMin);
float3 uvw = (saturate(u) * (edge - 1.0) + 0.5) / edge;
float3 graded = decodeLook(cube.sample(linearClamp, uvw).rgb);
float luma = saturate(dot(graded, float3(0.2126, 0.7152, 0.0722)));
float grainMask = 4.0 * luma * (1.0 - luma);
float3 outputRGB = graded + grainAmount * grainMask * zeroMeanNoise;
```

这是显色内核的接口说明，非完整 shader。以恒等表 + 色卡验证通道顺序、黑白端点与渐变，测试 16 位中间图和解码后影片。静帧与视频关键帧对齐并统一色彩后，目标中位 ΔE00 < 2，95 分位 < 5，单独分析纹理、色度下采样边界与高光剪裁。以原生显示和外部平台回读复核。

## 7　资源、热量与时间预算

这是**待实测预算**，不代表 iOS 固定内存上限、调度 SLA 或机型实测。记录机型、系统、充电/低电、初始热态、素材是否本地、分辨率、相册权限和测试轮次。首次编译管线和热缓存分别报数。

| 资源 | 起始预算 | 限制与降级 |
|---|---:|---|
| Share 扩展 | 自身峰值增量 ≤ 28 MiB | 单路文件流，缩略长边 160，provider 峰值实测，绝不在扩展起模型或 GPU 导出 |
| 分析 | 2 路解码、1 路光流，工作集 ≤ 96 MiB | 先关键帧再精排，释放 Vision 观察与临时像素。30 张不得线性囤积 |
| 1080p 输出 | RGBA16F 每帧 15.82 MiB，NV12 约 2.97 MiB | 两个在途帧、两张可复用中间纹理。解码表面、对齐、系统池另计 |
| App 全程 | 常规峰值目标 ≤ 320 MiB，低档 ≤ 220 MiB | 按实际 footprint 看 CPU/GPU 共享与解码器占用，模型与渲染峰值错开 |
| 磁盘 | 预计导入 + 2×预计输出 + 128 MiB 余量 | 不足先回收本任务无引用缓存，再暂停。未知长度增量检查，磁盘 API 用途按提交时 Privacy Manifest 要求复核 |
| UI | 60/120 Hz 交互，滑杆首响 <100 ms | 预览长边 960–1280，拖动期间不重复导出，释放后合并最新请求 |

| 第一套阶段 | 12 张本地参考时间 | 计时终点 |
|---|---:|---|
| 交接与资源核验 | 2.0 s | 可用输入清单提交 |
| 快筛、候选精排 | 3.5 s | 选出 6–12 个候选，原片仍然按需读取 |
| 光流、计划、验证 | 2.5 s | 不等待可选云，确定可执行剪辑 |
| 渲染、编码 | 6.0 s | writer 完成，两文件关闭 |
| 预检与首帧显示 | 1.0 s | 系统可加载，App 画面可交互 |

合计 15 s 是首套 P50 目标；第二套争取在总计 30 s 内完成，第三套仅在质量和资源允许时继续。iCloud、锁屏、系统排队、用户交互等待分别计时，并同时保留从选择到出片的完整总耗时。不能通过排除慢样本制造宣传数字。

**热态策略**　nominal 正常；fair 关后台预取、缩短候选；serious 只做一套、单路分析、关 halo、多余模型和高分输出；critical 停止新 GPU 命令，释放可恢复资源并等待降温。低电模式按至少 fair，内存警告立即释放非可见预览、未用表和模型会话。恢复后连续稳定 30 秒才提档，不能因换挡反复重算已完成的作品。降级不改变人脸保护、原声、配对、同意或校验要求。

## 8　交付顺序与故障注入

| 节点 | 最小可验收交付 | 必测失败 |
|---|---|---|
| M0 骨架 | 生成工程、宿主合同测试、模拟器构建三目标、离线预览 | 合同拒绝越界、缺轨和错误预算 |
| M1 一张真 Live | 本地原声样本 → 同一时刻静帧与 MOV → 系统预检 → 相册回放 | 删 timed track、故意错 ID、静音、横拍、拒绝、保存时杀进程 |
| M2 三联 | 三条异帧率输入、峰值可测、色卡校准、同一 T 对照 | 非零时间基、HDR 混 SDR、时长不足、音频开始早/晚 |
| M3 多入口 | App Group 恢复、Shortcuts、真机 Activity | provider 被回收、重复触发、失租、宿主退出、无岛、锁屏、过期 |
| M4 智能和发行 | [盲评与回退闸门](04-agent-harness-spec.md)、支付恢复、渠道实收 | 模型拒绝、预算未知、撤销、第三方丢失声音或只剩静帧 |

用 `OSSignposter` 给入队、解码、Vision、模型、光流、GPU 提交与完成、writer、预检、保存分别打点。保留随机任务代号、计数、阶段时长与错误枚举。禁记录原图、文件名、位置、面部特征、提示词正文与资产 ID。用 Instruments 的 Allocations、Metal System Trace、Time Profiler、Energy Log 和真实系统相册共同验收。每个性能结论附原始分母、P50/P90/P95、失败与取消，不用模拟器预计真机 SLA。
