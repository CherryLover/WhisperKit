# AXMacUI — WhisperAX 的 Mac 界面

只认 `AXEngine` 协议；具体引擎（AXWhisper / AXCohere / AXGemini）只在 `ModelRegistry.defaultProviders` 出现一次。

```
AXMacUI/
├── AXMacRoot.swift          入口：AXMacScene（App 级 AppStore + 主窗口 + Settings 窗口 + Window(usage) 用量与费用）
│                            · AppCommands（文件菜单 ⌘N / ⌘O / ⌘R）· AXMacRoot（侧栏 + 主区域；拖放；云端确认弹窗 gate）
├── Store/                   状态（@Observable，主线程）
│   ├── AppStore.swift       唯一状态源：route / sheet / 历史 / 上传 / 新录音（canStartNew）/ inputs（设备表）/ mic（监听）
│   │                        / gate（云端确认）/ trial（试识别）/ usageFocus；WorkState（+ cloudError · kept 采样供重试）
│   ├── AppStore+Flows.swift 录音、文件队列、整理全文 → 同一条「识别 → 保存 → 上传」路径；retryWork（错误卡片重试）
│   ├── FileQueue.swift      批量文件排队表（纯值类型）：waiting → running → 出队 / failed
│   ├── LiveSession.swift    一次录音 = AudioSource + LiveTranscriber + 波形；暂停 / 换麦克风（notice → 录音页「已切换到 xxx」）
│   ├── ModelRegistry.swift  拍平所有 Provider：安装状态、下载（云端 = 验证 Key）/ 取消 / 删除、选中（keepsSelection：云端出错不换）、
│   │                        引擎缓存（本地加载即 1 s 静音预热，计费引擎不预热；forget = 换 Key 后丢掉旧引擎）
│   │                        + load(id)：不改选中的旁路引擎（试一下识别 = 云端、测试麦克风 = 本机），只缓存一个
│   ├── Record.swift         Record（+ modelID / runtime / cost / notes，旧 json 兼容）/ UploadReport；按日期分组、全文搜索、标题
│   ├── RecordStore.swift    磁盘：Records/<uuid>/record.json + audio.wav
│   └── Prefs.swift          UserDefaults 键（上传四键与旧版共享；快速录音组合 ax.quickCombo；云端 ax.cloudMode / ax.diarize /
│                            ax.vocabulary / ax.cloudEndpoint / ax.cloudConfirmed / ax.usageLabels / ax.micTestModel）
│                            + WhisperTuning 注入 + cloudBase() / usesRelay + longFileSeconds（DEBUG -AXLongFileMinutes）
├── Cloud/                   云端（引擎无关的 App 侧，纯逻辑 + AppStore 扩展）：Key · 用量 · 错误文案 · 确认 · 试识别
│   ├── KeychainStore.swift  SecretStore 的钥匙串实现：service = <bundle id>.api-keys，account = Capabilities.keyAccount
│   ├── UsageLedger.swift    UsageFeed（引擎 → App 的全局接线点）+ 账本：usage.jsonl 追加 / 读（坏行计数）/ 区间 / 每记录花费 / 清空 / rebuild（重建统计）
│   ├── UsageSummary.swift   汇总纯值：费用 · 时长 · 请求（失败 / 失败未计费）· 按模型 · 按天 · CSV
│   ├── CloudText.swift      CloudError → L() 用户文案（唯一翻译处）：userMessage · title · tone（红/橙/灰）· fix（下一步）
│   │                        · CloudLinks（AI Studio Key / 价格页 / Billing / 限额）· Money（≈ $0.0008 格式 + 按时长估价）
│   ├── CloudFlow.swift      AppStore 扩展：connectUsage · absorb（入账 + 回写 Record.cost）· costSoFar · saveKey ·
│   │                        connectKey / verifyKey（存 Key 即验证）· storedKey · DEBUG -AXGeminiKeyImport
│   ├── CloudGate.swift      首次使用确认 / 长文件（> 30 分钟）预估费用确认 → gate；passGate / passGateLocally / useLocalModel
│   │                        · GateHost（主窗口在前台 → sheet，否则 → 独立浮窗）· openCloudSettings
│   └── CloudTrial.swift     试一下识别：TrialSample（Resources/Samples 4 段 say 生成的 m4a）· CloudTrial 状态 · UsageLabels
├── MenuBar/                 08 菜单栏快速录音（主窗口关掉也能用）
│   ├── MenuBarController.swift NSStatusItem + NSPopover；快速录音 / Esc 热键（偏好变了即重注册，结果写回 quickKeyFailed）
│   ├── HotKey.swift         Carbon RegisterEventHotKey：全局快捷键，无需辅助功能权限；isRegistered 报告占用
│   ├── KeyCombo.swift       快捷键值类型（纯逻辑）：编解码 · 按键事件 → 组合 · 显示 · 冲突校验；AppShortcuts（App 内快捷键唯一出处）
│   ├── QuickFlow.swift      AppStore 扩展：toggle / 完成并复制 / Esc 放弃 / 剪贴板；quickPhase
│   └── QuickPanel.swift     面板四态：空闲 · 录音中 · 整理中 · 已复制
├── Overlay/                 录音悬浮气泡（主窗口录音 / 快速录音都显示；开关 ax.recordingBubble 默认开，在设置 › 录音 › 录音时）
│   ├── BubbleController.swift NSPanel（不抢焦点、全空间、全屏之上）；跟随 app.live 淡入淡出，贴活跃屏幕底部居中
│   └── BubbleView.swift     纯视图：红点 · 计时 · 波纹（复用 LiveSession.levels）· 悬停停止；下行单行实时字
├── MicCheck/                设置 › 录音 的麦克风检查（选择即生效 · 实时电平 · 测试麦克风）
│   ├── MicMonitor.swift     轻量监听：一路 AudioSource → levels；测试录音从同一路流里截 ≤ 5 s → 回放 + 识别
│   ├── MicTest.swift        测试流程状态机（纯值类型）：idle → recording → transcribing → heard / failed / needsModel
│   └── MicFlow.swift        AppStore 扩展：watchInputs（插拔刷新）· monitorMic（开关监听）· chooseMic（成功才保存）
├── Audio/                   音频（纯逻辑，无 UI）
│   ├── AudioSource.swift    录音来源协议 + FileAudioSource（文件按真实节奏回放，代替麦克风）+ 电平（dB 映射）
│   │                        + switchDevice（换设备失败退回原设备，录音页 / 监听共用）+ MicNotice
│   ├── AudioCapture.swift   AudioSource 的麦克风实现：AVAudioEngine → 16kHz 单声道 Float
│   ├── AudioDevices.swift   CoreAudio 输入设备列表（UID 持久化；滤掉引擎临时聚合设备）+ observe 热插拔
│   ├── AudioDecoder.swift   任意音视频文件 → 16kHz Float（AVAssetReader 一条路径）
│   ├── LiveTranscriber.swift 引擎无关的伪流式：停顿处切刀定稿 + 反复识别未定稿窗口；记录每轮耗时
│   │                        + LiveStrategies（一处分流）：WindowedLive（上面的 tick）/ NativeLive（StreamingTranscriptionEngine：喂采样收 partial/final）
│   ├── ConfirmPolicy.swift  定稿规则（纯函数）：两轮一致且非末段 → 定稿；停顿 / 超窗 → 切刀
│   ├── Playback.swift       结果页播放器，供高亮正在播放的段落
│   └── Wav.swift            Float ⇄ 16-bit WAV（存档 / 导出 / 上传共用）
├── Output/                  结果往外走的两条路
│   ├── Exporter.swift       txt / md / srt / vtt（纯函数）
│   └── Uploader.swift       线协议同旧版 TranscriptUploader：JSON 文本 + multipart audio_file
├── Support/
│   ├── Localize.swift       L()：本地化唯一入口
│   ├── Format.swift         时间 / 体积 / 文字拼接（TextJoin）
│   ├── Demo.swift           DEBUG 演示态：-AXDemoState（样例数据、临时目录）；否则真实启动后交给 DemoAuto
│   ├── DemoAuto.swift       DEBUG 端到端自动化：-AXAutoModel / -AXAutoFile / -AXAutoLive / -AXAutoQuick / -AXOpenSheet；结束打印 [AXAuto] usage …
│   ├── DemoData.swift       演示态样例数据
│   └── DemoRemote.swift     DEBUG -AXRemote 1：容器 tmp/ax-cmd 命令通道（调按钮背后的同一批方法）+ App 自截图（锁屏也能画）
├── Views/
│   ├── Theme.swift          颜色、按钮样式（带按压 / 悬停）、进度条（宽度平滑）、页头
│   ├── Motion.swift         动效唯一出处：曲线（spring / snappy / bouncy / fade）· MotionTransition（page / item / row / rise）·
│   │                        AXPressStyle（axPress / axPressDark / axIcon / axRecord）· .motion / .rollingNumber / .morph
│   ├── Sidebar/             SidebarView（搜索 + 新录音 · 历史分组 · 模型芯片 · 设置）+ QueueSection（转写队列）
│   │                        + ModelSwitcher（芯片：绿本机 / 蓝云端 / 橙出错 + 点开的切换菜单）
│   │                        NewRecordingButton 也用在结果页 / 进度页页头
│   ├── Screens/             01 Onboarding · 02 Home · 03 Recording · 04 Working ·
│   │                        05 Result + ResultBar · 07 ErrorViews
│   ├── Sheets/              ModelPicker（全部 / 本机 / 云端 · 能力标签 · 云端角色与自付费提示）· 06 ExportMenu（popover）
│   ├── Cloud/               云端界面（设计稿 SettingsCloud / CloudKeyStates / CloudTryStates / CloudUsage* / CloudDialogs / CloudErrors）
│   │   ├── CloudBits.swift      积木：NoteBox · BillingNote（自付费）· FreeTierNote · Dot · EnginePill · CapabilityTags · FlowRow · Segmented
│   │   ├── CloudTab.swift       设置 › 云端：Key 卡片 · 试一下识别 · 网络（直连 / 中转）· 识别方式 · 词汇 · 本月用量 · 隐私
│   │   ├── CloudKeyCard.swift   Key 卡片六态（未配置 / 测试中 / 已连接 / Key 无效 / 地区 / 额度），状态只读 registry
│   │   ├── CloudTryCard.swift   4 段示例 + 自己的文件；识别中 / 成功（文字 · 耗时 · 费用）/ 失败（下一步）
│   │   ├── UsageView.swift      用量与费用窗口：范围 · 汇总四卡 · 每日柱状图（Swift Charts）· 导出 CSV · 清空 · 空 / 加载 / 错误
│   │   ├── UsageTable.swift     明细行 + 展开详情（算式 · 跳转记录）；AppStore 显示名换算（模型 / 记录 / 单价）
│   │   ├── CloudDialogs.swift   gate 弹窗：首次使用（不再提示）· 长文件预估费用 + GatePanel（主窗口不在眼前时的独立浮窗，⌥Space 首次云端也看得见）
│   │   └── CloudErrorCard.swift 进度页云端错误卡片（重试 / 检查设置 / 改用本机模型）· 录音页 LiveErrorNotice
│   ├── Settings/            设置窗口（SwiftUI Settings scene，⌘,）：SettingsView（通用 · 录音 · 云端 · 快捷键 · 上传 · 高级）·
│   │                        ShortcutsTab（快捷键 + 按键录制控件）· SettingsParts（分组 / 行等积木）·
│   │                        MicSection（设备下拉 + 实时波形 + 权限引导 · 测试麦克风）
│   └── Parts/               ModelBits（徽章 + DownloadAction）· MicNoticeView（换麦克风后的短暂提示，录音页 / 设置共用）
└── Resources/             Localizable.xcstrings（en 源 + zh-Hans，key = 英文原文）
                             · Samples/try-{zh,en,mix,meeting}.m4a（试一下识别示例，macOS say 生成，16 kHz AAC，共 ≈ 0.5 MB）
```

