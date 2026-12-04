# MK3Kit

Native Instruments **Maschine MK3** 的 macOS 原生直连 SDK:HID 输入、LED 回控、双屏,不依赖 NI 软件与 MIDI 模式。

[English](../../Sources/MK3Kit/MK3Kit.docc/MK3Kit.md) | **简体中文**

## 概述

MK3Kit 把一台 Maschine MK3 变成一块可编程面板:

- **输入**:16 个压力垫、60+ 按键、8 + 3 个无限旋钮、4D 编码器、触摸条,USB 热插拔
- **LED 回控**:全部按钮背光、16 垫、25 段触摸条,18 色组 × 4 亮度
- **双屏**:2 × 480×272 RGB565,`CGImage` / `CGContext` 闭包直接上屏
- **纯协议层**可单独使用:解析器 / 灯光帧 / 屏协议打包都是无 IOKit 依赖的值类型

三个对象就是全部 API 表面:

| 对象 | 职责 |
|---|---|
| `MK3HIDEngine` | 匹配设备、投递 `MK3Event`、写入 `MK3LEDFrame` |
| `MK3DisplayEngine` | 独占 USB 屏幕接口、发送像素 |
| `MK3InputMonitoringAccess` | 「输入监控」权限自检 / 申请 |

```swift
import MK3Kit

let hid = MK3HIDEngine()
hid.onEvent = { print($0) }
hid.onConnected = { connected in
    guard connected else { return }
    var f = MK3LEDFrame()
    f.setPad(0, color: .magenta, brightness: .bright)
    hid.push(frame: f)
}
hid.start()
```

> [!IMPORTANT]
> 灯不亮 / 没输入,九成是 **输入监控权限**。先读 [权限与启动方式](Permissions.md)。

英文版 DocC 目录 [Sources/MK3Kit/MK3Kit.docc](../../Sources/MK3Kit/MK3Kit.docc/)(含 Xcode 中 Product > Build Documentation 生成的符号参考)为默认版本;本目录 Documentation/zh-CN 为各篇文章的简体中文镜像。

## 主题索引

### 上手

- [上手](GettingStarted.md)
- [权限与启动方式](Permissions.md)
- [排障](Troubleshooting.md)

### 指南

- [输入:垫、键、旋钮、触摸条](Input.md)
- [LED 回控](LEDs.md)
- [双屏](Displays.md)

### 硬件参考

- [硬件协议参考](Protocol.md)

### 引擎

- `MK3HIDEngine`
- `MK3DisplayEngine`
- `MK3DisplayError`

### 输入

- `MK3Event`
- `MK3Button`
- `MK3InputParser`

### 灯光

- `MK3LEDFrame`
- `MK3ColorGroup`
- `MK3Brightness`

### 屏幕协议

- `MK3DisplayProtocol`

### 系统

- `MK3`
- `MK3InputMonitoringAccess`
- `MK3Log`
