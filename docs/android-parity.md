# Desket Pocket 从 Android 到 iOS 的逐项评估

以 Android 提交 `250dde9` 为功能基线。该提交的 37 个 Kotlin 文件合计 15,934 行。iOS 起点是只显示 Hello World 的 SwiftUI 模板。这里的“复用”指两端携带同一份脚本或数据合同。“重写”指功能可对齐，但实现依赖平台。“改交互”表示 iOS 公开接口无法承诺同样的使用方式或执行时机。表中进度以本仓实际代码为准。

**优先保留角色、会话、外观和存档的一致性。** 应用内可以接近 Android 的业务流程，控件、导航动画和系统权限需要单独验收。应用外不承诺任意位置常驻。以下判断以普通 iPhone / iPad、公开 API 和面向 App Store 的分发方式为前提。

## 功能与验收差距

| Android 参照 | 可否直接做 | iOS 当前实现与尚需验证的部分 |
| --- | --- | --- |
| CoreBridge、Pocket Host、vendor | 脚本可原样复用，宿主重写 | 三份文件逐字节相同。JavaScriptCore 单角色上下文，检查 Core 摘要，传 JSON 和时钟，处理异步回执及存档。只执行内置脚本。大角色初始化及每次存档尚需真机性能采样。 |
| PocketWorkspace、PocketDesign、BrandIntro | SwiftUI 重写 | 系统 TabView 提供空间、陪伴、聊天、角色、管理五个入口，支持 iPad 侧边栏。内置零依赖 SwiftUI Canvas 矢量渲染 `brand_intro.json` 首次品牌开场动效（含视口外飞入、500ms 停顿、900ms 上拉退场与减少动态效果适配，并在设置中支持重播）。首页提供新手指引、角色英雄卡与 2×2 快捷入口。 |
| CharacterLibrary、PocketResources | 包格式复用，文件系统重写 | 文件选择、v4 角色及集合 ZIP32 预览与打包（支持同步上传）、CRC、SHA-256、规范 `contentHash`、索引完整性、路径和容量检查、依赖校验、搜索、版本共存、卸载保留存档并写入 `.removed-<sha256>` 标记阻止同步自动回装（手动重装自动清除）。 |
| CollectionCatalog、CollectionViews | 规则可复用，界面重写 | 支持显式归属、唯一成员匹配、选择集合版本、世界书与剧透开关。角色库按集合分组展示 16:9 集合主题图层（叠加成员 `collectionLayer`）。人物关系页提供可交互环形关系图（点选高亮、再次点选切换中心人物、一键启动成员）及邻接关系详情。 |
| ImmersiveBackdrop、ConversationPalette | 原生重写 | 支持关闭、跟随角色/集合光晕、指定合集、自定义相册图片（PhotosPicker）四档模式，支持应用范围（仅我的空间/全局）与强度调节；透明像素采用不透明区域加权均值预填消除黑边光晕。支持集合主题 `theme.tokens` 对话气泡配色与 WCAG AA 对比度保障。 |
| 角色启动与切换 | 流程可对齐 | 单活动角色。候选实例通过首帧检查后替换，按 characterId 原子写入存档。角色库支持未启动前独立浏览任意角色的完整档案、随包文档、人物关系与相处方式设置，也可独立打开非活动角色的纯文字会话。 |
| PresentationPlayer、CharacterView | IR 复用，渲染重写 | 处理 describe、state、plan、activity、resync。已接入完整通用关键帧轨道引擎（`x`/`y`/`scale`/`breath`/`squashX`/`squashY`、优先级、`loop`/`once`/`hold`、线性与阶跃插值），以及呼吸、眨眼、视线、弹跳、分段表情、口型、序列帧、逆变换透明命中、悬浮贴边探头（±90°）与底部坐姿。 |
| 日常养成、作息与状态条 | Core 可复用 | 喂食、玩耍、休息和唤醒（配触觉反馈），前台每分钟推进，切后台暂停，恢复时推进。饱腹、精力、洁净共用开关。 |
| PocketVoice、CompanionPower | 宿主重写 | 角色短语音按台词及情绪变速，默认 45% 音量。动画有 15、24、30 帧设置。待真机验证音效、音频打断、耗电及低电量联动。 |
| 陪伴画布、对话抽屉 | SwiftUI 重写 | 与 Android 对齐为全屏固定背景立绘 + 舞台内嵌半透明三档对话抽屉（收起 0% / 半屏 50% / 全屏 100%，支持顶部拖动手柄与速度吸附、按钮循环切换）。立绘始终固定不动（含键盘弹出时），抽屉半透明覆盖其上（支持 0%–100% 不透明度调节），抽屉外区域可直接触摸立绘，触摸回应气泡悬浮于抽屉上方。 |
| 单聊与会话 | 规则直接复用 | 本地台词、在线模型、流式临时正文、会话增删改、置顶、归档、摘要、记忆范围、历史翻页和最近 500 条保留规则。聊天页提供统一收件箱（圆形头像、在线状态点、相对时间、草稿提示与多人拼图头像）。 |
| 衣柜及对话表现 | Core 可复用 | 服饰、配件、姿态、表情按 `section` 分组展示（衣服/鞋履/着装状态/特殊状态组合），预览区提供快捷姿态切换、按住对比与触觉反馈。模型内联换装沿用 Core。 |
| 角色档案、偏好、受限素材 | 偏好可复用，受限素材需分发评估 | 档案摘要、事实、称呼、关系、口头禅、备注与随包 MD/TXT/JSON 文档搜索及阅读器（上限 500 篇、单篇 1 MiB，支持分享）已接。未在 iOS 开放成人素材开关。 |
| 记忆、重要事件、世界书 | Core 可复用 | 手动增删改、搜索、自动整理记忆开关与待处理计数提示、达到批次自动触发整理、单条及批量整理、年度事件、北京时间、条目关键词、常驻选项及个人世界书检索预算调节（400–8000 字）均已接入。 |
| ModelConnection | 请求格式复用，网络和凭据重写 | HTTPS Chat Completions，独立聊天和记忆模型，SSE（携带 `stream_options.include_usage` 与 `refusal` 校验）或整段 JSON，拒绝重定向，密钥绑定域名保存在 Keychain。已接入 `GET /models` 模型检索、聊天/记忆接口连通性测试（显示毫秒耗时）与用量记录。 |
| 对话辅助、主动关心 | 生成规则复用，触发条件重写 | 输入栏加号菜单保留手动确认入口；「链接与模型 → 对话辅助」支持独立辅助模型、全局及分角色补充提示词（2000 字上限）与自动标题、自动推荐回复（LRU 32 缓存 + 快捷胶囊）、1.2s 防抖输入补全。「主动关心」支持间隔、北京时间免打扰、连续未回复上限、电脑端避让与后台关心通知。 |
| GroupChat、GroupChatPage | 提示词和写入规则复用，轮次重写 | 2–4 人依次发言 8 次、插话、停止、共同记录、候选摘要、逐人确认写入与跨设备已完成场次双向同步（含删除墓碑隔离）均已接入。 |
| PocketNotices | 通知语义可对齐 | 重要事件最近 60 条排期 + 主动关心独立通知类别，均已注册 `UNTextInputNotificationAction` 支持在通知栏直接输入回复伙伴，轻点通知直达当前角色对话。待真机验证授权与跨时区边界。 |
| CompanionOverlay、OverlayPanel、OverlayPlacement | 应用内重写，跨应用改交互 | 应用内可选系统底部陪伴栏或可拖动悬浮角色（支持左右贴边 ±90° 探头、底部推入坐下、双指缩放、锁定、复原与集合主题气泡）。离开应用后由主屏小组件、限时实时活动（灵动岛/锁屏）及通知快捷回复承接。 |
| CompanionWidget | WidgetKit 重写 | CompanionWidgets 支持小号和中号主屏幕小组件及限时实时活动。 |
| PocketPeer、PocketDiscovery、BoundCodeScannerSheet、DesketBoundCode | 协议复用，网络、相机与识别重写 | 已完整接入：纯 Swift Reed-Solomon GF(256) 与 Desket Bound Code v1/v2 二进制及 8 位灰度光学解码器、相机实时扫码器（圆环码优先 + Vision 二维码回退 + 补光灯 + 文本邀请回退）、SHA-256 证书指纹绑定 TLS 客户端、LAN/Tailscale/IPv6 智能多路并发探测与路由缓存、局域网 UDP 39762 最佳努力发现与 8 位配对码。真机实测局域网/Tailscale 跨设备配对为下一阶段重点。 |
| PocketSync、PocketSyncSchedule、后台任务 | 数据合同复用，后台改交互 | 已完整接入 13 项同步范围（双端独立授权、规范 JSON 三向比对、冲突保留原文与拉取预览/推送待电脑确认、新密钥共享、单聊最近 500 条分页合并、群聊合并、v4 资源包 512 KiB 分块双向传输与卸载防回装）。前台支持 90s `/changes` 长轮询、3s 修改合并防抖、网络变化重选路与指数退避，后台注册 `BGAppRefreshTask` 补同步。 |
| PocketReports、UsageJournal | 原生重写 | 已接入脱敏 `UsageJournal`（`model-usage.jsonl` + 2 MiB 轮转 + 500 条内存兜底）、用量统计页（总览、按服务与模型分组、分页明细）及快速调查与诊断页（脱敏系统状态、智能排查建议、一键复制与系统分享）。 |