## 数据流

```
麦克风 ─► AudioCapture ─┐                         LiveStrategies.for(引擎)
文件回放 ► FileAudioSource ┴► LiveSession ─► LiveTranscriber ─┬─ WindowedLive ──tick──► engine.transcribe(窗口)
          （AudioSource 协议）                 │               │                      └► ConfirmPolicy ─► 黑字 / 灰字
                                              │               └─ NativeLive ──feed──► TranscriptionStream ─► partial(灰) / final(黑)
                         stop ────────────────┘
文件×N ─► FileQueue ─pump─► AudioDecoder ─┐
录音全部采样 ──────────────────────────────┴─► AppStore.runWork ─► engine.transcribe(全部) ─► WorkState（进度 / 逐段）
                                                  └► Record ─► RecordStore ─► Uploader ─► UploadReport
                                                        ├─(copyWhenDone)─► 剪贴板 + 面板「已复制」
                                                        complete ─► 队列下一个 / 结果页
⌥Space / 菜单栏面板 ─► startRecording(copyWhenDone: true) ─► 与上面完全相同的录音 → 识别 → 保存 → 上传
计费引擎 ─onUsage─► UsageFeed ─► AppStore.absorb ─► UsageLedger(usage.jsonl) + Record.cost
```

**记录 id 先定**：录音开始时生成（LiveSession 的 `options.usage.recordID`），文件在 WorkState 创建时生成；
实时 + 整理 + 重试的用量都记到同一 id 名下，`finish` 用这个 id 建 Record。

