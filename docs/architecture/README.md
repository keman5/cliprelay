# ClipNote 与随贴架构地图

审计基于 `9f3fd6c`。仓库提供两种独立产品和一个供原生端使用的测试中继。它们分别维护账号、设备信任与中继凭据。

```mermaid
flowchart LR
  Web[React 网页] --> API[ClipNote Worker]
  API --> D1[(D1 账号和剪切板)]
  Mac[Mac 工作区和菜单栏] --> Native[Swift 剪贴板与设备功能]
  Phone[iOS 工作区] --> Native
  Extensions[iOS 键盘和分享扩展] --> Native
  Native --> SQLite[(本机或 App Group SQLite)]
  Native --> Keychain[(设备密钥与中继凭据)]
  Native --> LAN[Bonjour 和已配对设备]
  Native --> Relay[ClipRelay Worker]
  Relay --> R2[(限期保留的密文)]
```

| 范围 | 权威实现和状态所有权 | 运行或验证入口 |
| --- | --- | --- |
| 网页 UI 与会话 | `ClipboardComposer` 持有录入草稿和反馈。`ClipboardHistory` 渲染历史列表、筛选工具栏及分页，并管理复制反馈。`historyView.ts` 定义历史状态转换，页面协调需要同时影响录入和历史的操作。`useWorkspace.ts` 持有会话、保存串行化和服务端版本。 | `scripts/verify-browser.mjs` |
| 网页领域与 API | `shared/clipnote.ts` 定义 API 路径、HTTP 方法、会话和工作区 JSON，以及账号、分类和内容校验。分类是否可用由当前工作区的已保存分类决定。 `src/utils/clipboardLogic.ts` 定义浏览器条目编辑、标签归一和时间线。 `worker/index.ts` 路由并执行 HTTP 入口约束，`worker/session.ts` 拥有账号认证、Cookie 与登录锁定。 `src/utils/api.ts` 处理浏览器请求。 | `npm run lint`、`npm test`、`scripts/verify-api.mjs` |
| 网页持久化与配置 | D1 迁移负责表结构。 `worker/workspace.ts` 用账号和版本保护批量工作区写入，并在一个 D1 读取批次中生成一致的工作区快照。 `wrangler.jsonc` 定义运行绑定。 | 根目录 `build.sh`、`deploy.sh` |
| 原生 UI 与主应用状态 | `App.swift` 中的主线程 `Model` 持有同步实例、页面投影和通知。`MacClipboard` 与 `PhoneClipboard` 管理各自的采集生命周期，`SyncSchedule` 管理同步忙碌状态、重试和补发。`SyncRequest` 定义手动、自动与单条发送的收件范围和结果文案。Mac 工作区、菜单栏和 iOS 历史各自持有交互状态，共用历史投影与搜索。键盘使用分页。历史来源筛选共用记录方向优先、旧数据按已配对名称回退的规则。列表、预览、详情和明文导出共用 `HistoryPrivacy` 的打码规则。 | `scripts/build.sh --mac-view-qa` 和 iOS UI tests |
| 原生历史与缓存 | `Shared/Library.swift` 通过本机保存、接收、定向发送和备份导入入口管理历史写入，另外管理过期维护及跨表事务。`StoredClip` 管理记录编码、复制去重、私有标记，以及相同内容的置顶、阅后即焚、到期和删除范围。`Shared/HistoryReader.swift` 管理列表、搜索、分页和读缓存。`Shared/HistoryCapacity.swift` 管理容量回收。`Shared/HubHistoryStore.swift` 管理设备历史发布和缓存关联。`Shared/LibrarySchema.swift` 拥有数据库结构和迁移。`Shared/SQLiteConnection.swift` 管理连接、语句、互斥访问和事务。App、键盘、分享扩展可各自打开同一 iOS App Group 库。`Archive.swift` 负责备份格式以及还原入口。加密备份和明文导出共用历史库的只读快照。 | Mac 后台套件和 `--network-qa --hub-history` |
| 原生短语 | `Shared/PhraseStore.swift` 管理短语校验、容量、排序、分页和写入。键盘、备份和旧库迁移使用同一存储接口。Library 将备份里的短语和历史条目放在同一事务中。 | Mac 后台套件和备份回归 |
| 原生配对与设备目录 | `Shared/PeerDirectory.swift` 拥有直接配对、当前可用设备、可信目录和局域网地址。目录变更在写事务中清理失去信任的发送任务。撤销配对时 Library 在同一事务中移除该设备的历史缓存。 | `--network-qa` |
| 原生协议与设备身份 | `Shared/Wire.swift` 拥有条目、配对与加密信封的数据契约。身份与中继凭据分别用 Keychain 保存。 | `scripts/verify.mjs`、`--network-qa` |
| 原生传输与失败恢复 | `Shared/Transport.swift` 的 `Exchange` 管理局域网监听、发布服务、配对、接力和回执。Mac 和 iOS 共用监听入口，各自显示错误。`Shared/LANDiscovery.swift` 管理 Bonjour 浏览、设备地址、邀请列表、权限错误和上线事件。`Shared/LANFrame.swift` 管理 TCP 帧及单次请求的完成、超时和取消。`Shared/Cloud.swift` 拥有 HTTPS 中继、配置与凭据。`Shared/DeliveryQueue.swift` 管理待发数据、重发、回执和租约。`Shared/Synchronization.swift` 拥有一次同步的发送、接收与回执顺序，共用传输层的暂停判断。`Exchange.Event` 将已落盘的传输事件交给主线程，应用决定如何反馈。应用与扩展各自决定何时触发同步。 | `--network-qa`、`scripts/verify.mjs --local-only` 或 `--duplex-only` |
| 原生权限与偏好 | 系统粘贴板、局域网、相机和键盘授权由系统控制。 `project.yml` 定义 Bonjour 服务名与 iOS App Group 标识，主应用和扩展从构建后的清单读取配置。`Shared/AppGroup.swift` 为运行时解析该配置。 `ClipRelayPreferences` 定义采集、历史隐私、发现与同步开关的键及默认值。SwiftUI 和后台逻辑共用这些定义。 | `--keyboard-setup-qa`、`--history-ui-qa` |
| 密文中继 | `cliprelay/cloud/relay.js` 处理 HTTP 和投递、读取授权。R2 拥有过期密文。 `cliprelay/cloud/wrangler.jsonc` 定义资源绑定及默认检测主机。 | `cliprelay/cloud/deploy.sh`、`scripts/verify-cloud.mjs` |
| 发布与工具 | `cliprelay/project.yml` 定义原生 target、签名和 Bundle ID。根目录 `scripts/build.sh` 是原生构建入口。项目内 `cliprelay/build.sh` 实现本地构建。 | 浏览器与 Apple 测试在后台执行 |

