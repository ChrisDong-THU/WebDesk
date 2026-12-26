# 开发指南

适用版本：0.6.3。本文说明代码结构、本地开发、测试和构建；服务器部署见[自部署指南](self-hosting.md)。

## 架构与来源

WebDesk 由浏览器主控端、Windows 被控客户端和信令服务组成。

```mermaid
flowchart LR
  B[Vue 浏览器端] <-->|认证与信令| S[Node.js / Socket.IO]
  A[Windows 托盘] -->|显示、退出、电源事件| H[Dart 常驻进程]
  H <-->|注册与信令| S
  H <-->|按需启动、进程管道| W[Flutter 界面与媒体]
  B <-->|WebRTC 媒体与数据通道，直连或 TURN 中继| W
  W --> N[Windows 原生服务与会话辅助进程]
  N --> D[桌面采集与输入]
```

| 目录 | 职责 |
| --- | --- |
| `src/` | 浏览器界面、WebRTC 连接、远程输入、文件与剪贴板 |
| `server/` | 设备注册、会话认证、信令转发和网页静态资源 |
| `shared/` | 通用协议定义与传输限制 |
| `desktop/flutter/` | Windows 界面、托盘、会话及媒体资源管理 |
| `native/windows/` | LocalSystem 服务、进程身份校验、命名管道、桌面切换与输入 |
| `native/flutter/` | 原生采集、系统声音桥接、依赖清单与补丁 |
| `third_party/` | 上游源码、来源清单与许可证 |
| `scripts/`、`tests/` | 构建、校验和测试 |
| `build/inno/`、`deploy/` | Windows 安装器与服务器部署配置 |

视频、音频、文件和剪贴板通过 WebRTC 传输，信令服务不接收这些内容。正常桌面使用原生 WebRTC 采集；安全桌面使用辅助进程提供的 BGRA 帧，在客户端转换为 I420。系统声音由独立的 WASAPI loopback 采集，默认关闭，不采集麦克风。

当前功能边界：

- 采集首个枚举显示器，未提供显示器选择界面。
- 最高画质档请求 4320p；实际分辨率和帧率受显示器、编码能力及网络影响。安全桌面采集最高 30 FPS。
- 工具通道使用 WebDesk tools v2，单个文件上限为 2 GiB。网页、服务端和客户端应同步更新。
- 锁屏和安全桌面控制依赖已安装的原生服务，仍需通过 Windows 登录认证。

### 连接恢复与媒体策略

当前版本只接受会话协议 1。网页、客户端、服务端在认证时交换 `protocolVersion`；画质设置必须带齐当前字段。协商 Offer/Answer 必须有递增编号，过期回复与旧 ICE 世代不会改变当前连接。修改协议版本时，`shared/protocol.mjs` 与 Dart `protocol/version.dart` 必须同步，发布检查会校验二者。

短暂媒体断开由主机在同一 peer 上最多两次 ICE restart，保留音视频与工具通道。信令丢失时，网页在 60 秒内按 2/4/8/10 秒间隔重新认证并建立新会话；手动断开、认证失败和页面关闭取消恢复。恢复期间暂停输入并释放已按下键鼠。文件传输及音频开启状态不跨新会话续接。

普通桌面可使用 DXGI/WGC/GDI，帧池最多四个，有源新鲜度、采集/转换耗时和恢复统计。整屏无光标采集直接提交完整画面，省去额外的像素差异比对。画面是否活动不影响采集策略。CPU 路径按整数源行和成对的 I420 输出行分批缩放、转换，无法分批时一次处理全帧。GPU 路径按纹理槽复用 D3D11 输出视图，支持时以 NV12 交给硬编。跨显卡 CPU 桥或软件读回的实际开销持续过高时，在同轨道内尝试 CPU 早缩放。不能把 GPU 路径名称当作端到端零拷贝的证明。

H.264 优先可用的 NVENC，再到 Media Foundation 和同 codec 软件实现；初始化与动态码率控制失败可回退。AV1 当前为 libaom，VP8/VP9 为 libvpx，不能仅凭 codec 名推断硬编。自动编码按清晰/延迟目标、实际能力和持续编码/接收端解码压力选择，保留有界试探、预热和冷却。手动选项是首选，双方没有共同能力时仍协商后备。网页通过标准 `setCodecPreferences` 保留全部 profile/repair 能力，不改写 SDP。运行逻辑分别在 `codec_selection.dart`、`adaptive_video.dart` 和 `native_texture_policy.dart`，浏览器诊断格式集中在 `media-diagnostics.ts`。