**AppStore 的归属**：挂在 `AXMacScene` 的 `@State` 上（App 级），主窗口只是它的一个视图；
`MenuBarController` / `BubbleController` 在第一个窗口出现时装一次，之后与窗口生死无关。
两者都只是 AppStore 的观察者（`withObservationTracking` 跟随 `app.live`），业务流里没有任何显示 / 隐藏调用。

## 约定

- **文案只走 `L("English key")`**：包内资源不被 App 的 catalog 提取；`LocalizationTests` 会 grep 源码，
  任何没有 zh-Hans 的 key 都会让测试失败。注意 Xcode 会为 key 生成符号，「Rename」与「Rename…」这类只差标点的 key 会冲突。
- **引擎失败一律就地显示**：下载失败 → 卡片；加载失败 → 录音页状态胶囊；转写失败 → 进度卡片。没有弹窗。
- **批量队列**：拖入 / ⌘O 多选全部入队（非音视频扩展名直接丢弃），同一时刻只跑一个；每个文件各自一条记录 + 自动上传。
  失败项留在侧栏队列里（✕ 清除），不阻塞后面的文件；只剩它一个时进度页显示错误卡片。
- **保留原始音频**（`ax.keepAudio`，默认开）：关闭后不写 audio.wav；自动上传用内存里的采样照常发音频；
  之后的重试 / 再上传只能发文本，音频通道明确记为「未保留原始音频」失败，不发空 WAV。