## 悬浮陪伴的交互决定

| 用户动作 | 在 Pocket 内 | 离开 Pocket 后 |
| --- | --- | --- |
| 看角色、看状态 | 陪伴页保留完整立绘。开启迷你陪伴后，首页预览滚出视口或进入其他列表时可显示系统陪伴栏，也可改成悬浮角色。设置页隐藏浮层以保证开关可操作。 | 主屏小组件显示最近快照和更新时间。支持的机型可在用户主动开始一段限时陪伴后显示灵动岛及锁屏实时活动。 |
| 触摸与对话 | 大画布按可见部位响应。迷你角色轻点直达当前会话半屏，避免小尺寸误触。 | 轻点快照或实时活动进入当前角色的对话。没有活动角色时返回首页。通知文本回复待做。 |
| 拖动、缩放、锁定、复原 | 单指移动、双指缩放，长按锁定或复原。按可用空间比例保存，避让底栏。 | 系统决定卡片位置。无跨应用自由拖动、透明点透、贴边和任意输入框。 |
| 喂食、玩耍、休息、衣柜 | 长按迷你角色打开快捷菜单，共用当前 Core 和存档。 | 首版以打开目标页为主。要做免开应用的动作，先建立唯一写入队列，检查角色、版本、请求 ID 和快照时间，避免扩展与主程序覆盖进度。 |
| 隐藏、恢复、关闭 | 双击或长按菜单隐藏，保留开关，在设置恢复。关闭只关闭迷你显示，停止陪伴另行确认。 | 小组件由用户添加或移除。从设置或陪伴菜单结束计时，切换角色时结束旧活动。关闭通知与关闭陪伴分别生效。 |