普通桌面最高 60 FPS，安全桌面最高 30 FPS。自动码率使用输出像素 × 有效 FPS × 0.1 的 2–32 Mbps 上限，手动 1–16 Mbps 上限保持原值；实际发送仍受 WebRTC 拥塞控制。降级策略决定空间与时间分辨率的取舍，网络模式决定应用层压力阈值。RTT、编码耗时、解码耗时与缓冲等待分开显示，RTT 不等于输入到画面的响应时间。

上游源码与固定补丁仍保留来源校验；正常采集/编码故障回退属于当前功能。历史取证与本机测量见 [媒体分析](webdesk-auto-codecs-20261025.md)，其中候选包、旧协议和部署状态是当时记录，当前版本以本指南和发行记录为准。`electron-main/` 只用于开发测试，不属于发行客户端。

### 客户端待机资源

启动 `WebDesk.exe` 后，Win32 托盘负责单实例、打开窗口、退出和电源事件。独立编译的 `WebDeskHost.exe` 运行 Dart 信令逻辑。手动开启远程控制后，它维持同一条 Socket.IO 连接，管理设备注册和断线恢复。关闭窗口不会取消注册，停止远程控制和托盘退出仍会注销设备。电脑睡眠时无法接收连接，Windows 恢复后重新注册。

主窗口齿轮和托盘菜单共用设置对话框。开机自启动默认关闭，开启时默认收起到托盘。`native/windows/Startup.cs` 根据安装记录和当前登录用户 SID 管理一个普通交互权限的 Windows 登录任务。设置页打开时读取任务，保存后回读确认，关闭自启动时删除任务。卸载只清理来源、动作、路径和账户均匹配本安装的任务。若 Windows 提权时切换到了另一个管理员账户，客户端会提示用户，避免为错误账户创建任务。

登录启动器 `WebDeskLogin.exe` 使用 `asInvoker`，接收 `--startup-tray` 或 `--startup-window`。收起模式仅创建托盘图标，不加载 Dart、Flutter 或 WebRTC，不读取设备密码，也不注册远程控制。需要窗口时由 Windows 按主程序原有的管理员清单请求授权。主客户端接管托盘后登录启动器退出。