`npm run lint` 和 ClipNote CI 使用 TypeScript 实际解析的依赖图，阻止网页和 Worker 互相引用、公共契约反向依赖，以及项目源码内的循环引用。原生 CI 用 Swift 编译器的依赖图检查 macOS 与 iOS 模拟器两种编译下的 Shared 模块，阻止它直接依赖 AppKit、UIKit 或 SwiftUI。CI 检查 XcodeGen 实际生成的源码归属和 target 依赖，运行 `scripts/build.sh --storage-qa` 验证 SQLite 迁移、加密备份和跨表回滚，并运行 `scripts/build.sh --ios-build-qa` 检查 iOS 主应用与扩展构建后使用的 App Group 和 Bonjour 配置。

依赖应从产品入口指向使用的领域能力和运行适配器。共享规则可被多个入口调用，原生扩展可依赖 `Shared`，运行框架和入口状态由各自适配器持有。网页与原生端分别演进数据格式。原生协议、既有备份、SQLite 迁移、网页 API、Cookie 和 D1 均有现有使用方。

键盘与分页耗时诊断共用 `Library.historyPage`，一次读事务返回筛选后的总数、页码与条目。

`Exchange.observeOnlinePeers` 将局域网发现映射到当前可同步的设备，`Exchange.DeliveryRoute` 贯穿投递、转发、事件和同步结果。应用将传输结果转为界面反馈。

从仓库根目录运行 `scripts/build.sh --network-qa --hub-history` 可复测 Mac 间的设备历史。`scripts/build.sh --sync-qa` 构建 Mac 和模拟器测试产物并执行历史同步与双向投递。`CLIPRELAY_SIM` 可以指定现有 QA 模拟器。

架构决策见 [决策记录](decisions.md)。待治理项和验证证据见 [进度](progress.md)。