- **动效只走 Motion.swift**：视图里不写 `.animation(` / `withAnimation` / 魔法时长，一律 `.motion(value:)`、
  `.transition(MotionTransition.x)`、`.rollingNumber(_)`、`.morph(Morphs.x)`、`.buttonStyle(.axIcon …)`；
  它们读 `accessibilityReduceMotion` 自动退化（无位移 / 缩放 / 形变，只剩 0.18 s 淡入淡出）。AppStore 不碰动画，测试不受影响。
  主区域按 `DetailView.Page` 换页（新页 0.98 + 8pt 浮入，旧页 0.12 s 淡出）；形变命名空间经 `\.morphSpace` 下发：
  主区域（首页录音键 ⇄ 录音页红点）、侧栏（选中白底滑动）、结果页（播放黄底滑动），同一命名空间内同一 id 至多一处在场。
  DEBUG `-AXMotionScale 6` 把全部动效放慢 6 倍，用于截过渡中间帧。
- **截图 / 验证**：`-AXLongFileMinutes 0.1`（DEBUG，把长文件确认阈值调低）；`-AXDemoState onboarding|model-failed|home|recording|progress|finalize|result|export|upload-failed|nospeech|mic|models|settings|queue|menubar|menubar-idle|menubar-done|bubble`
  用临时目录渲染样例数据（settings = 启动后打开设置窗口，停在上次的 tab）（menubar* 自动弹出菜单栏面板；bubble 显示悬浮气泡，其他演示态不显示气泡；`-AXDemoAppearance dark|light` 强制外观，见 Demo.swift）；以下 -AXAuto* 见 DemoAuto.swift：`-AXAutoModel cohere-transcribe-2-nano -AXAutoFile '<沙盒内路径>|<路径2>'` 走真实下载 + 队列转写，
  日志 `[AXAuto] record …` 每条记录一行；
  `-AXAutoQuick <沙盒内 wav>` 用 FileAudioSource 回放代替麦克风走一遍快速录音，结束后剪贴板应是转写文字（`pbpaste` 核对）；
  `-AXAutoLive <沙盒内路径>` 把文件当麦克风按真实节奏「录」一遍：录音 → 停止 → 整理全文 → 保存 → 上传，
  日志打印实时全文与每轮识别耗时（`[AXAuto] tick …`）。远程验证不需要点麦克风授权。