「设置」将应用内迷你陪伴、主屏小组件和限时陪伴分成独立入口。30 / 60 分钟计时须由用户主动开始。灵动岛紧凑态展示心形图标和剩余时间，展开态展示角色名与「回到对话」。锁屏展示名称和倒计时。系统结束活动后不自动重启。到期时通过 staleDate 标记计时结束，前台或恢复运行时请求移除活动。应用挂起期间无法保证到点移除。

普通 Live Activity 单次最多活跃八小时，结束后锁屏最多再保留四小时。WidgetKit 有刷新预算。画中画由系统托管视频播放或通话控件，无法等价承接角色的身体部位、多指手势和悬浮文本框。不要通过无声播放或伪造通话保持后台运行。

## 设备互通的先后顺序

1. **先通完整邀请和前台手动同步。** 电脑当前监听 TCP 39761。先核对本地网络用途说明、首次拒绝后的恢复、短期邀请、证书有效期和邀请携带的指纹、配对后独立凭据、双方授权和解除配对。验证错误指纹、过期邀请、重复配对和旧令牌失效。未完成身份核验前不传输资料。
2. **先读后写。** 先对同角色、同版本只读预览，再接相处偏好、个人世界书、记忆、事件、摘要、养成与衣柜。写入前复核双方版本，离线双写必须保留原文并提示选择。模型密钥不随普通设置导出。
3. **扩展到会话与资源。** 按消息 ID 完整问答合并，手机保留 500 条，电脑保留完整历史。多人只同步已结束的文字场次。资源分块传输后复用本机导入校验，尊重卸载标记和集合版本选择。
4. **再加发现和扫码。** 桌面源码 src/runtime/platform/pocket-discovery.cts 向 UDP 39762 发送子网广播。iOS 收发广播需额外 entitlement 和本地网络授权。若没有该 entitlement，保留邀请及扫码路径。采用 Bonjour 则需要电脑同时发布服务。圆环码兼容 v1/v2，验收旋转、透视、反光、低对比度和损伤。Tailscale 首先实测系统路由下的已授权地址，不假定能复刻 Android 指定 VPN 网卡的行为。
5. **最后处理调度。** 前台变更等待、约 3 秒合并本地修改和回前台核对可对齐。后台任务只有最早可执行时间，无法承诺 15 分钟轮询。离线和锁屏期间允许延迟，回前台补算养成并补同步。有服务端推送需求时另评估 APNs 和数据隐私。

