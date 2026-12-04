# 权限与启动方式

「输入监控」权限、TCC 归因规则、签名变化 —— 灯不亮的头号原因。

[English](../../Sources/MK3Kit/MK3Kit.docc/Permissions.md) | **简体中文**

## 输入监控(Input Monitoring)

MK3 走的是 IOHIDManager。macOS 对未授权「输入监控」的进程:

- **HID 输出(LED)被静默丢弃** —— `IOHIDDeviceSetReport` 照样返回 `kIOReturnSuccess`,没有任何报错
- 输入报文可能停发或只发一部分

所以"写入成功但灯全黑"几乎必然是这一条。`MK3HIDEngine.start()` 会自检并调用 `MK3InputMonitoringAccess.request()`
把 App 登记进系统设置列表;你也可以自己检查:

```swift
switch MK3InputMonitoringAccess.current {
case .granted: break
case .denied, .undetermined:
    // 提示用户,给个按钮跳到系统设置
    NSWorkspace.shared.open(MK3InputMonitoringAccess.settingsURL)
}
```

> [!TIP]
> 在 UI 上放一盏"输入监控"状态灯,并**每秒轮询** `MK3InputMonitoringAccess.current`——用户在系统设置里拨开关时 App 能立刻感知。

## 三条硬规矩

### 1. 必须双击 / `open` 启动

TCC 按"责任进程"归因。从终端直接执行 `MyApp.app/Contents/MacOS/MyApp`,权限会算到 **Terminal / iTerm** 头上,
App 自己仍然是未授权状态,灯照样黑。开发期用:

```bash
open build/MyApp.app
```

`swift run MK3KitDemo` 也一样:授权对象是你的终端 App。

### 2. 重签名后重新拨开关

ad-hoc 签名(`codesign -s -`)每次构建都变。macOS 有时会认旧记录:系统设置里开关是开的,实际却没生效。
处理:把 App 的开关**关一次再打开**,重启 App。用固定的开发者证书签名可以避免这个问题。

### 3. 「辅助功能」是另一件事

如果你的 App 还要模拟按键 / 鼠标(`CGEvent.post`),那是 **辅助功能** 权限,与输入监控互不替代。两个都要。

## App Sandbox

沙盒 App 访问 USB 设备需要 entitlement:

```xml
<key>com.apple.security.device.usb</key>
<true/>
```

> [!NOTE]
> MK3Kit 目前只在**非沙盒** ad-hoc 签名 App 上验证过。沙盒下 IOUSBHost 独占接口(屏幕)是否可用未验证;
> `MK3DisplayEngine.runningNIAgents()` 用 `Process` 跑 `pgrep`,沙盒里会失败并安全地返回 `nil`。

## 检查清单

灯不亮 / 没事件时按顺序看:

1. `MK3InputMonitoringAccess.current == .granted`?
2. 是 `open` 启动的、不是终端直跑?
3. 刚重新构建过?→ 拨一次开关
4. 还是不行 → [排障](Troubleshooting.md)