- **快捷键**：App 内（⌘N 新录音 / ⌘O / ⌘R / ⌘,）全部定义在 `AppShortcuts`，文件菜单、设置页、冲突校验共用；
  ⌘N 换掉了 WindowGroup 默认的「新建窗口」。全局快速录音默认 ⌥Space，存 `ax.quickCombo`（`"修饰键:键码"`，`""` = 清除）。
  录制时 `app.capturingShortcut` 让 MenuBarController 先注销全局热键，Esc 取消；`KeyCombo.problem` 挡住
  无修饰键 / App 内 / 系统保留组合，被别的 App 占用由 `HotKey.isRegistered` → `app.quickKeyFailed` 就地提示。
  日志 `[AXHotKey] register … → ok|failed` / `unregister …` / `recorded …`。
- **设置是独立窗口**：入口有 App 菜单「设置…」、⌘,、侧栏按钮、「检查地址」（先 `SettingsTab.upload.select()` 再 `openSettings()`）。
  录音 tab 里给「录音时显示悬浮气泡」预留了位置（feature/mac-bubble）。
- **麦克风检查（设置 › 录音）**：页可见且没在录音时 `app.mic` 才存在（`.task(id: app.live == nil)` 开、`onDisappear` 关；
  离开 tab / 关窗口 / 开始正式录音都会释放，`beginRecording` 第一行也先 `monitorMic(false)`），绝不与录音抢设备。
  测试录音不另开采集，从监听流里截 ≤ 5 s；只写临时 WAV 供回放，不进历史、不上传；识别只走本机模型（`micTestModel` + `registry.load`，不上传、不计费）。
  设备选择用下拉菜单（Picker .menu，系统打勾当前项；存下的设备拔掉时显示「默认麦克风」）；`chooseMic` 录音中切 LiveSession、否则切监听，**换成功才写偏好**。
  电平 `AudioLevel.of` 是 -60…0 dBFS → 0…1（环境声也看得见起伏）。日志 `[AXMic] monitor start|stop` / `switch … → ok|failed` /
  `inputs …` / `test 4.6s → N chars`（只记字数不记内容）。
