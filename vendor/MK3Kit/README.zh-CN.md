# MK3Kit 🎛

![Swift 5.9+](https://img.shields.io/badge/Swift-5.9%2B-orange) ![macOS 14+](https://img.shields.io/badge/macOS-14%2B-blue) ![License MIT](https://img.shields.io/badge/license-MIT-green) ![Tests 32](https://img.shields.io/badge/tests-32%20passing-brightgreen)

[English](README.md) | **简体中文**

**Native Instruments Maschine MK3 的 macOS 原生直连 SDK**(Swift Package,零第三方依赖)。
不需要 NI 软件、不需要 MIDI 模式,USB 插上即可:

| 能力 | 类型 | 说明 |
|---|---|---|
| **输入** | `MK3HIDEngine` + `MK3InputParser` | 16 压力垫、60+ 按键、8 + 3 个无限旋钮、4D 编码器、触摸条;热插拔 |
| **LED 回控** | `MK3LEDFrame` | 全部按钮背光(白光 0-63 / 索引色 18 色组 × 4 亮度)、16 垫、25 段触摸条 |
| **双屏** | `MK3DisplayEngine` + `MK3DisplayProtocol` | 2 × 480×272 RGB565,`CGImage` / `CGContext` 闭包直接上屏 |
| **诊断** | `MK3InputMonitoringAccess`、`MK3DisplayEngine.runningNIAgents()` | 权限自检、NI 后台占用检测 |

协议与传输路径(输入解析、LED 写入形态、双屏传输)均在真机 + macOS 26 验证;见文末「验证状态」。协议来自社区逆向工程(MIT):
[ni-controllers-lib](https://github.com/asutherland/ni-controllers-lib)(报文布局、屏显)、
[cabl](https://github.com/shaduzlabs/cabl)(调色板)。

## 文档

中文文档位于 [`Documentation/zh-CN/`](Documentation/zh-CN/)(GitHub 直接阅读);DocC 目录 [`Sources/MK3Kit/MK3Kit.docc/`](Sources/MK3Kit/MK3Kit.docc/) 为英文,Xcode 中 **Product → Build Documentation** 生成含全部符号的可搜索参考。

| 篇 | 内容 |
|---|---|
| [上手](Documentation/zh-CN/GettingStarted.md) | 安装(SPM / Xcode / 拷贝)、最小 App、Demo |
| [权限与启动方式](Documentation/zh-CN/Permissions.md) | 输入监控 TCC、`open` 启动、重签名、沙盒 |
| [输入:垫、键、旋钮、触摸条](Documentation/zh-CN/Input.md) | 垫序、压力、按键、旋钮虚拟值与对齐、4D、触摸条校准 |
| [LED 回控](Documentation/zh-CN/LEDs.md) | 整帧模型、两种灯、18 色调色板、亮度语义、报文形态 |
| [双屏](Documentation/zh-CN/Displays.md) | 占用状态机、NI 后台抢占、画图、字节序、性能 |
| [硬件协议参考](Documentation/zh-CN/Protocol.md) | HID 报文布局、72 键编号 / LED 地址全表、屏幕传输包、IOKit 实战笔记 |
| [排障](Documentation/zh-CN/Troubleshooting.md) | 按症状查:灯不亮 / 没事件 / 旋钮怪 / 屏幕黑 / 崩溃 |
| [CHANGELOG](CHANGELOG.zh-CN.md) | 版本记录 |
| [CLAUDE.md](CLAUDE.md) | 给 AI 助手 / 贡献者的一页速通卡(英文):API 表面、不变量、线程模型、约定 |

命令行生成静态站点(可部署到 GitHub Pages):

```bash
xcodebuild docbuild -scheme MK3Kit -destination 'platform=macOS' -derivedDataPath .dd
# 产物:.dd/Build/Products/Debug/MK3Kit.doccarchive(双击用 Xcode 打开;
# 转静态站点:$(xcrun --find docc) process-archive transform-for-static-hosting .dd/Build/Products/Debug/MK3Kit.doccarchive --output-path docs --hosting-base-path MK3Kit)
```

## 接入

```swift
// Package.swift
dependencies: [
    .package(url: "https://github.com/chaoyi-ai/MK3Kit.git", from: "0.1.0"),
    // 或本地路径 .package(path: "../MK3Kit"),或拷进你的仓库 / git submodule
],
targets: [
    .target(name: "YourApp", dependencies: [.product(name: "MK3Kit", package: "MK3Kit")]),
]
```

Xcode 工程:File → Add Package Dependencies… → 填 `https://github.com/chaoyi-ai/MK3Kit`(或 Add Local… 选目录)。
最低 macOS 14;IOUSBHost 用到 `__` 前缀的 refined-for-Swift 接口,在 Xcode 26 上验证过(Xcode 16 理论兼容,未验证)。

## 60 秒上手

```swift
import MK3Kit

let hid = MK3HIDEngine()
let display = MK3DisplayEngine()
display.autoRetryInterval = 5   // 被 NI 后台抢占时每 5s 自动重占(可选)

hid.onConnected = { connected in
    print(connected ? "MK3 已连接" : "MK3 已断开")
    if connected {
        // 灯:垫 1 粉色常亮,PLAY 白光,GROUP A 绿
        var f = MK3LEDFrame()
        f.setPad(0, color: .magenta, brightness: .bright)
        f.setWhiteButton(.play, brightness: 40)
        f.setIndexedButton(.g1, color: .green, brightness: .flash)
        hid.push(frame: f)
        // 屏:HID 就绪后稍等再占用 USB 接口更稳
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { display.claim() }
    } else {
        display.release()
    }
}

hid.onEvent = { event in
    switch event {
    case .padDown(let i, let pressure): print("PAD \(i + 1) 压力 \(pressure)")
    case .button(.play, true):          print("PLAY 按下")
    case .knobAbsolute(let k, let v):   print("旋钮 \(k + 1) → \(v)")   // 0-7 屏下,8/9/10 顶部小旋钮
    case .encoder(let d):               print("4D \(d > 0 ? "顺" : "逆")时针")
    case .strip(let pos):               print("触摸条 \(pos.map(String.init) ?? "松开")")
    default: break
    }
}

display.onStatus = { status in
    guard status == .connected else { return }
    display.send(display: 0) { ctx in            // 左屏:CoreGraphics 闭包(原点左下)
        ctx.setFillColor(red: 0.1, green: 0.1, blue: 0.2, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 480, height: 272))
    }
    display.send(display: 1, image: someCGImage) // 右屏:任意 CGImage 自动缩放
}

hid.start()
```

跑一个能玩的例子(需插上设备):

```bash
cd MK3Kit && swift run MK3KitDemo
```

Demo 会打印所有事件,打垫时点亮对应的垫。如果有事件输出但灯不亮,先看下面的输入监控守则和[排障](Documentation/zh-CN/Troubleshooting.md)。

## 必读:两条真机守则

### 1. 「输入监控」权限(Input Monitoring)

没有它,**macOS 会静默丢弃所有 LED 写入(API 仍返回成功!)**,输入也可能停发。
`MK3HIDEngine.start()` 会自检并主动申请;你也可以随时看 `MK3InputMonitoringAccess.current`,
用 `MK3InputMonitoringAccess.settingsURL` 直达系统设置。

- TCC 按"责任进程"归因:**App 必须双击 / `open` 启动**;从终端直接跑二进制会把权限记到终端头上
- 用 `swift run` 跑 Demo 时,权限记在你的终端 App(Terminal / iTerm / VS Code)
- ad-hoc 重签名后 TCC 可能认旧记录:把开关关开一次

### 2. 双屏 USB 接口独占

装了 NI 软件后,**NIHostIntegrationAgent** 会在 USB 插入时被 launchd 拉起并独占接口 5,
`claim()` 会得到 `.busy("屏幕被 NI 后台占用(…)")`。放行:

```bash
pkill -f NIHostIntegrationAgent; pkill -f NIHardwareAgent
```

它们不会立刻重生(重启 / 打开 NI 软件后会回来)。`MK3DisplayEngine.currentExclusiveOwner()` 能直接读出占用者。
HID 输入与 LED **不受**此影响。

## API 速查

### 事件 `MK3Event`

| case | 含义 |
|---|---|
| `.button(MK3Button, Bool)` | 按键按下 / 抬起(含 4D 四向 + 按下 + 触摸、8 个旋钮触摸) |
| `.padDown(i, pressure)` / `.padPressure` / `.padUp(i)` | 垫 0-15(**HID 索引 0 = 左上**,逐行向右向下,与 NI 软件左下起的鼓机序相反),压力 12-bit |
| `.knobAbsolute(i, 0…127)` | 旋钮是回绕的无限编码器,解析器维护虚拟绝对值,一整圈 ≈ 全量程;已内建抖动死区 |
| `.encoder(±1)` | 4D 编码器 |
| `.strip(Int?)` | 触摸条 14-bit,动态量程校准,nil = 松开 |

### 灯 `MK3LEDFrame`

- `setPad(i, color:brightness:)` / `setStripLED(i, …)` / `setAllPads` / `setAllStrip`
- `setWhiteButton(_, brightness: 0…63)`(白光键)/ `setIndexedButton(_, color:brightness:)`(GROUP A-H、SAMPLING、4D 四向)/ `setButton` 自动判种类
- 色组 `MK3ColorGroup`:red orange lightOrange warmYellow yellow lime green mint cyan turquoise blue plum violet purple magenta fuchsia white(+ off)
- 亮度 `MK3Brightness`:dim(日光下几乎不可见)/ dimFlash / bright / flash;常亮建议 ≥ dimFlash,反馈用 flash
- `MK3HIDEngine.setKnobValue(i, v)` / `knobValues`:给旋钮虚拟值定初始位置(接管系统音量时先对齐,避免"一碰就跳")
- `report80` / `report81`:含 reportID 前缀的完整报文,给自带 HID 栈的人用 —— **缓冲区必须含前缀**(63 / 42 字节),裸载荷在 macOS 26 不生效
- `MK3HIDEngine.push(frame:)` 线程安全,与上一帧相同则跳过 USB 写入,放心每帧调用(建议 ≤ 25 fps)

### 屏 `MK3DisplayEngine`

- `claim()` / `release()`,状态 `.off / .connected / .busy(String)` 经 `onStatus` 主线程回调,`lastError` 是结构化的 `MK3DisplayError`
- `autoRetryInterval = 5`:占用失败 / 传输中断后自动重占,直到成功或 `release()`
- `send(display: 0|1, pixels565:)`,`send(display:image:)`,`send(display:) { ctx in … }`,`clear()` —— 任意线程可调,**每屏只保留最新一帧**(积压自动丢弃),内容不变自动跳过;`invalidateCache()` 强制重发
- 颜色不对(红蓝互换)→ `bigEndian: false`
- `MK3DisplayProtocol.makeCanvas()` 给你一块 480×272 sRGB 画布(默认关抗锯齿,像素风友好)

### 只想要协议、自带传输?

`MK3InputParser`(`parse(reportID:bytes:)` 兼容带 / 不带 id 前缀)、`MK3LEDFrame`、`MK3DisplayProtocol.fullFrameTransfer`
全是纯值类型,无 IOKit 依赖,可搭配 hidapi / libusb / 任何栈。

## 测试

```bash
cd MK3Kit && swift test               # 32 个测试:解析器 / LED 布局 / 屏协议 / 文档示例 / 文档一致性(不需要真机)
python3 Scripts/docs.py check         # 双语文档:结构对齐、链接、未翻译文本、生成表
```

## 验证状态

诚实起见,分开写:

| 项 | 状态 |
|---|---|
| 输入解析(垫 / 键 / 旋钮 / 4D / 触摸条量程与去抖)、LED 写入形态(id 前缀)、双屏传输(接口 5 / 端点 4 / 包格式)、NI 后台占用诊断、输入监控权限行为 | ✅ 真机验证(在 MK3RUN App 中,代码逐字迁入) |
| `push` 加锁、`stop()`/`deinit` 注销回调、屏幕每屏最新一帧合并、`autoRetryInterval` | ⚠️ 抽出后新增,仅经单测与逻辑复核,**待真机回归**(跑一遍 `swift run MK3KitDemo` 即可覆盖) |
| 沙盒 App、屏幕区域刷新、Xcode 16 | ❌ 未验证 |

## 本地化

文档为双语。英文为默认版本与事实来源:`README.md`、`CHANGELOG.md`、DocC 文章、`CLAUDE.md`、源码注释。
简体中文镜像为 `README.zh-CN.md`、`CHANGELOG.zh-CN.md` 与 `Documentation/zh-CN/`;`python3 Scripts/docs.py check` 保证两种语言结构同步。

运行时字符串目前为中文:`MK3Button.name` 的描述性名称与 `sections` 分区名、MK3Kit 日志行、`MK3DisplayError` 描述、`MK3DisplayEngine.Status.busy` 消息。需要稳定的英文键请用 `MK3Button.identifier`。

## 目录

```
MK3Kit/
  Package.swift
  README.md                 英文主页
  README.zh-CN.md           简体中文镜像(本页)
  CHANGELOG.md              版本记录(英文)
  CHANGELOG.zh-CN.md        简体中文镜像
  CLAUDE.md                 给 AI 助手 / 贡献者的速通卡
  LICENSE                   MIT
  Documentation/zh-CN/      简体中文文章
  Scripts/docs.py           表格生成 + 文档检查
  Sources/MK3Kit/
    MK3.swift               常量、输入监控权限、日志开关(MK3KIT_LOG=1)
    MK3Button.swift         按键枚举、LED 地址、分区
    MK3Event.swift          输入事件
    MK3InputParser.swift    报文解析(纯逻辑)
    MK3LEDFrame.swift       灯光帧、调色板
    MK3HIDEngine.swift      IOHIDManager 引擎(热插拔、LED 写入)
    MK3DisplayProtocol.swift 屏协议打包 + CoreGraphics 便捷
    MK3DisplayEngine.swift  IOUSBHost 屏幕传输
    MK3Kit.docc/            英文 DocC
  Sources/MK3KitDemo/       可运行示例
  Tests/MK3KitTests/        XCTest(含 DocConsistencyTests)
```

MIT(与上游一致)。
