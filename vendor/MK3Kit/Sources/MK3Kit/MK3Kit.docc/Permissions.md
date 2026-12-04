# Permissions and Launching

The Input Monitoring permission, TCC attribution rules, and signature changes — the number one reason the LEDs stay dark.

**English** | [简体中文](https://github.com/chaoyi-ai/MK3Kit/blob/main/Documentation/zh-CN/Permissions.md)

## Input Monitoring

The MK3 is accessed through IOHIDManager. For a process that has not been granted Input Monitoring, macOS does the following:

- **HID output (LEDs) is silently dropped** — `IOHIDDeviceSetReport` still returns `kIOReturnSuccess`, with no error of any kind
- Input reports may stop arriving, or arrive only in part

So "the write succeeded but every LED is dark" almost always comes down to this. ``MK3HIDEngine/start()`` checks for it and calls ``MK3InputMonitoringAccess/request()``
to register the app in the System Settings list; you can also check it yourself:

```swift
switch MK3InputMonitoringAccess.current {
case .granted: break
case .denied, .undetermined:
    // Tell the user, and offer a button that opens System Settings
    NSWorkspace.shared.open(MK3InputMonitoringAccess.settingsURL)
}
```

> Tip: Put an Input Monitoring status indicator in your UI and **poll `MK3InputMonitoringAccess.current` once per second**, so the app notices immediately when the user flips the switch in System Settings.

## Three Hard Rules

### 1. Launch by double-clicking or with `open`

TCC attributes permissions to the *responsible process*. If you run `MyApp.app/Contents/MacOS/MyApp` directly from a terminal, the permission is attributed to **Terminal / iTerm**;
your app itself stays unauthorized and the LEDs stay dark. During development, use:

```bash
open build/MyApp.app
```

The same applies to `swift run MK3KitDemo`: the permission is attributed to your terminal app.

### 2. Flip the switch again after re-signing

An ad-hoc signature (`codesign -s -`) changes with every build. macOS sometimes keeps matching the old record: the switch in System Settings shows as on, but the permission is not actually in effect.
Fix: turn the app's switch **off and back on**, then relaunch the app. Signing with a stable developer certificate avoids the problem.

### 3. Accessibility is a separate permission

If your app also synthesizes key presses or mouse events (`CGEvent.post`), that requires the **Accessibility** permission, which is independent of Input Monitoring — neither substitutes for the other. You need both.

## App Sandbox

A sandboxed app needs an entitlement to access USB devices:

```xml
<key>com.apple.security.device.usb</key>
<true/>
```

> Note: MK3Kit has so far been verified only in **non-sandboxed**, ad-hoc-signed apps. Whether IOUSBHost exclusive access to the display interface works inside the sandbox is unverified; ``MK3DisplayEngine/runningNIAgents()`` runs `pgrep` via `Process`, which fails inside the sandbox and safely returns `nil`.

## Checklist

When the LEDs stay dark or no events arrive, go through these in order:

1. Is `MK3InputMonitoringAccess.current == .granted`?
2. Was the app launched with `open`, not run directly from a terminal?
3. Just rebuilt? → Flip the switch once
4. Still not working → <doc:Troubleshooting>