- **云端（Gemini）**：选中即全程用它（实时 Live 1 / 整理与文件 Transcribe 1），不混用、不回落本机。
  Key 只在 Keychain（`KeychainStore`），`saveKey` 存 / 删后 forget + refresh；模型卡片的「下载」= 验证 Key。
  错误一律经 `ModelRegistry.describe` → `CloudError.userMessage`；遇到 CloudError 会 refresh 状态（Key 无效 → unavailable 但保持选中）。
  实时中断（`LiveTranscriber.liveError`）录音继续，录音页胶囊提示，停止后照常整理。
  验证：`-AXGeminiKeyImport <容器内文件>`（DEBUG；读入 Keychain 后删文件），配合 `-AXAutoModel gemini-transcribe-1 -AXAutoFile/-AXAutoLive`，
  日志 `[AXAuto] usage …` 每条用量一行 + 汇总。验证实例的 Keychain 条目：`security delete-generic-password -s com.argmax.whisperkit.WhisperAX.verify-<slot>.api-keys -a gemini`。
  **界面（设计稿 Features §7 / §8）**：
  · 自付费提示 `BillingNote` 出现在：设置 › 云端 Key 卡片（常驻，保存成功加「已保存。」）、首次使用弹窗、模型选择云端卡片；免费层提示在「数据与隐私」与首次弹窗。
  · 模型芯片 / 首页隐私提示 / 录音页胶囊 / 结果页来源标识：只有「本机」「云端」两种说法，跟当前模型走；云端出错一律橙色，绝不自动换模型。
  · 进度页云端失败 → `CloudErrorCard`：重试（`retryWork` 用留下的采样，记录 id 不变）· 检查设置 · 改用本机模型（`useLocalModel` 后重跑）。
  · 开始录音 / 导入文件先过 `confirmCloud`（首次）与 `confirmLongFiles`（> 30 分钟，AVURLAsset 读时长）；弹窗挂主窗口。
  · 试一下识别不管当前选中什么，永远用云端模型（`registry.load`），来源 = test，`UsageLabels` 记「示例：xxx」。
  · 测试麦克风永远用本机模型（`micTestModel`：选过的 ▸ 当前本机 ▸ 第一个已安装），结果下方「始终用本机模型识别：X · 0.4 秒」。
  · 能力标签 `CapabilityTags.tags` 是纯函数，只读 `Capabilities`（含 `roles`：实时 / 整段两个 API 模型的显示名与续接时长）。
- **Keychain + ad-hoc 签名**：每次重新构建 cdhash 变，旧 Key 条目的 ACL 不认新二进制 → 读 Key 时系统弹授权框并**阻塞** refresh
  （无人值守 / 锁屏时永远卡住，表现为模型状态停在 notInstalled）。验证实例重建后先 `security delete-generic-password -s <id>.api-keys -a gemini` 再填 Key。
- **无人值守验证**：`-AXRemote 1` 打开 DemoRemote 命令通道（容器 tmp/ax-cmd），`snap` / `tall` 由 App 自己把窗口图层画成 PNG（锁屏可用）。
- **本地 mock（AXKit/Tools/gemini_mock.py，仅开发用）**：标准库实现 GET models · POST interactions（词级 annotations + usage）·
  Files API 两步 · WebSocket Live（setupComplete / interim / input transcription / usageMetadata / turnComplete）；
  `GET /__mock?mode=ok|402|400|429|region|500&delay=秒` 切行为。验证实例把 自定义中转 设为 `http://127.0.0.1:<port>`、Key 填假值即可走通成功路径。
- **NSStatusItem.isVisible 只在变化时赋值**：它会自动写 UserDefaults，无条件赋值会经 didChangeNotification 无限递归。
- **快速录音只多一个标志**：`LiveSession.copyWhenDone` → `WorkState.copyWhenDone` → `finish` 末尾复制。不要另起识别 / 保存路径。
- **实时链路的性能依据**（M4 Max + Cohere Nano，`CohereLiveIntegrationTests` 实测）：一轮识别 p50 ≈ 0.15–0.19 s、
  p95 ≈ 0.2–0.3 s，远小于 1 s 步长；窗口靠停顿切刀稳定在 ≤ 8 s。首轮的一次性 MLX 预热（≈ 3 s）由 `ModelRegistry` 在加载时用 1 s 静音吃掉，
  且选中 / 启动即后台预加载：App 内首轮 tick 实测 3.05 s → 0.08 s。
- **测试**：`CohereLiveIntegrationTests` 用真实 Nano 跑 zh / zh×9 / jfk×6（> 60 s，跨 35 s 块），断言定稿只增不改、
  时间不重叠、整理全文 == 离线转写、实时全文与之 CER ≤ 15%；权重取 `AX_COHERE_ROOT` ▸ App 沙盒，缺失即跳过。
  `MicCheck/MicCheckTests`：电平 dB 映射 · 聚合设备过滤 · MicTest 状态机 · 监听（文件回放 + 假识别）· 换设备失败退回。
