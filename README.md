# Omp for macOS

SwiftUI/AppKit 原生外壳，一个 CEF/Chromium 阅读区，通过 `omp --mode rpc-ui` 使用本机原版 Omp。

## 安装

从 [Releases](https://github.com/callum-albert/Omp/releases) 下载最新 DMG，把 Omp 拖进「应用程序」。当前发布包使用本机开发证书签名、未做 Developer ID 公证；首次打开若被系统拦截，请在访达中右键选择「打开」。应用本身不携带 Omp 二进制，仍需本机已安装并配置好 `omp`。

## 使用

打开应用，选择项目文件夹即可。也可以把应用拖进「应用程序」。首次使用前，先确保终端里的 `omp` 能正常启动，并已完成模型和账号设置。

- **原有数据**：沿用本机 Omp 的 profile、配置、凭据、skills、扩展和项目规则；桌面端只保存界面与启动偏好。
- **阅读**：离线 Markdown、数学公式、中文与符号、表格、代码高亮；思考与工具结果可折叠；公式点击复制 LaTeX，消息可复制 Markdown。Omp 标记 `display:false` 的上下文消息（例如宿主系统提醒）沿用终端行为，不在桌面端正文显示。
- **对话**：流式输出、停止、忙碌时追加跟进、模型与思考强度选择、`/` 命令匹配、Tab / Enter 补全、文件与图片附件。
- **交互**：输入框上方的原生授权卡片、选择、输入与多问题交互，以及同一个 CEF 页面中的隔离 HTML 提问表单。
- **历史**：与 omp 的 Resume 一致，跨项目按工作目录分组查看原版 JSONL 会话；未产生消息的占位会话不显示，磁盘变化（含在 CLI 中删除）自动刷新。列表按文件修改时间增量读取头部，未变化的会话不会在后台轮询中重复解析。支持置顶、重命名、分叉和桌面列表归档；运行期间列表顺序保持稳定，重新打开应用时才按上次修改时间排序。设置里可查看并一键清理无消息的空会话（移到废纸篓，可恢复）；恢复前查询占用状态；若会话正被终端中的 Omp 使用，会明确提示并拒绝切换，避免并发写入。也可以选择一个会话文件恢复。
- **并行**：每个活跃会话使用一个独立的 `omp --mode rpc-ui` 进程；当前工作目录最多保留一个空闲预热进程，任务忙碌时回收、空闲后再预热，跨目录切换按需启动。新建会话优先采用当前工作目录的预热空会话。切换或新建会话不会中止其他会话的任务；后台任务继续运行，侧栏显示忙、待确认和异常标记；空闲且无待处理内容时回收进程，会话仍由 Omp 持久化。
- **CLI 续接**：会话的三个点菜单选择「交给 CLI 继续」，等 Omp 关闭后，在终端粘贴执行。

⌘O 打开项目，⌘N 新会话，⌘B 侧栏，⌘F 查找，⌘P 工作区文件，⌘, 设置，⌘. 停止；Enter 发送，Shift Enter 换行。输入 `/` 时 ↑↓ 选择，Tab / Enter 补全，再次 Enter 发送。授权卡片可点击或按 Enter 确认；默认只授权当前调用。中文输入法正在选词时 Enter 不会发送。

设置里的「继承登录 Shell 环境」默认开启，用于沿用 PATH、环境变量和 profile。可手动指定 `omp` 路径与补充历史目录。凭据仍由 Omp 加载，不会复制到桌面设置。

## 界面与权限

左侧会话栏采用系统模糊材质，右侧栏是与阅读区同源的 Chromium 页面并使用相同的文本背景与排版；输入框与悬浮卡片在 macOS 26+ 使用 Liquid Glass，较旧系统使用原生 Material。遵循系统透明度和对比度偏好。设置是带原生红绿灯的独立窗口，外观、正文字号、阅读宽度和左右留白即时生效。

输入框的模型 / 推理与工具权限使用锚定面板。权限保留 Omp 原生语义：`always-ask` 自动允许读取、询问写入和执行；`always-ask-cached` 由 Omp 管理路径授权缓存；`write` 自动允许读写、询问执行；`yolo` 仍受显式工具规则约束。切换通过官方 `--approval-mode` 启动参数保存并续接当前会话，只改变本次连接，不重写全局配置。原生参考：[Omp 权限说明](https://github.com/can1357/oh-my-pi/blob/main/docs/approval-mode.md)。

置顶、归档和侧栏目录隐藏只保存在桌面偏好中，不删除、移动或修改原版 JSONL。重命名、分叉和恢复通过 Omp RPC 完成。工作目录名称沿用文件夹名称；点击目录行展开/折叠。会话的三个点菜单提供重命名、分叉、导出、续接 CLI、清空上下文和归档。Omp 当前的 `/delete` 只有 TUI 处理，因此删除入口会引导安全续接到 CLI，不直接改写或删除 JSONL。

材质参考 Apple 的 [macOS 27 AppKit 指引](https://developer.apple.com/videos/play/wwdc2026/289/) 和 [Liquid Glass 自定义视图指引](https://developer.apple.com/documentation/SwiftUI/Applying-Liquid-Glass-to-custom-views)。

## 配置、右侧栏与任务信息

设置中的「Omp 配置」默认展示按功能分组的常用卡片：中文名称与用途说明、对应控件、当前值、默认值及保存/恢复按钮。切换到“全部设置”可浏览完整目录，搜索支持名称、说明与配置键。未翻译的高级项保留 Omp 原始说明，缺少说明时明确提示。配置页读取官方 `omp config list --json`，展示可见配置的当前值、内置默认值、类型和说明。默认值从临时空 Profile、空项目与无覆盖环境中读取，不改动用户配置。保存使用 `omp config set`，单项「恢复默认」使用 `omp config reset`。恢复会移除全局覆盖；项目配置、环境变量或本次启动参数仍可能决定有效值。凭据条目不进入普通编辑列表。

思考过程直接使用 `hideThinkingBlock`，工具调用使用 `display.toolActivity` 的 `hidden/concise/detailed`，外部文件变更会同步到桌面。`omitThinking` 仍是上游响应设置，不用显示开关代替它。外观、字号、宽度与留白为桌面偏好，有恢复默认按钮；默认铺满可用阅读区，留白可以设为 0。

右侧栏是一个独立的 Chromium 页面（与阅读区共用同一套 marked/DOMPurify/高亮/公式与排版），在页面内提供工作目录浏览、Markdown/代码预览、Omp `/btw` 问答、会话详情、Finder 与终端入口；顶部标签页使用原生控件，文件列表和预览由该页面绘制。PDF 由 CoreGraphics 逐页渲染为图片，PPT/DOC/XLS 等使用 QuickLook 缩略图并在默认应用中打开完整内容。源码读取上限 2 MiB，单目录最多显示 5,000 项。两块右侧栏保持挂载并动画伸缩，遵循系统减少动态效果设置。顶部操作区与标签分层，避免窄侧栏按钮重叠；分界线拖动按帧合并布局，展开/收起后再提交 CEF 尺寸。PDF 预留页面比例、懒加载并使用 64 MiB 上限缓存，打开时自适应可用宽度（宽窗口纸张上限 760pt），自动调整 12–24pt 的留白和页间距，保留手动缩放；原有百分比控件或 ⌘0 可重置缩放，缩放按钮和触控板以阅读位置为锚点同步补偿滚动，避免自动锚定与缓动叠加；裁切和旋转页面使用 CoreGraphics 正确适配。文本预览支持 UTF-8/带 BOM 的 UTF-16，补充 TeX、TSV、RST、配置和无扩展名常见源码；RTF、OpenDocument、EPUB 使用 QuickLook 首屏缩略图。预览为只读；超过 20 万字符的 Markdown 显示源码，超过 3.2 万字符的代码保留原文以控制渲染开销。代码高亮在本地 Web Worker 计算，不占用页面主线程；高亮与公式结果会等滚动静止后再写入页面，并保持可见文字锚点。

阅读区左侧的短线可悬停查看你的指令与回复开头、点击跳转；早于当前已加载窗口的消息也能跳转。侧栏历史时间只显示分钟/小时/天，不按秒计时。桌面记录从提交到会话 settled 的本次任务耗时，等待授权和后台工作计入，结束后停止；有原始时间戳的历史消息显示发送时间。计时不向旧会话猜测补录，只写桌面偏好。

输入框下方直接展示扩展 `setStatus/statusKey/statusText` 和文本 `setWidget/widgetKey/widgetLines`，包括已安装的 DeepSeek 余额扩展；清理 ANSI，不访问 API Key、不重算汇率或费用。余额查询与费用口径继续由原扩展负责。设置中的扩展和技能为只读清单，技能和插件分别来自官方 `omp skill list --json` 与 `omp plugin list --json`，补充列出当前 Profile/项目扩展目录。

## 架构边界

```text
原生界面 ── 单个 Chromium 阅读区（本地资源、有限桥接）
    │
    └── JSONL RPC v2 ── 本机 omp ── 模型 / 工具 / 扩展 / 会话
```

没有 Electron、Node 后台服务、嵌入式 Omp SDK 或第二套 Agent。CEF 的 sandbox 保持启用，网页只获得复制文本与回复当前提问的接口。页面脚本和排版资源全部随应用分发，消息 HTML 会净化；外部链接在系统浏览器打开。远程图片不会自动下载，可点击链接查看。

每次只运行一个桌面会话，窗口关闭时请求 Omp 停止并通过 stdin EOF 保存退出。同一会话不支持桌面与 CLI 同时控制。另一个终端占用的会话不会被强行接管。

## 构建

需要 macOS 14+、Swift 6 工具链和 Command Line Tools。当前应用针对本机 Apple Silicon 构建，不需要安装 Node 或完整 Xcode。

```sh
zsh scripts/build.sh
```

首次构建会获取固定版本的 CefSwift 与 CEF，并校验 CEF 归档。输出 `dist/Omp.app`。脚本优先使用本机第一枚有效代码签名证书（可用 `OMP_SIGN_IDENTITY` 指定），以稳定的 designated requirement 保留 Downloads/Documents 的 TCC 授权；找不到证书时回退 ad hoc。分发到其他 Mac 前需要 Developer ID 签名与公证；当前脚本面向本机使用。

CEF/Chromium 有固定的包体和多进程开销，应用仍需携带其运行库。没有为压缩包体禁用 GPU、sandbox 或引入自制裁剪版 Chromium。

## 功能检查

不做 WebKit/CEF 选型对比。检查程序不依赖 XCTest，适用于只有 Command Line Tools 的环境：

```sh
swift build --product OmpCheck
.build/debug/OmpCheck
dist/Omp.app/Contents/MacOS/Omp --smoke-test
dist/Omp.app/Contents/MacOS/Omp --renderer-check
```

第一项验证分帧、UTF-8、v2 重组、错误拒绝、消息去重、只读历史索引和模拟进程生命周期。`--smoke-test` 使用临时目录和不会发送请求的本地模型定义，检查真实 Omp 的协议握手、状态、历史读取、隔离环境中的配置默认值/修改/还原与退出。`--renderer-check` 打开预览窗口，检查实际 Chromium 中的公式、表格、代码、桥接和表单隔离，不启动 Omp、不调用模型；同时检查旧偏好兼容、深浅色、左右留白、原生 Return / Tab 和浮动授权回车，并验证显示三态、任务时间、历史跳转与源码大小限制。预览截图保存在系统临时目录。

## 已知边界

- RPC 与 TUI 的默认行为和交互范围不完全一致。终端专属组件、MCP 登录交互等没有重写；需要时回到 CLI。
- Omp 的标准配置与 JSONL 会话是主要支持目标。自定义会话目录可在设置里补充；其他存储后端需要 Omp 提供列表接口。
- 支持数学表达式，不承担完整 LaTeX 文档编译。非法或不支持的公式保留源码，避免静默丢失。
- 为遵守 Omp 入站帧大小，直接发送的图片合计限制约 600 KB。较大文件可通过路径交给 Omp 读取。
- 退出会停止当前会话及所有后台会话的 Omp 进程。首版不提供窗口退出后常驻运行的守护服务，也不自动升级 Omp。

依赖版本和许可证见应用资源中的 `THIRD_PARTY_NOTICES.txt`。后续开发遵循 [AGENTS.md](AGENTS.md) 中的边界。

开发完成后会自动打开应用。重新构建不代表运行中的进程已经更新;需通过正常退出流程保存、关闭旧实例,再启动新版。退出流程先返回 AppKit 事件循环,再异步等待 RPC 保存结束,避免 CEF 的主队列退出回调与 AppKit 延迟退出循环互相等待。

应用图标为 `assets/Omp.icns`(第 3 款 Code 方案,含 1024px 源图与 Lucide 许可),`scripts/build.sh` 直接打入应用包。

改 SwiftUI/逻辑时的快速循环:`scripts/dev.sh`(debug 构建、替换应用内二进制、用同一稳定身份重签并重启,约数秒)。`scripts/build.sh` 的完整打包(图标、CEF 运行库、整包签名与校验)较慢,只在最终验收或改动资源/entitlements/Info.plist 时执行。

附带 RPC 进程的退出回归检查：复制 `Tests/OmpCoreTests/Fixtures/omp-rpc.py` 到临时目录并设为可执行文件，再运行 `Omp --renderer-check --lifecycle-fixture /临时目录/omp-rpc.py`。检查应完成并正常退出，不访问真实凭据或会话。

空会话首页使用原生 SwiftUI 排版。切换左右侧栏时，隐藏的同一个 CEF 页面保持挂载，正文到来后直接恢复显示，避免空首页被 Chromium 异步逐帧重排。窗口顶部与左右侧栏使用连续背景，侧栏开关分别位于各自一侧。切换会话时先显示该会话的本地缓存并同步更新侧栏选中态，Omp 的 `switch_session` 与历史校验在后台完成；权限 chip 在切换期间保持稳定，不随过渡态置灰。
