# iPhone Use 使用手册

本手册收录控制窗口、HTTP API、MCP、指针校准、多设备配对和故障排查的详细说明。首次使用可先读项目首页（[简体中文](../README.md) / [English](../README.en.md)）；代码模块与维护约束见[架构说明](architecture.md)。

## 目录

- [工作方式](#工作方式)
- [环境要求与快速开始](#环境要求)
- [使用控制窗口](#使用控制窗口)
- [实验性原生 USB 触控](#实验性原生-usb-触控)
- [界面语言](#界面语言)
- [接入 AI Agent：MCP](#接入-ai-agentmcp)
- [HTTP API](#http-api)
- [指针校准](#指针校准)
- [多设备与配对](#多设备与配对)
- [配置、数据与录屏](#配置数据与录屏)
- [常见问题与限制](#常见问题与限制)
- [开发与验证](#开发与验证)

---

在 Mac 上查看并操作真实 iPhone，也可以通过 MCP 让 AI Agent 使用手机。

项目通过 **USB 采集屏幕**，支持 **Bluetooth LE HID 鼠标和键盘输入**，也支持[实验性原生 USB 单点触控](#实验性原生-usb-触控)。手机端无需安装应用，无需越狱；蓝牙方案不需要 Apple 开发者账号。

**本地使用直接运行 Swift 可执行文件即可，无需先打包 `.app`，无需开发者证书或手动签名。** 相机与蓝牙权限仍需按 macOS 提示授权。

## 相较于 Apple「iPhone 镜像」的优势

本项目在投屏与操控方面，主要适合不同账号的手机、多台测试设备，以及需要直接在手机上参与操作的场景。

| 核心优势 | iPhone Use | Apple「iPhone 镜像」 |
| --- | --- | --- |
| **不要求同一 Apple 账户或双重认证** | 核心投屏与控制通过 USB 信任和蓝牙配对建立连接，不要求两端使用同一 Apple 账户，也不要求开启 Apple 双重认证 | 两端必须登录同一 Apple 账户，并开启双重认证 |
| **支持多台 iPhone 连接与控制** | 同一 Mac 可为多台手机分别打开控制窗口，同时显示各自画面，也可通过 API/MCP 按设备 ID 分别截图和控制 | 一次只能与一台 Mac 和一台 iPhone 配合使用 |
| **方便手机端与 Mac 端交替操作** | 手机保持解锁，可直接查看和触摸手机，再继续通过 Mac 操作，适合现场演示和联调 | 手机保持锁定，解锁手机会停止镜像 |

本项目使用 **USB 传输画面、蓝牙传输输入**，需要数据线、USB“信任此电脑”、蓝牙配对和 AssistiveTouch；部分手机还需要指针校准。
每台手机都需完成连接与配对；通用剪贴板等 Apple 连续互通功能仍需满足其账户与设置要求。

Apple 侧的使用条件参见 [官方「iPhone 镜像」说明](https://support.apple.com/zh-cn/120421)。

## 工作方式

```text
Mac 控制窗口 ─────────────┐
                        ├── iphone-use ── Bluetooth LE HID ──→ iPhone 输入
脚本 ── HTTP API ────────┤        ↑
                        │        └──────── USB ────────────── iPhone 画面
AI Agent ── MCP ── HTTP ─┘
```

- **控制窗口**：每台手机独立窗口，显示实时画面，支持鼠标点击与拖动、键盘输入，以及 Home、搜索、粘贴、回车和音量快捷按钮。
- **HTTP API**：截图、点击、长按、滑动、移动指针、输入文字和设备管理，默认监听 `127.0.0.1:7390`。
- **MCP**：通过标准输入输出连接 Agent，将工具调用转发给本机 HTTP API。
- **指针校准**：首次发现需要相对模式且缺少配置时，通过 USB 画面自动测量并保存曲线；Safari 脚本保留作诊断工具。
- **多设备**：多个窗口可同时显示不同手机，HTTP API 和 MCP 支持指定手机；每台手机有独立的采集会话和输入队列。

## 环境要求

| 项目 | 要求 |
| --- | --- |
| Mac | macOS 14 或更高版本，支持 Bluetooth LE，并开启蓝牙 |
| Swift | Swift 6.0 或更高版本，可使用包含该工具链的 Xcode 或 Command Line Tools |
| iPhone | 保持解锁，信任此 Mac，并开启辅助触控（AssistiveTouch） |
| 连接 | 可传输数据的 USB 线；蓝牙负责控制，USB 负责画面 |
| 可选工具 | Python 3 用于网页指针诊断；`ffmpeg` 用于录屏 |

Swift 主程序使用系统框架，没有第三方 Swift 包依赖。不同 iPhone、iOS 版本和指针设置的定位效果可能不同；项目未声明覆盖所有机型的兼容性。

## 快速开始

### 1. 获取代码并启动

```sh
git clone https://github.com/YueChen-C/iPhone-use.git
cd iPhone-use
swift run -c release iphone-use
```

也可以使用仓库提供的启动脚本，默认同样采用 Release 配置：

```sh
./scripts/run.sh
```

首次启动会编译项目，随后打开控制窗口并启动 HTTP 服务。保持进程运行；在启动它的终端按 `Ctrl-C`，或关闭最后一个窗口，即可退出。

如果希望先编译再运行：

```sh
swift build -c release
.build/release/iphone-use
```

以上是三种启动方式，选择一种即可。不要同时启动多个使用相同端口的主程序。

### 2. 连接手机并授权

1. 用 USB 数据线连接 iPhone，解锁并选择“信任此电脑”。如果 Mac 提示允许配件连接，选择允许。
2. 按 macOS 提示允许**相机**和**蓝牙**访问。相机权限用于通过 AVFoundation 读取 iPhone 的 USB 画面。
3. 在 Mac 和 iPhone 上开启蓝牙，并在 iPhone 的“设置 → 辅助功能 → 触控 → 辅助触控”中开启 **AssistiveTouch**。
4. 在该页面进入“设备 → 蓝牙设备”，选择 **iPhone Use**，并按两端提示确认配对。完整路径为“设置 → 辅助功能 → 触控 → 辅助触控 → 设备 → 蓝牙设备”。iOS 也可能显示 Mac 的蓝牙名称，控制窗口的连接提示会列出该名称。
5. 等待画面与控制连接就绪。若能看到画面但无法操作，继续检查蓝牙、辅助触控和指针状态。

从终端启动时，权限可能归属于启动进程的终端应用，以系统提示显示的名称为准。拒绝过权限时，在“系统设置 → 隐私与安全性 → 相机 / 蓝牙”中检查对应应用，再重新启动。

### 3. 检查状态

在另一个终端执行：

```sh
curl -s http://127.0.0.1:7390/status
curl -s http://127.0.0.1:7390/devices
```

`/status` 包含整体蓝牙状态、`devices` 和尚未匹配的 `unmatchedHosts`。重点检查：

| 字段 | 含义 |
| --- | --- |
| `bluetoothHosts[]` | 每个已连接蓝牙 host 的明细：`host` UUID、`subscribed` 已订阅的报告通道、`session` 会话令牌、`screen` 已配对的 USB 屏幕 |
| `devices[].id` | USB 设备 ID，供 API、MCP 和校准脚本选择手机 |
| `devices[].bluetooth` | 手机已匹配到当前连接的蓝牙 host；不代表所有控制报告都已就绪 |
| `capture.identityState` | 画面身份校验状态；`partiallyVerified` 表示只有部分手机已确认，可逐台查看 `capture.screens[].permitsPointerAssociation` |
| `devices[].bluetoothState` | `connected` 已匹配；`unmatched` 该手机的已保存连接在线或有未知候选连接，尚未确认画面；`disconnected` 没有该手机的在线连接或未知候选。其他已知手机在线不影响此状态 |
| `devices[].lockState` | `suspected` 画面疑似锁屏；`paused` 超过 5 秒无新画面；`notDetected` 未识别到锁屏特征；`unknown` 尚无可靠观察。此字段不能证明手机已解锁 |
| `devices[].width` / `height` | USB 画面的原始像素尺寸 |
| `devices[].pointer.ready` | 当前是否具备坐标定位条件，不代表已验证实际落点精度 |
| `devices[].pointer.needsCalibration` | 蓝牙可以已连接，但当前缺少有效的指针校准；键盘输入仍可使用 |
| `devices[].pointer.calibration.mode` | `absolute`、`relative-calibrated` 或 `calibration-unavailable` |

排查“输入发到另一台手机”时，对比各 `bluetoothHosts[].screen` 与手机实际画面是否一致；`screen` 缺失说明该 host 尚未与任何 USB 屏幕配对。

一台已连接蓝牙、另一台仅插 USB 时，两台分别显示各自的状态。拔掉 USB 的旧手机可能继续保持蓝牙在线；已知属于旧手机的连接不会让新手机一直显示等待匹配。插拔另一台手机后，只要原手机的 USB 和蓝牙会话仍在，就保留其已确认的蓝牙关联。未变化的视频源沿用原窗口输入对象；视频源变化则重新绑定画面，蓝牙关联仍跟随原物理手机。画面身份复核期间暂缓输入，侧栏显示“蓝牙已连接，画面身份待确认”，不弹出蓝牙未匹配提示；状态接口保留 `bluetooth: true`，并以 `pointer.state: "screen-unverified"`、`pointer.ready: false` 表示输入暂停。复核完成后直接恢复；原手机 USB 断开、蓝牙重连或系统独立截图能力不可用时仍需重新验证关联。

画面身份校验直接使用 macOS 自带的设备服务，无需安装 `libimobiledevice`、`idevicescreenshot` 或 Homebrew。USB UDID 用于选定物理手机，蓝牙 UUID 不能直接换算成 USB UDID，仍需运动证据关联输入。部分系统不提供独立截图服务，此时不会将未验证画面标记为身份已确认。

仅插 USB 的手机随后连上蓝牙时，程序会为新会话自动重试尚未完成的画面校验，再关联输入，无需重新插 USB。操作另一台已经关联的手机不会中止它的匹配。

USB 拔插后若某条采集流一直没有首帧，程序会对该空流自动重启一次并重新校验画面。部分画面缺失时，其他已经独立确认的画面仍可继续关联与控制；无法确认的画面保持输入暂停。

## 使用控制窗口

默认模式下，连接多台 iPhone 后，每台手机会自动打开独立窗口，分别显示画面并接收输入。窗口标题包含设备名称与完整 USB 设备 ID，便于区分同名手机；点击要操作的窗口后即可使用鼠标、键盘与右侧快捷按钮。

鼠标在手机画面内移动、点击或拖动时，会转发为手机输入；窗口黑边和右侧按钮区域不参与坐标换算。窗口获得焦点后，可以输入 ASCII 字符和常用功能键。

右侧提供 **Home、搜索、电源、粘贴、回车、音量 +、音量 −**。“电源”位于导航分组，发送一次短按电源键，可用于锁屏；Home 可唤醒手机，解锁仍需在手机上完成。`Command+V` 和“手机端粘贴”会让手机粘贴已有剪贴板内容。要从 Mac 剪贴板跨设备同步，请配置两端的 Handoff 与通用剪贴板。

同一手机的窗口与 API 共用输入队列和指针位置状态。该窗口拖拽尚未结束时，针对该手机的 API 坐标操作返回 HTTP `409`；释放后即可继续，其他手机不受影响。鼠标离开手机画面时会取消待执行的悬停目标；窗口失焦、关闭或取消交互时会释放按钮。

每个窗口固定对应一台手机。拔掉 USB 后，窗口保留并等待原设备；重新连接同一手机后恢复画面，不会自动切换到其他设备。

识别到锁屏特征时，该手机窗口会显示“画面可能处于锁屏”，解锁后的新画面会自动清除提示。若超过 5 秒没有新画面，则显示“iPhone 画面已暂停”，提示先唤醒、解锁，或检查 USB。提示不拦截鼠标、键盘和 Home，也不触发重新配对或指针校准。

锁屏识别使用 macOS 原生 Vision，在本机每约 2 秒检查已确认身份的 USB 画面，连续两次匹配才提示；目前支持中英文常见锁屏布局。不同 iOS、语言和自定义布局可能影响识别，因此仅提供提示，不作为安全锁状态判断。USB 的 `PasswordProtected` 字段在真机锁屏时仍可能返回未锁定，不能据此判断。识别不需要安装额外工具，也不上传画面。

关闭一个窗口不会中断其他窗口或该手机的 API/MCP 访问。主程序仍在运行时，可通过菜单“窗口 → 显示所有设备”或点击 Dock 中的应用图标，重新打开已关闭的已连接设备窗口。默认模式下，**关闭最后一个窗口会退出整个程序**；如希望关闭所有窗口后继续保留后台 HTTP/MCP 服务，可在菜单 **iPhone Use → 后台静默常驻** 勾选开启（会持久保存），或通过 `--resident-quiet` / `IPHONE_USE_RUN_MODE=residentQuiet` 为单次运行启用。开启后，无窗口（或等待占位窗口已最小化）时启动与接入 iPhone 均保持静默、不自动弹窗；仅当屏幕上已打开未最小化的“等待 iPhone 连接”窗口时，接入手机才会将其替换为已连接设备窗口（原等待窗在后台时不抢占当前焦点）。

### 工作台的 USB 原文粘贴

**发送文本** 使用键盘按键和拼音候选。要保留中文、全角标点、换行和 Emoji，请在 iPhone 上点选输入框，在工作台右侧“文本输入”中填入原文，使用 USB 按钮。

**此操作会覆盖目标 iPhone 的系统剪贴板**。请先保留需要的旧内容。原文传输需要已信任的 USB 有线连接、开发者模式和提供剪贴板服务的兼容开发者镜像（DDI）。USB 触控可以关闭。

- 勾选 **复制后自动粘贴** 时，点 **USB 原文粘贴**。工作台写入并核对手机剪贴板，再用当前选择的蓝牙键盘或 USB 键盘发送一次 `⌘V`。
- 只需复制时，取消勾选，再点 **USB 复制到手机**。之后可在手机输入框中点“粘贴”。当前工作台会分别记住每台手机的选择。
- 键盘未就绪时，勾选框暂时禁用，仍可使用 **USB 复制到手机**。键盘就绪后恢复这台手机之前的选择，默认开启自动粘贴。
- 若 iOS 提示从 `dtpasteboardd` 粘贴，请在手机上确认。工作台保留草稿，请查看输入框后再决定是否发送消息。

单次传输上限为含协议开销的 16 KiB。超长文本会在写入前提示缩短。

### 从 iPhone 复制到 Mac

在 iPhone 上选中文字并点“复制”。在工作台选中这台手机，进入右侧“文本输入”，点 **USB 复制到 Mac**。提示成功后，在 Mac 目标应用按 `⌘V`。即使工作台输入框为空、蓝牙键盘未连接或 USB 触控已关闭，也可以使用。连接、开发者模式和 DDI 要求与 USB 原文粘贴相同。

按钮只在点击时读取手机剪贴板。成功后替换本机剪贴板，保留工作台草稿，内容仅供这台 Mac 使用。读取期间如果切换设备、窗口失焦或在 Mac 上复制了其他内容，操作会取消。

每次读取一个带纯文本的剪贴板项目，支持中文、换行、全角标点和 Emoji。富文本按其纯文本版本读取，转换为 UTF-8 后上限为 16 KiB。若内容为空、只有图片或包含多个项目，请在手机上重新选中一段文字并复制。

## 实验性原生 USB 触控

**当前仅为开发分支的实验功能，不是全机型兼容或发布就绪声明。** 没有保存或手动指定输入方式时，iOS 17.3 及以上设备在 USB 身份确认后默认选择 USB 触控；旧版本或无法读取版本时默认选择蓝牙。首次连接若先读到版本、后建立画面 UUID 与 USB UDID 的绑定，应用会在绑定确认后继续准备 USB，无需重新选择。等待期间手动选中的蓝牙不会被覆盖。USB 准备失败不会自动改用蓝牙，也不重放输入。

### 前提与支持范围

- 手机通过数据线连接并信任 Mac，保持解锁、亮屏、竖屏；需要可用的开发者服务及提供
  Universal HID 的 DDI。输入准备不会自动下载、挂载或更换 DDI。
- 目前实测为 iPhone 12 / iOS 26.5 / DDI 27B52。主机版本已验证两条：macOS 26 的
  CoreDevice 397.24 + MobileDevice 1827.100.17.100.1，以及 macOS 27.0 的
  CoreDevice 651.13.5 + MobileDevice 1860.2.5.100.2。应用根据设备回包选择 USB 请求格式，
  再验证断言、服务和 HID。实测时 AssistiveTouch 开启，关闭后的行为尚未验收。
- macOS 27 起，系统给 iOS 投屏设备的是不透明的「画面 UUID」，而不是 USB UDID。
  首次绑定时只连接目标手机，应用通过该手机的独立 USB 截图和当前采集帧验证身份后记住绑定。
  验证失败时 USB 保持「身份待确认」。可先用蓝牙操控，或逐台连接并完成验证。
- macOS 27（MobileDevice 1860.2.5.100.2）上的 DDI 检查与挂载/卸载均已实测：安装流程
  会自动卸载不同的镜像、挂载应用固定的 27B52，并读回校验、验证 HID；重复运行会直接
  报告已安装。系统框架版本仅用于诊断，不作为兼容性白名单；DDI 操作按运行时符号和
  设备回包检查能力，但尚未在上述实测版本之外完成真机验收。
- USB 支持单点点击、按住拖动/释放、长按、滑动和滚轮转滑动；悬停不发送触点。
  动态发现键盘 surface 后支持窗口按键、HTTP `/type`/`/key` 及 MCP 文字/命名键。
  另通过可选原生 `com.apple.coredevice.hid.indigo` 支持 Home、电源/锁屏短按和音量加减；
  缺少该服务时仅禁用这些按钮，不影响触控和键盘，不借用蓝牙。
- USB 窗口侧栏的 **搜索**、**粘贴**（仅发送 Cmd-V，不读取 Mac 剪贴板）和
  **回车**使用同一原生 USB 键盘 worker；快捷键回执只代表传输确认，需检查手机画面。
  Indigo 可用时启用 **Home、电源、音量 +/−**，HTTP 与 MCP 同名操作为 `home`、`power`、
  `volume_up`、`volume_down`，也可用于 `act`。每次仅短按，释放/PING 后等待 0.8 秒，
  不支持长按电源、组合键或保证唤醒/解锁；`press_key(home)` 仍是键盘导航 Home。
  此次离线验证不等于真机按键效果验收；回执不确定时不会自动重放。
- USB 坐标不钳制或猜测：坐标/尺寸必须为有限数字，`fraction` 必须为布尔值，
  `maxEdge` 必须可安全转为正整数，`hold` 限 0...60 秒；非法请求在发送前返回 400，
  不重启健康的 USB 会话。原有 BLE 坐标兼容语义不变。
- 按完整物理设备身份和画面尺寸绑定，不按设备列表顺序或视频源名猜手机。画面身份
  未确认、方向/尺寸/亮屏状态不符时拒绝坐标输入；持续拖动也会定期检查，并有 60 秒期限。
  电源短按可能熄屏，按键释放确认不依赖亮屏；再次坐标输入仍必须通过显示状态检查。

### 显式选择及回退

在目标手机窗口右侧选择 **USB Touch**，等待 `input.state` 为 `ready`。切换会先阻止
两条后端的新动作，取消旧队列并等待释放；未确认释放就保持失败，不绕过门禁。
若 worker 明确证明在触控会话建立前失败、父进程未发送命令且 worker 已退出，则无需等待不存在的
触点释放，可显式切回 BLE。准备成功后的释放失败或仅观察到进程退出，仍不能解除门禁。
HTTP 也可选择（端口按实际配置替换，设备参数使用 `/devices` 返回的完整 ID）：

```sh
curl -sS http://127.0.0.1:7390/devices
curl -sS -X POST http://127.0.0.1:7390/input/backend \
  -H 'Content-Type: application/json' -d '{"device":"FULL_USB_UDID","backend":"usb"}'
```

MCP 使用 `set_input_backend({"device":"FULL_USB_UDID","backend":"usb"})`；先截图检查
同一手机的当前画面，再使用已有 tap/swipe 或 OCR/act 工具。`ok`/ack 只表示发送阶段，
不是 UI 成功证明；超时、断开或 uncertain 后先重新截图，不重发旧动作。

需要回退时，显式选择 **Bluetooth** 或同一接口传 `"backend":"ble"`。仅对所选设备
生效，原蓝牙配对和校准保留；仍需蓝牙连接/就绪，未连接时会拒绝动作而非回到 USB。
关闭应用会等待 USB 释放确认及 worker 退出；未确认时菜单退出取消且输入保持关闭，
信号退出返回非零并记录错误。强制结束进程不代表触点已释放。

只做 USB 验证时可显式禁用蓝牙管理器（不是默认启动方式）：

```sh
IPHONE_USE_DISABLE_BLUETOOTH=1 IPHONE_USE_USB_DEVICE=FULL_USB_UDID .build/release/iphone-use
```

启动参数会等到目标 UDID 对应的采集会话确认后再选择 USB。这个选择只对本次运行生效。

### USB 错误与禁止重放

准备失败时，`input` 状态保留 `state`、机器可读 `reason` 以及原始 `detail`：
主机框架/ABI 不可用为 `unsupportedHost`；完整 USB 身份缺失、歧义或画面绑定变化为
`identityUnverified`；worker 断开为 `disconnected`。显示、触屏 surface、服务连接及
未知失败仍为 `failed`，分别保留 `display_unavailable`、`touchscreen_unavailable`、
`service_unavailable` 等原因。服务不可用本身不能证明需要信任、开启开发者模式或
更换 DDI；没有独立证据时不会发布这些诊断。失败原因也不是释放证明或重试许可，
仍需显式选择后端并通过原有退休/释放门禁。旧 worker 仅有文本时保留为未知失败，
不从错误文字猜测状态。

控制窗口使用同一状态显示中英文 USB 指引：画面条件不符时提示解锁、亮屏和竖屏，
身份未确认时提示核对原设备，服务失败不会直接诊断为需要更换 DDI。USB 未就绪时
使用现有连接提示卡，不显示蓝牙重连按钮；可选择“仅查看画面”，但不会开放输入。
右侧后端选择仍可操作。状态栏区分“仅鼠标已就绪”和“鼠标与键盘已就绪”，原始
错误保留在提示悬浮说明和 `/status`，不将长 XPC 描述直接铺满窗口。语言切换同步更新
指引；恢复需显式重新选择后端，不会自动挂载、重连或重放。

USB 输入错误通过 HTTP 和 MCP 保留 `backend:"usb"`、`code`、
`mayHaveExecuted`、`replayAllowed:false` 和 `uiVerified:false`：

| HTTP | `code` | 含义 |
| --- | --- | --- |
| 503 | `input_not_ready` | 当前批次尚未发送，会话未就绪或已关闭；较早批次见执行标记 |
| 409 | `input_busy` | 触点持有或释放中，当前请求未发送 |
| 409 | `stale_session` | 排队期间会话失效；多批文字的较早批次可能已发送 |
| 400 | `unsupported_capability` | 所选 USB 会话不支持该能力，不回退蓝牙 |
| 502 | `input_uncertain` | 管道写入失败或发送后 ACK 缺失/错误，可能已执行 |

`mayHaveExecuted` 属于当前请求，不取自 worker 历史。`/act` 在失败处停止，
保留 `failed_step`、`completed` 和 USB 错误字段；之前成功的输入步骤也会使整批
`mayHaveExecuted:true`，而 delay/wait_text 不算输入。`completed` 是已完成步骤数，
不是输入次数或 UI 成功证明。MCP 同样保留这些字段以及下述输入法观察错误的原因。
`keyboard_sequence` 遇到 USB 错误时，文字结果首行为可解析 JSON，保留
`failed_step`、`completed` 与投递证据，后附本地化说明。较早成功的按键/文字步骤使
整批 `mayHaveExecuted:true`；延时不算输入，缺失的投递标记仍为未知，不当成 false。
即使未发送也不自动重放；先检查当前画面和会话，再显式决定新请求。

### USB 文字输入与画面时效

USB `/type` 在原生串行队列内校验整次文字和选项，再检查带有单调接收时间的同一帧 OCR。
文字需要输入法观察时，缺帧、未来时间或超过 2 秒的画面会在清空/输入/提交前返回
HTTP 409 `input_mode_unconfirmed`；OCR 花费的时间也计入画面年龄，不以识别完成时间刷新。
`reason` 区分 `observation_unavailable`、`observation_stale` 和 `mode_unconfirmed`。
若观察到相反输入法，最多发送一次 Ctrl-Space，且只允许接收时间晚于切换 ACK 的新帧确认。
失败不会自动切换更多输入法、重复文字或改走蓝牙；先重新截图检查，再决定新的请求。

这是有界时效和键盘区域 OCR 启发式，不是系统输入法查询：USB 会额外在同一帧的
竖屏 QWERTY 键盘区域识别空格键旁的 `A` / `拼` 标记；仅字母行不证明英文模式。
候选区的额外识别仅用于需要中文候选确认的请求；ASCII 输入仍校验模式与画面时效，
但不执行不使用的候选区识别。中文候选确认、切换后新帧门禁和请求观察预算不变。
键盘存在性检查允许完整、顺序正确的一行字母被 OCR 替换误读一处；缺行、错位、
长度变化或多处误读仍拒绝。这只影响键盘区域识别，不替代精确模式标记或时效检查。
初始模式未知时同样返回 409，不执行清空、文字或提交。布局、遮挡或 OCR 不支持时需先
人工确认输入法；`/key` 仍可显式发送原始按键。汉字配合 `ensure_chinese_ime:false`
显式选择原始拼音按键，不保证中文输出。中文转拼音依赖当前候选，切换后也可能留下
未提交组合态；收到 `ok:true,uiVerified:false` 不代表目标文字已正确上屏。
默认 USB 汉字输入现在会先发拼音，等待同一会话中接收时间晚于该批 ACK 的新帧，
在受支持的竖屏全键盘候选区精确识别目标首选词，再发送原本计划的一次空格。
候选不符、缺失或画面过旧时返回 409 `input_candidate_unconfirmed`，
`textDispatched:true,mayHaveExecuted:true,replayAllowed:false`：清空和部分拼音可能已生效，
剩余文字、空格及提交不会发送。先检查组合态，不能整次重放；不自动加空格、换候选或改走蓝牙。
输入法/候选观察共用整次请求的 4 秒预算，累计等待和 OCR 时间，不按汉字段重置；
传输执行时间不计入该预算。耗尽时返回 409 `input_observation_timeout`，`textDispatched`
区分是否已发编辑批次，`mayHaveExecuted` 也覆盖只切换过输入法的情况，始终禁止重放。
这是协作式预算：同步 Vision 调用返回后才检查，不能保证四秒内强制中断。
候选在最终会话检查后还会重新验证时效；该观察仍不证明选词后输入框的最终提交状态。
`clear_before` 在未提交组合态中可能只清除当前组合，不保证全字段替换。窗口按键和 `/key`
是显式原始按键，不执行上述自动输入法观察。“手机端粘贴”发送原生 Command-V，跨设备同步
取决于系统通用剪贴板。要直接传输文本框中的内容，请使用工作台的 [USB 原文粘贴](#工作台的-usb-原文粘贴)。

### DDI 计划、审阅与恢复边界

菜单 **iPhone Use → DDI 计划与审阅（实验性）** 只提供设备只读检查、选择候选/基线目录
和各自独立来源 receipt、创建新的本地事务快照、打开已有事务、查找待恢复事务、复制离线命令。
它不会挂载或恢复镜像，不自动下载载荷，不启动额外触控会话；检查和哈希工作在应用自身
隔离进程中执行，不阻塞视频线程。报告含完整设备身份和本地路径，请勿公开上传。

创建计划需要基线精确匹配手机当前挂载的镜像签名，不只是版本名称。完整性通过不代表
Apple 来源认证、许可或生产授权。复制命令不会执行命令；挂载/恢复模板默认注释，避免
粘贴时串行执行两次变更，须审阅后仅取消所需操作的注释。先确认触点释放、干净退出所有
应用及各任务的 MCP/AX 进程，再人工核对计划哈希和来源风险，以本地 CLI 显式执行。
恢复日志/pending 门禁不得手动删除以绕过。详见 [原生 DDI 管理说明](USB_DDI_MANAGEMENT.md)。
产品原生 CLI 已在实测组合完成正常切换/恢复及一次挂载调用内中断恢复，恢复后 USB 点击已复验；
不代表断电、物理拔插或每个中断阶段均受支持。源码回滚不能恢复手机镜像或清除恢复门禁。

若 pending 门禁已经阻止应用启动，在本地终端运行 `iphone-use ddi recovery`，无需启动
GUI 或获得输入租约。它只读取固定私有目录中的记录，返回事务路径、计划哈希和字面参数，
不清除门禁、不校验事务或授予恢复权限，也不会执行返回的参数。先按路径审阅 `ddi status`，
确认干净关闭所有输入所有者后，再人工确认恢复。窗口内“查找待恢复事务”同样仅发现记录，
复制结果只包含 status 与默认注释的 restore 模板；不会给待恢复事务生成 apply 模板。

## 界面语言

主菜单 **iPhone Use → 语言 / Language** 提供 **中文** 与 **English** 两个选项，选择后立即生效（窗口标题、快捷按钮、连接指引、等待提示全部当场切换）并持久保存；未手动选择时跟随 macOS 系统语言。

语言同样作用于：

- **浏览器预览页**：`/viewer` 按当前语言生成；已打开的未锁定页面约 2 秒内自动刷新。可为单个标签页追加 `?lang=zh` 或 `?lang=en` 锁定语言。
- **MCP 工具描述与错误信息**：MCP 服务在会话启动时通过 `/config` 获取语言。切换后重启 MCP 客户端（或开启新会话）即按新语言返回；工具名与参数名保持英文，调用方式不受影响。
- **HTTP API 错误信息**：校验与设备匹配错误按当前语言返回，便于直接阅读。

## 接入 AI Agent：MCP

同一个可执行文件有两个运行模式：

| 命令 | 作用 |
| --- | --- |
| `iphone-use` | 启动控制窗口、USB 采集、蓝牙控制和 HTTP 服务 |
| `iphone-use mcp` | 启动 stdio MCP 服务，连接已经运行的 HTTP 服务 |

**先启动主程序，再让 MCP 客户端启动 `mcp` 进程。** MCP 模式不会自动启动控制窗口或连接硬件。建议先用 `swift build -c release` 生成可执行文件，再配置客户端直接使用它。

### Codex 桌面端、CLI 和 IDE

安装 Codex CLI 后，在仓库根目录执行一次：

```sh
./scripts/install-codex-mcp.sh
```

脚本会编译 Release 版本，通过 `codex mcp add` 将名为 `iphone-use` 的 **stdio MCP** 注册到本机 Codex 配置，并读回结果。重复执行会更新同名条目；可用 `--name iphone-use-dev` 注册另一份。它不改动其他 MCP 条目。

然后启动主程序并保持运行：

```sh
./scripts/run.sh
```

按上面的步骤完成 USB 信任、相机/蓝牙授权与 AssistiveTouch 配对后，重启 Codex 或打开新聊天，让客户端加载新工具。可以直接发出：

> 列出连接的 iPhone，给我截图，然后根据我的指示操作手机。

Codex 的 CLI 中也可以使用 `/mcp` 查看连接状态。此 MCP 需要运行在连接 iPhone 的 Mac 上；云端执行环境无法直接访问本机 USB 和蓝牙。

#### 用快捷指令执行任务

MCP 提供手机操作工具，Skill 提供可复用的任务入口。在仓库根目录执行一次：

```sh
./scripts/install-codex-skill.sh
```

然后在 Codex 输入框中输入 `$iphone-use`，选择该技能并附上任务，例如：

```text
$iphone-use 打开设置，进入通用 → 关于本机，读取 iOS 版本。
$iphone-use 测试指定 App，从首页进入个人中心再返回，重复 5 次，出现异常时停止并截图。
```

技能会通过 MCP 查询设备、截图、操作并检查结果。主程序退出或设备列表为空时，技能会自动调用恢复脚本：后台启动主程序，必要时重启一次并等待设备重新出现，然后继续原任务。恢复不会终止 MCP 转发进程。若 USB、信任或系统授权仍阻止连接，才会提示用户处理。首次安装后如果看不到技能，打开新聊天或重启 Codex。

也可手动执行恢复（不会点击或输入手机内容）：

```sh
python3 codex/skills/iphone-use/scripts/ensure_service.py
# 自定义端口或固定要恢复的设备
IPHONE_USE_PORT=7400 python3 codex/skills/iphone-use/scripts/ensure_service.py --device <完整设备ID>
```

恢复脚本使用现有的 `.build/release/iphone-use`（`CONFIG=debug` 可改用 Debug），输出 JSON 状态，并将主程序日志写入 `~/Library/Logs/iPhoneUse/service-<端口>.log`。恢复会等正在执行的 MCP 调用结束，跨会话的启动/重启至少间隔 60 秒；运行正常时直接复用，目标手机缺失但其他手机可用时保留主程序。MCP 自身仍是转发进程，直接调用 MCP 的其他客户端需要自行启动主程序。

#### 连接断开与多会话

遇到 `iphone-use/list_devices: Transport closed`，技能会使用独立 MCP 连接继续任务。该错误表示当前传输已断开，不一定是手机或主程序出了问题；无需因此重启其他会话的服务。也可手动验证：

```sh
python3 codex/skills/iphone-use/scripts/mcp_call.py list_devices
python3 codex/skills/iphone-use/scripts/mcp_call.py screenshot --arguments '{"device":"完整设备ID"}'
```

该入口每次调用独立启动 stdio MCP 并握手，工具参数保持一致，输出 JSON；截图保存为唯一的绝对文件路径。动作发出后断线不会自动重发，`may_have_executed: true` 时先截图核实。它绕过失效的连接，不会修复 Codex 缓存的原通道。自定义配置时传入相同的 `CONFIG`、`IPHONE_USE_PORT` 和可选 `IPHONE_USE_STATE_DIR`。

多个 Codex 聊天可连接同一个主程序：不同手机并行操作，同一手机按“动作 → 等待 → 结果截图”串行执行。设备 ID、名称和前缀先解析为完整 ID，再使用同一把跨进程锁；名称或前缀有歧义时拒绝操作。单个会话断开不会关闭其他会话的连接。

排队以单次工具调用为单位；手机的屏幕由各会话共享。两次调用之间可能被其他会话改变页面，继续操作前需重新截图。需要独立执行多个完整流程时，使用不同手机，或将同一手机的流程按顺序执行。直接 HTTP 调用和手动窗口输入不参与 MCP 锁。

Codex 使用 **`$iphone-use`** 调用技能；注册 MCP 不会自动创建 `/iphone-use` 斜杠命令。CLI 也可从 `/skills` 中选择技能。官方旧版 `/prompts:名称` 自定义提示词已弃用，不作为本项目的入口。

安装脚本在 `${CODEX_HOME:-$HOME/.codex}/skills/iphone-use` 创建指向仓库 `codex/skills/iphone-use` 的符号链接；重复安装可直接执行，有不同的同名技能时会保留并报错。移动仓库后，先移除旧符号链接再安装。卸载只需删除该符号链接，不会移除 MCP 配置。

参见 [OpenAI 官方 Skill 文档](https://developers.openai.com/codex/skills)。

#### 在 Codex 右侧显示手机画面

主程序运行后，在 Codex 桌面端的内置浏览器打开：

**[iPhone Use 实时画面](http://127.0.0.1:7390/viewer)**

也可以在聊天中说“在右侧浏览器打开 `http://127.0.0.1:7390/viewer`”。若面板被隐藏，可用 `Command+Shift+B` 切换聊天与网页并排显示。

右侧是实时预览页，点击、滑动和键盘操作继续通过 MCP 在聊天中发出。页面顶部可选择手机和暂停画面；设备名称旁显示完整 ID，断开后等待原手机重连，不会自动显示另一台手机。也可用 `/viewer?device=<完整设备ID>` 固定初始设备。

预览长边最多 1200 像素、每秒最多 5 帧，隐藏网页或暂停后停止获取画面。自定义 `IPHONE_USE_PORT` 时，将地址中的端口一并修改。原来的 `/` 和 `/status` 仍返回 JSON 状态。

参见 [OpenAI 官方内置浏览器说明](https://developers.openai.com/codex/browser)。

#### 配置与自检

Codex 使用 `~/.codex/config.toml`（或可信项目的 `.codex/config.toml`）配置 MCP；不会直接将仓库根目录的 `.mcp.json` 当作上述配置。若只使用桌面端，也可在 MCP 设置中手动添加 STDIO 服务，将命令设为 **仓库绝对路径下的 `scripts/mcp.sh`**，参数留空。等价的 TOML 示例：

```toml
[mcp_servers.iphone-use]
command = "/absolute/path/to/iPhone-use/scripts/mcp.sh"

[mcp_servers.iphone-use.env]
CONFIG = "release"
IPHONE_USE_PORT = "7390"
```

启动脚本会自行定位仓库，不依赖 Codex 的工作目录，且 stdout 只输出 MCP JSON-RPC。构建在安装阶段完成，避免首次连接时编译超时；移动仓库后请重新执行安装脚本。更新代码后重新安装即可更新构建，也可用 `--skip-build` 注册已有构建。

自定义端口时，安装与主程序使用相同的值：

```sh
IPHONE_USE_PORT=7400 ./scripts/install-codex-mcp.sh
IPHONE_USE_PORT=7400 ./scripts/run.sh
```

协议自检只需要 Python 3 标准库，不会发送手机输入：

```sh
# 不需要主程序或手机：检查握手、工具发现、通知、ping 和 stdout
python3 -B scripts/check-mcp.py

# 额外通过主程序查询设备列表；需要先启动主程序
python3 -B scripts/check-mcp.py --live

# 自定义端口，或指定另一份服务命令
IPHONE_USE_PORT=7400 python3 -B scripts/check-mcp.py --live
python3 -B scripts/check-mcp.py -- .build/release/iphone-use mcp
```

工具可见但调用失败时，先确认主程序仍在运行、两端端口一致，再检查 `/status` 和手机连接状态。没有构建时启动脚本会在 stderr 提示构建命令。卸载 Codex 配置使用 `codex mcp remove iphone-use`，不会删除项目或配对数据。

Codex 配置说明参见 [OpenAI 官方 MCP 文档](https://developers.openai.com/codex/mcp)。

### 其他 MCP 客户端

通用 MCP 配置示例，将路径替换为本机仓库的绝对路径：

```json
{
  "mcpServers": {
    "iphone-use": {
      "command": "/absolute/path/to/iPhone-use/.build/release/iphone-use",
      "args": ["mcp"]
    }
  }
}
```

Claude Code 可在仓库根目录执行：

```sh
claude mcp add iphone-use -- "$PWD/.build/release/iphone-use" mcp
```

### 工具与使用约束

| 工具 | 参数 | 用途 |
| --- | --- | --- |
| `list_devices` | 无 | 列出已连接的手机 |
| `rediscover_pointer` | `device` 或 `device_id`，单机可省略 | 蓝牙指针失准时，绕过模式缓存重测指定手机。返回匹配和校准受理结果，不自动截图 |
| `screenshot` | 无必填参数 | 获取截图 |
| `move_pointer` | `x`, `y` | 只移动指针，截图检查实际落点 |
| `adjust_pointer` | `dx`, `dy`，均为 `-32...32` 的整数 | 用相对 HID 计数微调指针，不点击 |
| `click_pointer` | 无必填参数 | 在当前指针位置点击，不重新定位 |
| `tap` | `x`, `y` | 点击 |
| `long_press` | `x`, `y`；可选 `seconds`，默认 `1` | 长按 |
| `swipe` | `points` 坐标对象数组；可选 `duration`，默认 `0.3` 秒 | 连续多点滑动 |
| `type_text` | `text` | 通过当前键盘输入 ASCII 或将汉字转换为拼音 |
| `usb_paste_text` | `text`，可选 `copy_only` | 通过 USB 覆盖并核对 iPhone 剪贴板，默认请求粘贴原文 |
| `usb_get_clipboard` | 可选 `device` | 从指定 iPhone 读取纯文本，直接返回给 MCP 客户端 |
| `press_key` | `key`；可选 `modifiers` | 发送按键或组合键 |
| `keyboard_sequence` | `steps`，每步为 `text` 或 `key` 加可选 `modifiers` | 连续执行已知键盘步骤，最后返回一张截图 |
| `home` | 无必填参数 | 返回主屏幕（USB 需 Indigo） |
| `power` | 无必填参数 | 电源/锁屏短按，效果依设备状态而定，不自动重试 |
| `volume_up` / `volume_down` | 无必填参数 | 音量加/减短按（USB 需 Indigo） |

除 `list_devices` 外，每个工具都可传 `device`，值为设备 ID 或名称；连接多台手机时必须指定，建议使用完整 ID。

MCP 截图为 JPEG，长边最多 **1200 像素**。点击、长按和滑动坐标使用该手机最近一次 MCP 截图的像素坐标。动作成功后等待约 **0.6 秒**再获取截图并返回，供 Agent 检查结果。

点击偏移时，先用 `move_pointer` 查看实际落点，必要时用 `adjust_pointer` 小幅修正，确认后再 `click_pointer`。微调单位是 HID 计数，不能按屏幕像素计算，也不会修改校准文件。三个工具分别持有设备锁，其他会话或手动操作仍可能在调用之间移动指针；页面或指针改变时应重新检查。

`keyboard_sequence` 最多 16 步，文本合计最多 256 个 US 键盘支持的 ASCII 字符。所有步骤会在操作前完成校验；执行期间持有同一手机的 MCP 锁，步骤间等待 0.15 秒，最后等待 0.6 秒并截图。中途失败会停止，已执行的输入不会回滚或自动重放。仅在当前页面已确认、无需中间检查时使用，例如 Safari 中 `{"steps":[{"key":"l","modifiers":["cmd"]},{"text":"https://www.baidu.com"},{"key":"enter"}]}`。网页仍在加载时需继续截图确认。

`swipe` 在 MCP 和 HTTP 中都使用 `points` 与 `duration`，例如：

```json
{
  "points": [
    {"x": 200, "y": 800},
    {"x": 240, "y": 500},
    {"x": 400, "y": 300}
  ],
  "duration": 0.6
}
```

至少提供两个点，每个点包含数值型 `x`、`y`，各点必须位于画面范围内。两点表示直线滑动，多点按数组顺序连接成折线；全程保持按下，经过最后一点后释放。`duration` 必须大于 `0`，表示整条路径的移动等待时长，各段按屏幕像素距离分配。按下与释放前后的固定等待、蓝牙传输和校准移动可能增加实际耗时。原来的四坐标参数和 MCP `swipe.seconds` 已移除。

`press_key` 支持 `enter`、`escape`、`backspace`、`tab`、`space`、方向键或单个字符；修饰键为 `cmd`、`shift`、`alt`、`ctrl`。例如 `space` + `cmd` 可打开 Spotlight，然后输入应用名并回车。

`type_text` 默认发送键盘按键，汉字会转换为拼音，实际文字受手机输入法和候选词影响。`use_clipboard: true` 会写入 Mac 剪贴板并发送 `⌘V`，跨设备同步依赖 Apple 通用剪贴板。应用导航、搜索和提交检查见 [iPhone Use 技能](../codex/skills/iphone-use/SKILL.md)。

### MCP 通过 USB 粘贴原文

更新并重启 iPhone Use 主程序和 MCP 客户端后，在 `tools/list` 中查找 `usb_paste_text`。它与[工作台的 USB 原文粘贴](#工作台的-usb-原文粘贴)共用传输逻辑，**会覆盖目标 iPhone 的剪贴板**。需要已信任的 USB 连接、开发者模式和带剪贴板服务的兼容 DDI。可以关闭 USB 触控。单次传输限 16 KiB，包含协议开销。

先用 `list_devices` 选定设备，确认手机输入框已聚焦。将下面的 `device` 替换为完整设备 ID，作为 `usb_paste_text` 的参数传入。默认通过当前已就绪的蓝牙或 USB 键盘发送一次 `⌘V`。

```json
{"device":"DEVICE_ID","text":"你好，世界！🙂\n第二行。"}
```

只需复制或键盘未就绪时，显式传入 `copy_only: true`。收到成功回执后，在手机输入框点“粘贴”。`observe: "none"` 可以省略结果截图。

```json
{"device":"DEVICE_ID","text":"你好，世界！🙂","copy_only":true,"observe":"none"}
```

返回内容的第一项是 JSON 回执。查看 `clipboardVerified` 确认原文字节已在手机读回，`pasteRequested` 表示是否请求了粘贴，`keyboardBackend` 表示使用的键盘。`uiVerified: false` 表示仍需查看输入框。若 iOS 弹出授权提示，请在手机上确认。工具仅负责复制或粘贴，提交消息需要单独操作。

若返回 `mayHaveExecuted: true` 或粘贴后截图失败，先检查手机再继续，避免重复粘贴。自动粘贴需要当前键盘就绪，缺少键盘时请求会在写入前失败。请单独调用此工具，`submit`、`press_enter` 等键盘参数会被拒绝。

### MCP 通过 USB 读取手机剪贴板

在手机复制文字后，调用 `usb_get_clipboard` 并传入 `{"device":"DEVICE_ID"}`。多台手机连接时先通过 `list_devices` 确认目标。结果只含 JSON 文本，直接提供给调用方。此操作无需截图或键盘，Mac 剪贴板由工作台的 **USB 复制到 Mac** 按钮写入。[支持的格式和长度](#从-iphone-复制到-mac)

```json
{"ok":true,"device":"DEVICE_ID","text":"你好，世界！🙂\n第二行。"}
```

## HTTP API

默认地址为 `http://127.0.0.1:7390`。POST 请求体使用 JSON；针对单台手机的请求可在请求体传 `device`，GET 请求使用 `?device=<id>`。

### 常用示例

```sh
# 保存原始尺寸截图；默认 JPEG，也可使用 ?format=png
curl -s http://127.0.0.1:7390/screenshot -o screen.jpg

# 点击画面中心，使用 0～1 的相对坐标
curl -s http://127.0.0.1:7390/tap \
  -H 'Content-Type: application/json' \
  -d '{"x":0.5,"y":0.5,"fraction":true}'

# 从下向上滑动
curl -s http://127.0.0.1:7390/swipe \
  -H 'Content-Type: application/json' \
  -d '{"points":[{"x":0.5,"y":0.8},{"x":0.5,"y":0.2}],"fraction":true,"duration":0.4}'

# 输入文字 / 打开 Spotlight / 返回主屏幕
curl -s http://127.0.0.1:7390/type \
  -H 'Content-Type: application/json' -d '{"text":"hello"}'
curl -s http://127.0.0.1:7390/key \
  -H 'Content-Type: application/json' -d '{"key":"space","modifiers":["cmd"]}'
curl -s -X POST http://127.0.0.1:7390/home
```

### 接口与坐标

| 方法 | 路径 | 参数 / 行为 |
| --- | --- | --- |
| GET | `/status`，或 `/` | 蓝牙、设备与指针状态 |
| GET | `/devices` | 设备列表 |
| GET | `/config` | 当前界面语言（`language`: `zh` 或 `en`） |
| GET | `/viewer` | 浏览器只读预览页；可选 `lang=zh`/`en` 锁定语言、`device=<id>` 指定手机 |
| GET | `/screenshot` | 可选 `format=png`、`maxEdge`、`maxWidth`、`device` |
| POST | `/tap` | `x`, `y`；可选 `hold`，按住秒数，默认 `0.08`；长按也使用此接口 |
| POST | `/swipe` | `points: [{"x":数值,"y":数值}, ...]`，至少两个点；可选 `duration`，默认 `0.3` 秒 |
| POST | `/move` | `x`, `y`，仅移动指针 |
| POST | `/nudge` | `dx`, `dy`，原始 HID 相对位移；可选 `click`，默认 `false` |
| POST | `/type` | `text`，键盘输入 ASCII 或汉字拼音 |
| POST | `/usb_paste_text` | JSON 请求体传 `text`、可选布尔值 `copy_only`（默认 `false`）和完整 `device` ID。单机可省略 ID。返回[原文传输回执](#mcp-通过-usb-粘贴原文) |
| POST | `/usb_get_clipboard` | JSON 请求体传完整 `device` ID，单机可传 `{}`。返回[手机剪贴板文本](#mcp-通过-usb-读取手机剪贴板)，响应标记为 `no-store` |
| POST | `/key` | `key`；可选 `modifiers` 数组 |
| POST | `/home` | 返回主屏幕 |
| POST | `/power` | 短按电源键约 80 毫秒后释放；USB 使用 Indigo，BLE 使用 Consumer；作用由 iOS 当前状态决定 |
| POST | `/volume_up` / `/volume_down` | 短按音量加/减；USB 使用 Indigo，BLE 使用 Consumer |
| POST | `/match` | `force:true` 重新匹配连接；`rediscover:true` 仅重测指定手机的指针模式，多机必须传完整 `device` ID。兼容字段 `probe:true` 不强制重测已有匹配 |
| POST | `/pair` | `device`, `host`，手动指定对应关系 |
| POST | `/calibration/auto` | 重试缺少配置的手机。省略 `device` 时检查所有连接设备。`verifyOnly:true` 只测量验证，不保存。响应的 `calibrationStart` 按设备报告 `started`、`already_absolute`、`reused` 或带原因的 `not_started`，运行进度见 `/status` |
| POST | `/calibration/reload` | 热加载指定手机的配置 |

`POST /match` 返回的 `matching.reason` 随应用语言变化，供用户阅读。脚本和 Agent 用 `matching.phase` 判断匹配结果，按需读取 `matching.probeStage` 定位探针阶段。

`/tap`、`/move`、`/swipe` 支持以下坐标方式，原点均为画面左上角：

- 默认使用原始屏幕像素坐标。
- 若基于缩放图片选点，传入该图片的 `width`、`height`；也可传入截图时相同的 `maxEdge`。使用 `maxWidth` 缩放时，请传回图片的宽高。
- 使用 `"fraction": true` 时，坐标为 `0`～`1` 的相对位置，无需传图片尺寸。

`swipe.points` 中的所有点共用请求顶层的坐标设置，点内只填写 `x`、`y`。使用 MCP 时直接传截图像素；使用 HTTP 的缩放截图时，需要传入对应尺寸或 `maxEdge`。

截图响应头包含 `X-Device`、`X-Screen-Width`、`X-Screen-Height`、`X-Image-Width` 和 `X-Image-Height`，用于区分原始画面与返回图片的尺寸。

HTTP 动作成功时返回 `{"ok":true,"device":"..."}`，**不会自动附带截图**。`/nudge` 的数值不是屏幕像素，它会使已有指针位置估计失效，主要供校准使用。

BLE `/power` 已在一台真机验证可锁屏并使 USB 画面停留在最后一帧；随后 `/home` 可以唤醒并显示锁屏界面。它不是保证锁定的幂等指令，返回 `ok` 只表示完成发送，不能证明手机已锁定，结果不确定时应先检查画面，勿自动重发。Home 不等于解锁，仍需按手机要求完成解锁。电源键不修改蓝牙配对或指针校准；桌面窗口导航区的“电源”按钮发送相同的短按指令。

```sh
# 向指定手机短按电源键
curl -s -X POST http://127.0.0.1:7390/power \
  -H 'Content-Type: application/json' -d '{"device":"<完整设备ID>"}'
# 唤醒／Home
curl -s -X POST http://127.0.0.1:7390/home \
  -H 'Content-Type: application/json' -d '{"device":"<完整设备ID>"}'
```

## 指针校准

工作台的 **输入后端 → 蓝牙 → 重新校验** 对所有 iOS 版本开放，只校验当前设备。保持手机解锁、打开辅助触控并让画面静止；校验只移动指针，不发送点击。程序先检查绝对指针能否准确落点：验证通过则记住绝对模式，旧相对曲线只作备用；否则尝试测量相对位移，验证通过才保存新曲线。校验失败不会覆盖原配置。USB Touch 直接使用触摸坐标，不需要此校验。

如果提示「蓝牙连接尚未匹配」，可点「重新匹配蓝牙」只确认连接与当前画面的对应关系，也可以直接点「重新校验」，先匹配再校验指针。不需要断开或取消配对；无法可靠确定当前设备对应哪条蓝牙连接时不会发送输入。

自动模式按物理 iPhone 的 USB UDID 记住最近一次验证成功的模式，不按机型或 iOS 大版本猜测能力。新蓝牙会话仍需用短轨迹确认连接对应哪块画面；看到指针移动不一定是在校准。

- 已验证绝对模式：即使 iOS 版本或构建号变化，也继续使用绝对模式，不重新校准，不自动切回相对模式。新蓝牙会话只做绝对轨迹匹配，保留的旧相对曲线不会覆盖这个选择。
- 相对模式且有同一手机、同分辨率的有效曲线：只做相对轨迹匹配，不测绝对落点，不重复测量 32 档位移。旧版只有有效曲线时也按相对模式处理。
- 首次使用或没有可用记录：按实际订阅和落点判断。需要相对模式而没有可用曲线时，程序通过 USB 画面测量位移并验证后保存。已知模式的报告尚未就绪时等待订阅；若设置变了或长期无法匹配，可用「重新校验」绕过缓存。
- 原来使用相对模式的设备：检测到 iOS 版本变化，或新旧构建号均可读且不同，才重新检查是否支持绝对模式。通过后记住绝对模式；若仍需相对模式，先复验原曲线，通过就复用，复验前暂停精确坐标输入。暂时读不到版本不视为升级，也不清除已知版本。没有历史版本时，以首次读到的版本为基准。

`GET /status` 中的 `pointer.iosVersionPending: true` 表示正在检查当前设备的系统版本。此时暂停使用旧相对曲线，坐标请求不会排队重放，`POST /calibration/auto` 对该曲线返回 `not_started`。检查结束后，版本相同可直接复用；系统有变化则先复验；读取失败不视为升级。已证明的绝对定位不需要等待相对曲线复验。

在 `GET /status` 中查看 `pointer.calibration.mode`、`pointer.calibration.requiresSystemVerification` 和可用时的 `pointer.iosVersion`、`pointer.iosBuild`。正常命中缓存时，`POST /calibration/auto` 返回 `already_absolute` 或 `reused`，不启动测量任务。若当前模式对应的指针报告尚未订阅，即使键盘仍在线，也会返回 `not_started` 和订阅提示。恢复订阅后再试，发送坐标操作前检查 `pointer.ready`。

**缓存显示绝对模式，但实际落点已偏移时**，可用 `POST /match` 传 `rediscover:true`，或调用 MCP `rediscover_pointer({"device":"<完整设备ID>"})`。单机可省略设备 ID。先确认 `GET /devices` 返回 `supportsPointerRediscovery:true`，否则请更新并重启主程序，旧版可能忽略参数。此操作会移动指针，不要在启动、重连或轮询中自动调用。

两种报告都已订阅时，先检查绝对落点；命中就结束，不再测相对指针。绝对轨迹未命中且相对轨迹匹配时，先复验同尺寸旧曲线，缺少可用曲线或确认失准才完整测量。运动匹配成功（`matching.probeStage: "motion_verified"`）不代表校准已完成：`calibrationStart[].state` 为 `already_absolute` 表示本次已验证绝对定位，`started` 表示相对任务已受理，`not_started` 时请检查 `reason`。任务启动后用 `GET /status` 查看目标手机的 `pointer.automaticCalibration`，确认完成且 `pointer.ready` 为 `true` 再执行坐标操作。

自动测量状态可在 `/status` 的 `pointer.automaticCalibration` 查看。窗口鼠标、键盘或 API 的实际输入会中止后台探测或测量，优先处理用户操作；尚无有效曲线时，精确坐标操作仍会提示尚未就绪。背景动画、指针隐藏或变形、屏幕边缘裁切等可能使测量失败；失败不会保存新配置，也不会在同一会话中无限重测。保持画面静止后，可统一重试：`curl -s -X POST http://127.0.0.1:7390/calibration/auto -d '{}'`。只有复验确认原曲线不匹配且新曲线通过验证，或补充验证了对角模型时，才自动更新已有曲线。

若蓝牙坐标接口返回 `physical_identity_unresolved`，解锁 iPhone、确认已信任此 Mac，然后只连接这一台手机。如果采集 ID 是 UUID 且已有历史绑定，工作台「重新校验」会显示「正在复验 USB 身份…」，随后按需显示蓝牙匹配和指针校验状态。身份复验可能需要几秒。

`POST /calibration/auto` 立即返回校准受理结果。物理身份未确认时，先发一次 `POST /match`（请求体 `{}`），再轮询 `GET /status`。`/match` 的响应可能早于身份复验完成。等目标设备的 `capture.screens[].profileIdentityResolved` 为 `true`，且设备已匹配蓝牙，再调用 `POST /calibration/auto`，传入 `{"device":"<完整设备ID>"}`。等待超时后，检查 USB 信任状态和画面是否可用。

如果先匹配到相对指针、后确认 USB 身份，在画面关联、蓝牙连接、输入路由和尺寸均未变化时，程序会直接复用该手机的有效曲线，或在缺少曲线时进入相对测量。没有校准文件不代表绝对定位已经通过验证。

网页脚本可用于额外诊断、验证候选模板或重新测量已有曲线。运行 `python3 scripts/calibrate-pointer.py --auto --device '<完整设备ID>'`，只有检查不通过才重新测量。脚本要求采集 ID 本身是 USB UDID。采集 ID 为 UUID 时，可在工作台用「重新校验」。公共换算公式和稳定模板见[跨设备指针模型](pointer-model.md)。

1. 保持主程序运行，确认 USB 画面可用且手机已匹配蓝牙连接。
2. 让 iPhone 能通过局域网访问 Mac，通常将两者连接到同一 Wi-Fi。
3. 在仓库根目录运行以下脚本，仅依赖 Python 标准库：

   ```sh
   python3 scripts/calibrate-pointer.py
   ```

4. 在 iPhone 的 **Safari** 打开终端打印的完整网址。保持手机竖屏、关闭页面缩放，并开启辅助触控。
5. 等待终端提示保存成功；测量期间不要移动 Mac 鼠标或操作手机。脚本只发送移动，不执行点击。
6. 脚本热加载并验证新配置，无需重启蓝牙；再次查看 `/status`。验证失败会恢复原配置。

成功加载时，`pointer.calibration.mode` 为 `relative-calibrated`，`loaded`、`screenMatches` 与 `pointer.ready` 应为 `true`。

多设备、指定网络地址或自定义 API 端口时：

```sh
python3 scripts/calibrate-pointer.py \
  --device '<完整设备ID>' \
  --address '<Mac的局域网IP>' \
  --api http://127.0.0.1:7400
```

`--device` 必须是 `/devices` 返回的完整 ID。脚本默认连接 API 端口 `7390`，**不读取 `IPHONE_USE_PORT`**，自定义端口需使用 `--api`。临时校准网页默认使用端口 `7391`，可通过 `--listen-port` 修改；测量结束或失败后关闭网页服务。

相对定位是近似估计，可能积累误差。首次定位、重连或原始位移使估计失效后，会先归到左上角恢复原点。改变跟踪速度、指针设置或显示缩放后，应重新校准。已要求校准的设备若文件无效或画面尺寸不匹配，坐标操作会报错。

## 多设备与配对

每台手机都需要 USB 连接、蓝牙配对并开启辅助触控。USB 换机不会自动连接新手机的蓝牙，也不会断开旧手机的蓝牙。某台手机缺少独立截图服务时，会继续确认其他手机；无法完整确认时只开放已验证手机的输入。建立新的屏幕与蓝牙关联时，通过移动指针并比较画面变化确认对应设备，包括只有一台手机的场景。绝对坐标探测失败后会尝试不依赖校准曲线的相对移动；通过后记录该手机需要相对校准。结果保存到本机，已有的有效关联可以继续复用。同一组 USB 捕获和蓝牙会话最多安排一次延迟探测重试，用户输入会取消当前探测和待执行重试；再次尝试需重新连接或显式调用匹配。

更换手机或 USB 设备后，系统可能保留旧的蓝牙 host。程序会在单个 USB 屏幕场景下检查已保存且有效的校准身份：如果当前屏幕与旧 host 的校准身份明确不一致，并且检测到新的未匹配 host，程序会分别探测旧、新 host；对于旧版本留下的、没有校准身份的当前映射，程序会先探测未匹配 host，只有唯一 host 命中后才检查当前映射。新 host 必须唯一命中，其他候选必须明确未命中，当前 host 也不能同时命中，才自动更新配对。证据不足时保留原映射；完全未配对的新 USB 屏幕仍可独立探测，避免被已断开手机的历史记录阻塞。不会删除或迁移不匹配的校准文件；可使用下面的 `/match` 或 `/pair` 手动处理。

控制窗口按手机分别打开；通过 API/MCP 操作时，先用 `list_devices` 或 `/devices` 获取 ID，再为操作指定 `device`。窗口标题中的完整 ID 与接口返回的设备 ID 一致。

需要重新匹配时：

```sh
# 重新检查当前屏幕；任何新增关联仍必须通过指针运动证明
curl -s http://127.0.0.1:7390/match \
  -H 'Content-Type: application/json' -d '{"force":true}'

# 仅在指针失准时：忽略指定手机的模式缓存，重测指针（单机可省略 device）
curl -s http://127.0.0.1:7390/match \
  -H 'Content-Type: application/json' \
  -d '{"rediscover":true,"device":"<完整设备ID>"}'

# 手动关联：host 取自 /status 的 unmatchedHosts
curl -s http://127.0.0.1:7390/pair \
  -H 'Content-Type: application/json' \
  -d '{"device":"<完整设备ID>","host":"<蓝牙host UUID>"}'
```

`force:true` 会重新尝试匹配当前屏幕，不清空历史数据；没有找到新匹配的屏幕会保留原映射。与普通重连不同，强制匹配时若只订阅了一个指针通道，可以用该通道重新验证运动轨迹。两个通道均可用时仍优先使用已记录的模式。**只有 `rediscover:true` 明确绕过模式缓存**，即使同时传入 `force:true` 也只重测目标手机。旧客户端传入的 `probe` 字段仍会被接受，但它本身不会强制对健康且已验证的关联重复运动探测。响应中的 `matching.phase` 与 `matching.reason` 会说明当前阻塞阶段；`matched` 只列出本次提交的关联，包括显式重测后重新确认的关联。

## 配置、数据与录屏

| 配置 | 默认值 | 用途 |
| --- | --- | --- |
| `IPHONE_USE_PORT` | `7390` | 主程序、MCP 和录屏脚本使用的 HTTP 端口 |
| `IPHONE_USE_TRACE_POINTER` | 未开启 | 设为 `1` 输出指针调试日志 |
| `CONFIG` | `release` | 启动、打包与 Codex MCP 安装脚本的构建配置；MCP 启动脚本选择对应构建 |
| `IPHONE_USE_STATE_DIR` | `~/Library/Logs/iPhoneUse` | MCP 跨进程锁及恢复脚本日志/状态目录；自定义时填写绝对路径，连接同一服务的客户端应使用相同目录 |

例如 `IPHONE_USE_PORT=7400 ./scripts/run.sh`。使用自定义端口时，MCP 进程也必须获得相同环境变量；可在 MCP 配置的 `iphone-use` 对象中添加 `"env": {"IPHONE_USE_PORT": "7400"}`。

持久化数据位于 `~/Library/Application Support/iPhoneUse/`：

- `pairings.json`：USB 设备与蓝牙 host 的映射。
- `pointer-calibration/<host>.json`：绑定 USB 设备身份与分辨率的校准文件。同一手机重新配对后可复用匹配的校准，不按机型共享。
- `pointer-calibration/modes/<USB ID 的 UTF-8 十六进制>.json`：每台手机的指针模式及可用的 iOS 版本、构建号，不替代蓝牙连接归属验证。
- `pointer-calibration/by-screen/<USB ID 的 UTF-8 十六进制>.json`：最近成功测量的稳定模板；优先于旧蓝牙身份下的历史曲线，重新配对后按 USB 身份复用。

录屏需要安装 `ffmpeg`，并保持主程序运行：

```sh
brew install ffmpeg
./scripts/record.sh demo.mp4
# 可选参数：输出文件、采样帧率、设备 ID
./scripts/record.sh demo.mp4 8 '<完整设备ID>'
```

按 `Ctrl-C` 结束采集后生成 MP4。脚本默认以约 8 FPS 请求最大宽度为 590 像素的截图，按实际收到的帧率生成视频，不录制音频。

## 可选：打包为 macOS 应用

直接运行可执行文件已经包含完整的控制窗口、HTTP 和蓝牙功能。需要 `.app` 目录结构及独立的应用标识、权限用途说明，或希望通过 Finder 启动时，再执行：

```sh
./scripts/build-app.sh
open build/iPhoneUse.app
```

该脚本会复制可执行文件与 `Resources/Info.plist`，然后执行代码签名。默认尝试使用本机的 Apple Development 或 Developer ID Application 身份；没有可用身份或签名失败时退回临时签名（ad hoc）。可以通过 `CODESIGN_IDENTITY` 指定签名身份。脚本不执行公证。

因此，**“无需额外签名”不等于“二进制一定没有签名”**：Apple Silicon 上的 Swift 工具链通常会为可执行文件自动生成链接器临时签名。日常本地运行无需手动执行 `codesign`，也无需购买开发者账号。`.app` 打包不是使用前置步骤。

## 常见问题与限制

| 现象 | 检查方式 |
| --- | --- |
| 没有手机画面 | 确认数据线可传输数据、手机已解锁并信任 Mac、Mac 已允许配件连接和相机访问 |
| 有画面但不能操作 | 检查蓝牙配对、两端确认提示、辅助触控，以及 `/status` 的指针状态 |
| 找不到 “iPhone Use” | 在 iPhone“辅助触控 → 设备 → 蓝牙设备”中查看 Mac 名称，并对照窗口提示；必要时打开 Mac 蓝牙设置检查连接 |
| 蓝牙刚连接就断开 | 先按下文保存诊断，再重启主程序并从 iPhone 重连；区分系统配对拒绝与已连接后的链路超时 |
| API 返回 `409` | 查看错误：结束窗口拖拽；若调用校准热加载接口，需等待当前自动测量结束 |
| API 返回 `503` | 查看响应错误：可能尚无画面，或鼠标订阅、校准尚未就绪 |
| MCP 提示主程序未运行 | 先启动不带 `mcp` 参数的主程序，确认 `/status` 可访问，并检查两端端口配置 |
| 校准网页打不开 | 检查 iPhone 到 Mac 的局域网连通性、`--address` 和网页端口，注意防火墙是否允许访问 |
| 校准后点击仍偏移 | 保持校准时的方向、跟踪速度和显示设置；相对定位不能保证逐像素精度 |

### 蓝牙连接后立即断开

复发时，先在主程序仍运行的情况下保存诊断，再尝试重连：

```sh
# 最近 10 分钟的系统配对/连接事件，以及当前程序和设备状态
./scripts/diagnose-bluetooth.sh > /tmp/iphone-use-bluetooth.txt 2>&1

# 可指定 1–60 分钟；自定义 HTTP 端口时与主程序保持一致
IPHONE_USE_PORT=7390 ./scripts/diagnose-bluetooth.sh 20 > /tmp/iphone-use-bluetooth.txt 2>&1
```

脚本只读取状态，不会重启服务、修改配对或发送手机输入。主程序不可访问时仍继续采集系统日志，并以非零退出码表示采集不完整。系统日志可能包含其他蓝牙设备，分析时需按时间、host UUID 和蓝牙地址关联。保留启动终端中的服务发布、`subscribe` / `unsubscribe` 日志，也有助于判断断开发生在哪一层。

同样的“秒断”可能对应不同阶段，不能只看 iPhone 蓝牙列表短暂显示“已连接”：

| 日志或状态 | 能确认的情况 |
| --- | --- |
| `Denying pairing request … no one to handle the request`，随后 `Pairing failed … 4815` | Mac 系统拒绝了新的配对请求，日志指明没有可处理该请求的配对处理程序 |
| `Encryption is now enabled`，随后 `Connection timed out to device` | 链路已经加密，之后发生连接超时；需结合断开前的连接事件分析 |
| `Controller reported a duplicate connection` / `Disconnecting duplicate` | 控制器报告同一设备的重复连接，系统拒绝了重复链路；不能仅凭此判断是哪一端先失去同步 |
| `/status` 显示 `advertising as iPhone Use` | 仅表示应用的广播状态，不能证明配对成功 |
| `bluetooth: true` 且 `pointer.ready: true` | 已匹配控制连接且具备指针定位条件；加密状态仍以系统日志为准，实际操控还需在窗口验证 |

保存证据后，可退出并重新启动主程序，等启动终端显示 `advertising as iPhone Use`，再从 iPhone“设置 → 辅助功能 → 触控 → 辅助触控 → 设备 → 蓝牙设备”点按连接。重启会中断所有设备的控制窗口和 HTTP/MCP 服务。本机曾通过该操作恢复，但重启后的首次连接仍可能失败，后续重连才恢复；这属于恢复办法，不能据此认为原因已经消除。打开 Mac 蓝牙设置可以检查配对提示，但不保证解决系统拒绝配对的问题。

若仍复发，需同时保留失败和成功重连的日志，区分新配对、已有绑定恢复加密、HID 订阅以及后续链路断开。仅凭连接超时或错误编号不足以认定密钥损坏或 GATT 缓存失效；删除配对也不是默认处理步骤。

### 其他使用边界

- 手机需要保持解锁；长时间操作时请自行调整自动锁定设置。
- 键盘输入受美式按键映射和手机输入法影响。需要保留全角标点、Emoji 或换行时，可使用工作台的 [USB 原文粘贴](#工作台的-usb-原文粘贴)。
- iOS 没有通用 Back 键，请使用应用内返回按钮，或在支持的页面执行从左缘向右的返回手势。
- 当前使用与校准流程以竖屏为主，未保证横屏和动态旋转行为。
- HTTP API 只监听本机回环地址，没有提供认证或远程访问配置。

## 开发与验证

业务代码位于 `Sources/iPhoneUse/`，按 App、UI、Devices、Capture、Bluetooth、Input、API 和 MCP 分目录。Swift 测试按对应职责组织在 `Tests/iPhoneUseTests/`，校准脚本测试位于 `Tests/PythonTests/`。

模块边界、队列归属和维护约束见 [架构说明](architecture.md)。Swift 格式由 [.swift-format](../.swift-format) 统一配置：4 空格缩进、120 字符目标行宽。

```sh
# 格式化与检查
swift format format --in-place --recursive Package.swift Sources Tests/iPhoneUseTests
swift format lint --strict --recursive Package.swift Sources Tests/iPhoneUseTests

# 测试与 Release 构建
swift test
swift build -c release
python3 -B -m unittest discover -s Tests/PythonTests -p 'test_*.py'
python3 -B scripts/check-mcp.py
```

自动化测试覆盖输入、连接状态、校准、设备匹配、HTTP/MCP 协议与窗口输入模型。Python 的 MCP 集成测试默认使用 Debug 可执行文件，也可设置 `IPHONE_USE_TEST_CONFIG=release`；通过真实 stdio 进程与模拟 HTTP 服务验证工具转发、错误、截图和多会话排队，不操作手机。涉及硬件行为的修改仍需在真机上验证配对、USB 重连、实际落点和窗口交互。

## 许可
采用 [MIT License](../LICENSE)。
