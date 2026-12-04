# LED 回控

整帧写入模型、调色板、亮度语义、给自带传输栈的注意事项。

[English](../../Sources/MK3Kit/MK3Kit.docc/LEDs.md) | **简体中文**

## 模型:整帧写入

`MK3LEDFrame` 描述**整机**灯光状态(62 字节按钮 + 25 字节触摸条 + 16 字节垫)。你每次构造完整的一帧交给
`MK3HIDEngine.push(frame:)`,SDK 与上一帧比较,相同就不碰 USB。所以:

- 不用算差分,每次从 `MK3LEDFrame()` 全新构造即可
- 可以放在定时器里每帧调用(建议 ≤ 25 fps;真机 40ms 一帧很顺)
- `push` 线程安全;设备未连接时静默忽略,连接后你的下一帧会完整写入

```swift
func compose() -> MK3LEDFrame {
    var f = MK3LEDFrame()
    for i in 0..<16 { f.setPad(i, color: palette[i % 8], brightness: held.contains(i) ? .flash : .dimFlash) }
    f.setAllStrip(color: .cyan, brightness: .dim)
    f.setStripLED(cursor, color: .white, brightness: .flash)
    f.setIndexedButton(.g1, color: .green, brightness: .bright)
    f.setWhiteButton(.play, brightness: playing ? 63 : 8)
    return f
}
```

熄灭全部:`hid.push(frame: .off)`。断开连接不会自动熄灯(设备保持最后状态),退出前想灭灯自己 push 一帧 `.off`。

## 两种灯

| 种类 | 位置 | 值 | API |
|---|---|---|---|
| **白光单色** | 大部分功能键、屏幕键 1-8、走带键 | 亮度 0-63 | `MK3LEDFrame.setWhiteButton(_:brightness:)` |
| **RGB 索引色** | 16 垫、25 段触摸条、GROUP A-H、SAMPLING、4D 四向 | 色组 0-17 × 亮度 0-3 | `MK3LEDFrame.setPad(_:color:brightness:)` 等 |

`MK3Button.ledKind` 告诉你某个键是哪种(或没灯);`MK3LEDFrame.setButton(_:color:brightness:)` 自动按种类处理。
对错误种类调用会被忽略,不会写错地址。

## 调色板

索引色字节 = **色组 × 4 + 亮度**。18 个色组(`MK3ColorGroup`,命名沿用 cabl;"观感"列是肉眼近似描述,相邻色组差别不大):

| 值 | 色组 | 观感 | 值 | 色组 | 观感 |
|---|---|---|---|---|---|
| 0 | `off` | 灭 | 9 | `cyan` | 青 |
| 1 | `red` | 红 | 10 | `turquoise` | 天蓝 |
| 2 | `orange` | 橙红 | 11 | `blue` | 蓝 |
| 3 | `lightOrange` | 橙 | 12 | `plum` | 紫罗兰 |
| 4 | `warmYellow` | 黄 | 13 | `violet` | 紫 |
| 5 | `yellow` | 黄绿 | 14 | `purple` | 品红 |
| 6 | `lime` | 青柠 | 15 | `magenta` | 粉 |
| 7 | `green` | 绿 | 16 | `fuchsia` | 暖红 |
| 8 | `mint` | 薄荷 | 17 | `white` | 白 |

亮度 `MK3Brightness`(NI 官方语义):

| 值 | 名 | 用途 |
|---|---|---|
| 0 | `dim` | 日光下几乎不可见,只作氛围 |
| 1 | `dimFlash` | 常亮下限 |
| 2 | `bright` | 常亮 |
| 3 | `flash` | 触发反馈(泛白) |

> [!TIP]
> 常亮请至少用 `dimFlash`;`dim` 在室内白天基本看不出颜色。

Int 版本 API(`colorGroup: Int, brightness: Int`)同样可用,越界自动钳位。

## 时序与动画

- 灯光动画就是"定时器 + 每帧重新 compose":帧内容不变时 SDK 跳过写入,所以把动画相位做步进量化(比如 0.1s 一档)能少写很多帧
- 触发反馈典型做法:按下时记时间戳,compose 时 `now - t < 0.3s` 就用 `flash`
- 一帧写入 = 两次同步 `IOHIDDeviceSetReport`(63 + 42 字节);真机 25 fps 推帧无压力(未精确计时)

## 自带传输栈?

`MK3LEDFrame.report80` / `MK3LEDFrame.report81` 给出**含 reportID 前缀**的完整报文(63 / 42 字节)。用 IOKit 时:

```swift
IOHIDDeviceSetReport(dev, kIOHIDReportTypeOutput, 0x80, report80, 63)   // 缓冲区含 0x80 前缀,id 参数照传
```

> [!WARNING]
> 缓冲区**必须含 reportID 前缀**(与 hidapi `mac/hid.c` 一致)。传 62 / 41 字节裸载荷在 macOS 26 上不生效——
> 返回成功、灯不亮。这是当年调了一整晚才发现的两件事之一(另一件是 [权限与启动方式](Permissions.md))。
