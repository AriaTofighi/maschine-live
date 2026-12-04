# 上手

从零到"敲垫子亮灯"五分钟。

[English](../../Sources/MK3Kit/MK3Kit.docc/GettingStarted.md) | **简体中文**

## 环境

- macOS 14 Sonoma 及以上(macOS 26 真机验证)
- Xcode 26(实测)/ 命令行 Swift 5.9+;Xcode 16 理论兼容,未验证
- 一台 Maschine MK3,USB 直连(不经 NI 软件;装了 NI 软件也没关系,见 [双屏](Displays.md))

## 安装

### Swift Package Manager

```swift
// Package.swift
let package = Package(
    name: "YourApp",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/chaoyi-ai/MK3Kit.git", from: "0.1.0"),
        // 或本地路径:.package(path: "../MK3Kit")
    ],
    targets: [
        .executableTarget(
            name: "YourApp",
            dependencies: [.product(name: "MK3Kit", package: "MK3Kit")]
        ),
    ]
)
```

### Xcode 工程

File → Add Package Dependencies… → 填 `https://github.com/chaoyi-ai/MK3Kit`(或 **Add Local…** 选目录)→ 把 `MK3Kit` 库加进 target。

### 直接拷贝

`MK3Kit/` 目录自包含,拷进你的仓库(或做 git submodule)即可,没有第三方依赖。

## 最小 App

```swift
import MK3Kit

final class Controller {
    let hid = MK3HIDEngine()
    let display = MK3DisplayEngine()

    init() {
        display.autoRetryInterval = 5

        hid.onConnected = { [weak self] connected in
            guard let self else { return }
            if connected {
                self.lightUp()
                // HID 就绪后稍等再占用屏幕接口更稳
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { self.display.claim() }
            } else {
                self.display.release()
            }
        }

        hid.onEvent = { [weak self] event in
            switch event {
            case .padDown(let i, _):  self?.flash(pad: i, on: true)
            case .padUp(let i):       self?.flash(pad: i, on: false)
            case .button(.play, true): print("PLAY")
            default: break
            }
        }

        display.onStatus = { [weak self] status in
            guard status == .connected else { return }
            self?.display.send(display: 0) { ctx in
                ctx.setFillColor(red: 0.1, green: 0.1, blue: 0.2, alpha: 1)
                ctx.fill(CGRect(x: 0, y: 0, width: 480, height: 272))
            }
        }

        hid.start()
    }

    private var lit = Set<Int>()
    private func flash(pad: Int, on: Bool) {
        if on { lit.insert(pad) } else { lit.remove(pad) }
        lightUp()
    }

    private func lightUp() {
        var f = MK3LEDFrame()
        for i in 0..<16 { f.setPad(i, color: lit.contains(i) ? .white : .blue, brightness: lit.contains(i) ? .flash : .dimFlash) }
        f.setWhiteButton(.play, brightness: 40)
        hid.push(frame: f)
    }
}
```

要点:

1. **持有引擎对象**到 App 生命周期结束(它们靠主 RunLoop 回调,释放后回调即停)
2. `hid.start()` 在设备已插着时会**立刻**回调 `onConnected(true)`
3. 灯是"整帧写入"模型:每次 `push` 一整机的状态,SDK 自己去重,不用你算差分
4. 屏幕接口独占,断开时记得 `release()`

## 跑 Demo

```bash
cd MK3Kit && swift run MK3KitDemo
```

打印所有事件、敲垫点灯、4D 旋转在触摸条跑光标、双屏画色相条和棋盘。
第一次跑会弹「输入监控」授权(记在你的终端 App 名下),授权后**重新运行**。

## 下一步

- 授权与启动方式的硬规矩:[权限与启动方式](Permissions.md)
- 事件语义(垫序、旋钮虚拟值、触摸条校准):[输入:垫、键、旋钮、触摸条](Input.md)
- 灯光模型与调色板:[LED 回控](LEDs.md)
- 双屏与 NI 后台冲突:[双屏](Displays.md)
