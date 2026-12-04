# 双屏

占用生命周期、NI 后台冲突、画图、性能。

[English](../../Sources/MK3Kit/MK3Kit.docc/Displays.md) | **简体中文**

## 生命周期

屏幕不走 HID,而是 USB 接口 5 的 bulk 端点,需要**独占**该接口。`MK3DisplayEngine` 的状态机:

```
off ──claim()──▶ connected ──传输失败/拔线──▶ busy ──autoRetry──▶ connected
  ▲                 │                             │
  └──── release() ──┴──────────── release() ──────┘
```

```swift
let display = MK3DisplayEngine()
display.autoRetryInterval = 5
display.onStatus = { status in
    switch status {
    case .connected:      redraw()
    case .busy(let why):  showBanner(why)          // display.lastError 有结构化错误
    case .off:            break
    }
}
```

推荐时序:`hid.onConnected(true)` 后延迟 ~0.8s 再 `claim()`(设备枚举刚完成时接口偶尔还没就绪);
`hid.onConnected(false)` 时 `release()`。

## NI 后台抢占

装了任何 NI 软件后,launchd 会在 MK3 插入时拉起 **NIHostIntegrationAgent**(有时还有 NIHardwareAgent),它独占接口 5。
此时 `claim()` 得到 `.busy("屏幕被 NI 后台占用(NIHostIntegrationAgent)")`(`.busy` 状态消息与 `MK3DisplayError` 的错误描述目前为中文;需要稳定判断时请匹配 `MK3DisplayError` 的 case),`MK3DisplayEngine.lastError` 为
`MK3DisplayError.exclusivelyOwned(owner:)`。

放行:

```bash
pkill -f NIHostIntegrationAgent; pkill -f NIHardwareAgent
```

它们不会立刻重生(重启或打开 NI 软件后会回来)。开着 `autoRetryInterval`,用户 pkill 之后几秒内自动接管。
`MK3DisplayEngine.currentExclusiveOwner()` 可以在 claim 之前先探一下谁占着。

HID 输入与 LED **不受**接口 5 占用的影响。

## 画图

每屏 480 × 272,RGB565。三种喂法:

```swift
// 1. 闭包作画:SDK 给你一块 sRGB 画布(CoreGraphics 坐标,原点左下)
display.send(display: 0) { ctx in
    ctx.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
    ctx.fill(CGRect(x: 0, y: 0, width: 480, height: 272))
    // 顶部原点换算:y_cg = 272 - y_top - height
}

// 2. 任意 CGImage,自动拉伸铺满
display.send(display: 1, image: cgImage)

// 3. 自己算好的 RGB565 字节流(必须恰好 261120 字节)
display.send(display: 1, pixels565: bytes)
```

- 画布默认**关抗锯齿**(像素风、点阵字友好);要平滑传 `antialias: true`
- 文字用 CoreText(`CTLineDraw`)直接画到 ctx 上;NSAttributedString 也行
- 想复用一块画布避免每帧分配:`MK3DisplayProtocol.makeCanvas(antialias:)` 拿一次,反复画,然后 `MK3DisplayProtocol.rgb565(from:bigEndian:)`

### 字节序

真机是大端(默认)。如果画面**红蓝互换 / 颜色怪**,传 `bigEndian: false`;换过后调一次 `MK3DisplayEngine.invalidateCache()` 强制重发。

## 性能

- 一屏整帧 261 KB;USB 2.0 高速理论 ~5 ms,实际估计 10 ms 量级(未精确测量;真机 8 fps 双屏刷新流畅)
- `MK3DisplayEngine.send(display:pixels565:)` **每屏只保留最新一帧**:你可以每帧都调,发不过来的中间帧自动丢弃,不会积压
- 内容与上次相同自动跳过,所以"状态没变就别重绘"是自然的:把画面输入建模成一个 `Equatable` 的状态结构体,状态相等直接 return
- 8 fps 对仪表盘类画面绰绰有余;动画建议 ≤ 15 fps
- 渲染(CoreGraphics + RGB565 转换)在你的调用线程同步做,重画面放到后台队列再 `send`

## 只要协议?

`MK3DisplayProtocol.fullFrameTransfer(display:pixels565:)` 给出完整 USB 传输包,自己走 libusb 也行。布局见 [硬件协议参考](Protocol.md)。