运行启动项测试后，可在 Windows 本机运行 `.\test-results\native-startup\test.exe --validate-only`，让系统检查两种任务定义并确认未注册测试任务。该检查使用微软文档中的 [TASK_VALIDATE_ONLY](https://learn.microsoft.com/en-us/windows/win32/taskschd/taskfolder-registertaskdefinition)。

打开界面或收到服务端认证后的 `session-start` 才需要 Flutter 工作进程。它使用原有的 `WebDesk.exe` 路径，保持桌面服务的父进程校验。进程之间通过管道交换状态与信令，不开本地监听端口。远程唤醒时窗口保持隐藏，托盘打开时才构建原有 Flutter / Skia 界面。连接启动期间缓存有限数量的信令，并等待上一会话释放资源。隐藏窗口且没有会话后等待 2 秒再退出工作进程，避免快速重开时反复加载。最小化保留任务栏窗口，不进入此模式。

测量时汇总托盘与信令两个进程的工作集、私有提交、线程数以及采样期间的累计 CPU 时间。独立 Windows 桌面服务和测试信令服务器不计入。下方回归会检查待机时没有 Flutter 和 WebRTC 引擎，使用本机临时身份与两个 WebRTC peer 验证数据通道，不访问真实桌面或模拟用户输入。

2026-12-26 同机 Windows x64 Release 测试，860×620 窗口关闭到托盘并保持本机注册。原版采用 0.6.2 的窗口和信令实现，两个版本均跳过独立桌面服务检查。

| 状态 | 工作集 | 私有提交 |
| --- | ---: | ---: |
| 0.6.2 等待连接 | 139.68 MiB | 138.90 MiB |
| 优化后等待连接，采样 35 秒 | 26.68 MiB | 11.88 MiB |
| 优化后断开并回收，采样 35 秒 | 27.15 MiB | 12.29 MiB |

这次回环测试从提交连接请求到首次收到数据通道消息约 1.9 秒。该时间包括认证、启动工作进程和本机协商，不代表跨网桌面首帧延迟。实际占用和唤醒速度会因硬件、网络及系统负载而变化。

### 键鼠输入

网页通过 `src/core/controller-input.ts` 统一处理输入，使用可靠有序的数据通道发送。鼠标左右键和中键发送成对的按下/松开事件，双击由 Windows 根据两组事件识别；浏览器的 `click`、`dblclick` 和 `contextmenu` 不额外生成点击。按钮和滚轮操作前同步位置，拖出画面时将坐标限制在视频边界。

网页先合并连续的鼠标移动，发送时只读取一次视频边界，用于坐标裁剪与归一化。Windows 客户端串行处理输入，只合并相邻的鼠标移动，不跨越按键或按钮事件。页面隐藏、失焦、退出控制或连接关闭时释放输入状态。

键盘按物理键位传输，字符由远端布局和输入法决定。网页全屏时，`Esc` 退出全屏并释放本地键盘焦点；非全屏且视频获得焦点时，`Esc` 正常传给远端。浏览器或操作系统保留的快捷键、鼠标侧键、本地输入法的组合文本和 `Ctrl+Alt+Delete` 安全注意序列不在支持范围内。中文可使用远端输入法或文本剪贴板。

## 开发环境

| 开发范围 | 环境要求 |
| --- | --- |
| 网页与服务端 | Node.js 22、npm、Git |
| Windows 客户端 | Windows x64、Visual Studio 2022 C++ 桌面开发工具、Windows SDK 10.0.26100.0、.NET Framework 编译器 |
| 安装包 | 上述环境及 Inno Setup 6.7.3 |

Flutter、flutter-webrtc 和 libwebrtc 使用依赖清单固定的版本。准备脚本将 SDK 和构建缓存放在 `.tools/`，将 flutter-webrtc 检出到被 Git 忽略的 `third_party/flutter-webrtc/`。

以下命令均从仓库根目录执行，注明工作目录的命令除外。

### 网页与服务端

```sh
npm ci
```

复制 `.env.example` 为 `.env`，在两个终端分别启动：

```sh
npm run server
npm run dev
```

浏览器访问 `http://127.0.0.1:5173`；开发服务器将 `/socket.io` 代理到 `127.0.0.1:4300`。Windows 客户端服务地址填写 `http://127.0.0.1:4300`。环境变量说明见[自部署指南](self-hosting.md#服务配置)。

`npm run preview:ui` 可启动模拟界面预览，不建立真实远程连接。

### Windows 客户端

在 Windows PowerShell 中执行：

```powershell
npm run prepare:flutter
npm run dev:host
```

准备脚本下载固定依赖、应用原生补丁并配置插件目录联接。专用 libwebrtc 使用无硬件输入的音频模块，由独立系统声音源提供音频；构建过程会校验配方与二进制哈希。首次源码编译需要较多下载、磁盘空间和时间，后续构建复用通过校验的缓存。

仅运行 Dart 分析和单元测试时，可用下列命令代替完整准备：

```powershell
.\scripts\prepare-flutter.ps1 -SkipAudioBuild
```

此选项不准备可发布的原生音频库。开发程序也不能直接复用绑定到其他客户端路径的已安装桌面服务。

## 测试与验收

### 自动检查

```sh
npm run format:check
npm test
npm run release:check
```

`npm test` 先校验上游提取代码、执行 TypeScript 检查并构建网页，再运行 Node 测试。`release:check` 检查客户端、服务端和锁文件的版本一致性。

完成依赖准备后，在 Windows PowerShell 中运行 Flutter 检查：

```powershell
$env:PUB_CACHE = Join-Path $PWD '.tools\pub-cache'
Push-Location desktop\flutter
try {
    ..\..\.tools\flutter\bin\flutter.bat analyze --no-pub
    ..\..\.tools\flutter\bin\flutter.bat test --no-pub
} finally {
    Pop-Location
}
```

原生回归测试：

| 命令 | 检查内容 |
| --- | --- |
| `.\scripts\test-flutter-task-runner.ps1` | 消息分发、并发任务、标题栏按钮与取消操作 |
| `.\scripts\test-tray.ps1` | 托盘菜单失焦关闭、重复打开、命令选择及主窗口保持隐藏 |
| `.\scripts\test-idle.ps1 -SampleSeconds 35` | 登录托盘、设置入口、托盘接管、认证唤醒、断开回收、挂起恢复消息、信令重连和重复启动 |
| `node --test tests/native-startup.test.mjs` | 真实 Windows 任务定义与 XML 往返，使用内存模拟注册和卸载，不改动系统启动项 |
| `.\scripts\test-audio.ps1` | 系统声音启停、断开清理及麦克风会话释放 |

音频测试需先完成完整原生依赖准备，并在有可用音频设备的 Windows 实机运行；测试会播放短暂测试音。自动化检查不能替代实际 Explorer 托盘面板和远程会话验收。

### 发布验收

从后台终端运行托盘菜单测试时，Windows 有时会拒绝测试窗口的前台激活请求，此时测试在显示菜单前以代码 3 退出。安装了 Windows SDK 调试工具的开发机可在当前 PowerShell 进程中临时设置 `$env:WEBDESK_TRAY_TEST_CDB = '1'`。该选项仅用 CDB 启动托盘测试程序，保留全部断言。运行 `.\scripts\test-tray.ps1 -Baseline` 可复现旧实现超时，正常版本应通过四轮菜单检查。测试完成后用 `Remove-Item Env:WEBDESK_TRAY_TEST_CDB` 取消设置。参见 [Windows 前台激活条件](https://learn.microsoft.com/en-us/windows/win32/api/winuser/nf-winuser-setforegroundwindow)。

使用两台设备验证以下流程，并记录环境、结果和异常：

- 安装、升级、卸载；开启、停止和重新连接远程会话。
- 键鼠、画质切换、双向文件传输和文本剪贴板。
- 声音开关、断开后的音频释放，以及被控端本地音量与麦克风占用。
- 最小化、关闭到托盘、恢复窗口；菜单外点击、Esc 取消、菜单打开与退出。
- UAC、锁屏、解锁和睡眠恢复；直连与 TURN 中继下的连通性。

性能结果需注明分辨率、帧率、连接路径及 CPU/GPU 占用。`scripts/test-flutter-elevated.ps1` 是专用服务联调入口，需提前准备测试程序和本地控制端，并以管理员身份运行；它会临时更改服务绑定并在结束时恢复。锁屏测试需有人在场解锁。

媒体性能验收还应固定文本滚动、窗口拖动、视频和静态桌面四类画面，分别覆盖 1080p/2K/4K、30/60 FPS、1/4/8/16 Mbps、直连/TURN，以及延迟和丢包。记录接收分辨率、实际码率、帧率、编码耗时、质量限制原因、冻结次数和输入到画面响应延迟；RTT 不能替代端到端延迟。自动化状态机测试通过不能证明这些实机指标达标。

### 可复现的虚拟双端媒体测试

`scripts/test-desktop-capture.ps1` 将真实原生转换回调与确定性的桌面帧组合，验证旧帧持有期间不被改写、padding stride、等面积宽高变换、帧池上限、释放后恢复及空帧。发行构建必须通过该检查；补丁由 `build-libwebrtc.ps1` 纳入构建配方和哈希。

本地已有相同源码版本的完整构建时，运行 `scripts/build-libwebrtc.ps1 -ReuseCheckout` 可复用已同步的依赖。脚本仍校验源码版本、补丁和产物哈希。分批缩放回归还会比较整帧参考输出及理想采样位置，覆盖行尾不足一批、非整数缩放比与奇数输入。

`test_driver/media_benchmark.dart` 是独立测试入口，不访问已安装的桌面服务。它绘制滚动文本、移动色块和输入挑战标记，以真实原生屏幕采集和编码发送到独立 Chromium 进程。接收端使用离屏渲染避免隐藏窗口的 1 Hz 节流。`tests/media-network.cjs` 重写 ICE 端口，使真实 RTP/RTCP/SCTP UDP 流量必须经过限速、延迟、丢包和有界队列；选中端口和转发计数会被验证。发送上限与网络瓶颈是两个独立参数，不使用 DevTools HTTP 限速冒充 WebRTC 限速。

准备完整依赖后，先构建测试入口，复制整个 Release 目录到独立测试目录，再复制已验证的 `.tools/webrtc-build/external-audio/libwebrtc.dll`。不要替换安装目录。设置 `WEBDESK_MEDIA_HOST` 为该目录的 `WebDesk.exe`、`WEBDESK_MEDIA_RESULTS` 为结果目录后运行：

```powershell
node scripts/run-electron.cjs scripts/test-media.cjs
node scripts/summarize-media.cjs test-results/media-benchmark/candidate.json
```

测试选项：`WEBDESK_MEDIA_VARIANT` 为结果前缀；`WEBDESK_MEDIA_CODECS` 为 `auto,VP8,H264,VP9,AV1` 中的逗号分隔列表；`WEBDESK_MEDIA_HEIGHT` 默认 1080、4320 表示允许原生高度；`WEBDESK_MEDIA_FPS` 默认 60；`WEBDESK_MEDIA_NETWORK_MBPS` 指定独立网络瓶颈（默认场景还包括发送上限 2/8 Mbps 和 2 Mbps、单程 20 ms、1% 丢包的网络）；`WEBDESK_MEDIA_RECEIVER_CODEC` 限制接收端格式用于回退验证；`WEBDESK_MEDIA_NATIVE_ORDER=1` 恢复平台协商顺序用于旧版对照。

测试会暂时置顶测试窗口，退出后关闭。出现防火墙提示时手动取消后重测，八个色块须全部通过校验。默认每场景预热 6 秒、测量约 12 秒，图案约每秒变化 30 次。持续滚动对照可设 `WEBDESK_MEDIA_FIXTURE_FPS=60`、`WEBDESK_MEDIA_WARMUP_MS=16000`、`WEBDESK_MEDIA_SAMPLE_SECONDS=15` 和 `WEBDESK_MEDIA_SAVE_FRAMES=0`，按样本中的 `unixMs` 对齐主机进程 CPU 与内存计数。结果包含实际 codec/encoder、编码与解码耗时、接收缓冲、帧率、冻结、颜色块 RMSE、输入挑战响应分布和原始 stats。颜色块误差不能替代文字或视频的全参考画质评价。

2026-10-22 在 i7-14650HX、Windows 11、3200×2000、Chromium 130 上的受控对比：固定 2 Mbps 时，修复后的 VP8/VP9/AV1 分别约 11.7/25.6/30.0 FPS，输入挑战中位响应约 241/135/139 ms；2 Mbps 网络瓶颈加单程 20 ms 与 1% 丢包时，AV1 约 30.8 FPS、249 ms。原始数据在本机 `test-results/media-current/`，早期 `baseline-059`/`fixed-capture` 因遮挡和后台节流作废，使用 `clean-*`、`native-*` 及后续最终验证结果。这是同机独立进程的媒体链路测试；不覆盖真实跨机 NAT/TURN、弱 CPU、长时间热降频、原生键鼠注入服务、UAC 和锁屏。输入挑战通过 DataChannel 改变测试图案，不冒充物理鼠标到屏幕的全链路实测。

## 构建与发布

### Windows 安装包

```powershell
.\scripts\setup-inno.ps1
npm run build:inno
```

构建会运行版本校验、原生回归、Flutter 分析和测试，使用生产入口 `lib/main.dart` 和 `lib/standby.dart` 编译，并校验依赖、管理员清单和音频库。本地验证可用 `.\scripts\build-flutter.ps1 -Installer -Candidate` 单独输出到 `flutter-release/candidates/`，保留已有安装包。常规输出位于 `flutter-release/0.6.3/`：

- `WebDesk-0.6.3-win-x64.exe`：安装包。
- `WebDesk-0.6.3-win-x64.exe.sha256`：校验文件。
- `build.json`：构建信息及对应 payload 目录。

构建命令不安装应用。`npm run build:flutter` 仅生成程序目录；`npm run preview:installer` 预览安装界面。代码签名需由发行者配置。

### 服务端包

```sh
npm run package:server
```

输出为 `server-release/webdesk-<随机后缀>.tar.gz` 及同名 `.sha256` 文件，部署步骤见[自部署指南](self-hosting.md)。

### 维护规则

- 发布版本同步修改根目录和 `deploy/runtime/` 下的 `package.json`、`package-lock.json`，以及 `desktop/flutter/pubspec.yaml`；Flutter build number 随发布增加。
- 上游生成代码通过提取脚本维护，使用 `npm run upstream:check` 校验；原生插件修改保存为 `native/flutter/` 中的补丁。托盘窗口与菜单的实现保存在 `desktop/flutter/windows/runner/`。
- 会话拥有其创建的连接、媒体、输入和工具资源；关闭流程禁止新操作，并在单项释放失败时继续清理其他资源。
- 提交依赖变更时同步锁文件、来源清单和许可证，不提交 SDK、缓存、测试产物或个人配置。

Linux CI 检查网页和协议并生成服务端包；Windows PR 检查 Flutter 和原生回归。Windows 安装包工作流在 `main` 分支匹配的文件变更或手动触发时运行。工作流上传构建产物，不自动发布 Release 或部署服务器。