## 验收与发布

- iPhone 模拟器使用独立测试应用和示例包，跑通首页进入对话、收起面板、打开和取消衣柜、开始和结束 30 分钟计时、通过系统链接回到对话，并用模拟模型验证选取推荐回复后可继续编辑。验证共享文件的字段及停止共享后删除文件。iPad 检查了宽屏并排布局。模拟器自动点击使用临时测试工程，仓库脚本只覆盖协议测试。
- 已检查应用打包包含 Core、Host 和清单。桌面本地工作区为 d9fcd84，与 vendor 记录的桌面快照不同。样例回归验证的是本地制包器的 v4 产物。测试脚本见 [Tests/run.sh](../Tests/run.sh)。
- 当前工程沿用模板部署下限 iOS 27.3。已验证主应用与扩展的真机 Debug 构建、开发签名及两份描述文件中的 App Group 权限。实际安装和锁屏交互仍待真机验证。已用项目现有品牌素材配置 Desket.icon。发布前确定最低系统版本、应用标识、图标各外观、隐私说明和扩展签名。降低下限时先按目标系统验证 JavaScriptCore 的 Intl.Segmenter、语法及 SwiftUI API。
- 视觉验收需要同一份真实多图层角色包、同一姿态、相同屏幕比例，采集 Android 与 iOS 的首页、陪伴、半屏聊天、试穿、横屏及迷你菜单。单像素合同样例和替换为品牌图的 WebP 样例不足以证明视觉一致。
- 优先真机验证大包峰值内存、首帧耗时、透明触摸、前后台连续切换、失败草稿、流式中断、弱网、锁屏和通知授权。外部入口同时覆盖无灵动岛设备、iPad 和关闭实时活动的情况。

## Apple 依据

[标签栏](https://developer.apple.com/design/human-interface-guidelines/tab-bars) · [侧边栏](https://developer.apple.com/design/human-interface-guidelines/sidebars) · [面板](https://developer.apple.com/design/human-interface-guidelines/sheets) · [辅助功能](https://developer.apple.com/design/human-interface-guidelines/accessibility)

[UIWindowScene 窗口归属](https://developer.apple.com/documentation/uikit/uiwindowscene) · [实时活动展示与时限](https://developer.apple.com/documentation/activitykit/displaying-live-data-with-live-activities) · [小组件刷新预算](https://developer.apple.com/documentation/widgetkit/keeping-a-widget-up-to-date) · [画中画与播放器](https://developer.apple.com/documentation/avkit/adopting-picture-in-picture-in-a-standard-player) · [后台调度最早时间](https://developer.apple.com/documentation/backgroundtasks/bgtaskrequest/earliestbegindate) · [广播和多播权限](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.developer.networking.multicast) · [App Review Guidelines 1.1.4、1.2、2.5.2、2.5.4、5.1.2](https://developer.apple.com/app-store/review/guidelines/)
