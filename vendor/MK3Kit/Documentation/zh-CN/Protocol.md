# 硬件协议参考

Maschine MK3 USB 直连的全部已知细节:HID 报文、LED 地址、屏幕传输、IOKit 坑。

[English](../../Sources/MK3Kit/MK3Kit.docc/Protocol.md) | **简体中文**

## 设备

| 项 | 值 |
|---|---|
| Vendor ID | `0x17CC`(Native Instruments) |
| Product ID | `0x1600` |
| HID 接口 | IOHIDManager 按 VID/PID 匹配即可 |
| 屏幕接口 | USB 接口 **5**(class 255 / subclass 189),bulk OUT 端点地址 **4** |

来源:[ni-controllers-lib](https://github.com/asutherland/ni-controllers-lib) `maschine_mk3_config.json` / `tests/mk3_display.js`,
[cabl](https://github.com/shaduzlabs/cabl) 调色板;以下量程 / 地址均经真机(macOS 26)复核。

## 输入报文 0x01(裸载荷 41 字节)

字节偏移以**含 reportID 的缓冲区**计(偏移 0 = 0x01)。

| 偏移 | 内容 |
|---|---|
| 1-10 | 按钮位表,80 位;按键编号 = (偏移-1)×8 + 位号 |
| 11 | 低 4 位:4D 编码器循环计数 0-15 |
| 12-27 | 屏下旋钮 1-8,每个 16-bit LE,回绕相位(真机 ≈ 0-999) |
| 30-31 | 触摸条第一触点位置,16-bit LE,0 = 无触摸,有效 ≈ 60-960 |
| 36-41 | 顶部小旋钮 MIC IN / 耳机 / 主音量,同旋钮格式 |

已知**非按键**的位:1.1 = 踏板已插入,5.0 = 麦克风已插入(解析器过滤)。

## 输入报文 0x02(裸载荷 63 字节)

每份报文最多 21 组，每组 3 字节，格式为 `[垫号, 事件标志（高 4 位）| 压力高 4 位, 压力低 8 位]`。从第二组开始，只有 3 个字节全为零才表示列表结束。只要事件标志或压力非零，垫号 0 就可以出现在其他垫号之后。
垫号 0-15,HID 索引 0 = 左上,逐行。压力 12-bit,阈值 256。

## 按键编号与 LED 地址

列:`编号` = `MK3Button.rawValue`;`字节.位` 为 0x01 报文中的位置;`丝印` = `MK3Button.name`;LED 地址为 0x80 报文(含 id)中的字节偏移(白光 / 索引色)。
表格由 `python3 Scripts/docs.py tables` 从 Sources/MK3Kit/MK3Button.swift 生成,与代码不一致时 `DocConsistencyTests` 会失败。

<!-- BEGIN GENERATED: button-table (python3 Scripts/docs.py tables) -->

| case | 编号 | 字节.位 | 丝印 | LED |
|---|---|---|---|---|
| `navPush` | 0 | 1.0 | 4D 按下 | — |
| `navUp` | 2 | 1.2 | 4D 上 | 索引色 @59 |
| `navRight` | 3 | 1.3 | 4D 右 | 索引色 @61 |
| `navDown` | 4 | 1.4 | 4D 下 | 索引色 @62 |
| `navLeft` | 5 | 1.5 | 4D 左 | 索引色 @60 |
| `shift` | 6 | 1.6 | SHIFT | 白光 @45 |
| `d8` | 7 | 1.7 | 屏幕键 8 | 白光 @20 |
| `g1` | 8 | 2.0 | GROUP A | 索引色 @30 |
| `g2` | 9 | 2.1 | GROUP B | 索引色 @31 |
| `g3` | 10 | 2.2 | GROUP C | 索引色 @32 |
| `g4` | 11 | 2.3 | GROUP D | 索引色 @33 |
| `g5` | 12 | 2.4 | GROUP E | 索引色 @34 |
| `g6` | 13 | 2.5 | GROUP F | 索引色 @35 |
| `g7` | 14 | 2.6 | GROUP G | 索引色 @36 |
| `g8` | 15 | 2.7 | GROUP H | 索引色 @37 |
| `notes` | 16 | 3.0 | NOTES | 白光 @29 |
| `volume` | 17 | 3.1 | VOLUME | 白光 @21 |
| `swing` | 18 | 3.2 | SWING | 白光 @22 |
| `tempo` | 19 | 3.3 | TEMPO | 白光 @24 |
| `noteRepeat` | 20 | 3.4 | NOTE REPEAT | 白光 @23 |
| `lock` | 21 | 3.5 | LOCK | 白光 @25 |
| `padMode` | 24 | 4.0 | PAD MODE | 白光 @47 |
| `keyboard` | 25 | 4.1 | KEYBOARD | 白光 @48 |
| `chords` | 26 | 4.2 | CHORDS | 白光 @49 |
| `step` | 27 | 4.3 | STEP | 白光 @50 |
| `fixedVel` | 28 | 4.4 | FIXED VEL | 白光 @46 |
| `scene` | 29 | 4.5 | SCENE | 白光 @51 |
| `pattern` | 30 | 4.6 | PATTERN | 白光 @52 |
| `events` | 31 | 4.7 | EVENTS | 白光 @53 |
| `variation` | 33 | 5.1 | VARIATION | 白光 @54 |
| `duplicate` | 34 | 5.2 | DUPLICATE | 白光 @55 |
| `select` | 35 | 5.3 | SELECT | 白光 @56 |
| `solo` | 36 | 5.4 | SOLO | 白光 @57 |
| `mute` | 37 | 5.5 | MUTE | 白光 @58 |
| `pitch` | 38 | 5.6 | PITCH | 白光 @26 |
| `mod` | 39 | 5.7 | MOD | 白光 @27 |
| `performFX` | 40 | 6.0 | PERFORM FX | 白光 @28 |
| `restart` | 41 | 6.1 | RESTART | 白光 @38 |
| `erase` | 42 | 6.2 | ERASE | 白光 @39 |
| `tap` | 43 | 6.3 | TAP | 白光 @40 |
| `follow` | 44 | 6.4 | FOLLOW | 白光 @41 |
| `play` | 45 | 6.5 | PLAY | 白光 @42 |
| `rec` | 46 | 6.6 | REC | 白光 @43 |
| `stop` | 47 | 6.7 | STOP | 白光 @44 |
| `macroSet` | 48 | 7.0 | MACRO | 白光 @12 |
| `settings` | 49 | 7.1 | SETTINGS | 白光 @10 |
| `arrowRight` | 50 | 7.2 | ▶(右翻页) | 白光 @8 |
| `sampling` | 51 | 7.3 | SAMPLING | 索引色 @6 |
| `mixer` | 52 | 7.4 | MIXER | — |
| `plugin` | 53 | 7.5 | PLUG-IN | 白光 @2 |
| `channelMidi` | 56 | 8.0 | CHANNEL/MIDI | 白光 @1 |
| `arranger` | 57 | 8.1 | ARRANGER | 白光 @3 |
| `browser` | 58 | 8.2 | BROWSER | 白光 @4 |
| `arrowLeft` | 59 | 8.3 | ◀(左翻页) | 白光 @7 |
| `fileSave` | 60 | 8.4 | FILE/SAVE | 白光 @9 |
| `auto` | 61 | 8.5 | AUTO | 白光 @11 |
| `d1` | 64 | 9.0 | 屏幕键 1 | 白光 @13 |
| `d2` | 65 | 9.1 | 屏幕键 2 | 白光 @14 |
| `d3` | 66 | 9.2 | 屏幕键 3 | 白光 @15 |
| `d4` | 67 | 9.3 | 屏幕键 4 | 白光 @16 |
| `d5` | 68 | 9.4 | 屏幕键 5 | 白光 @17 |
| `d6` | 69 | 9.5 | 屏幕键 6 | 白光 @18 |
| `d7` | 70 | 9.6 | 屏幕键 7 | 白光 @19 |
| `navTouch` | 71 | 9.7 | 4D 触摸 | — |
| `knobTouch8` | 72 | 10.0 | 旋钮触摸 8 | — |
| `knobTouch7` | 73 | 10.1 | 旋钮触摸 7 | — |
| `knobTouch6` | 74 | 10.2 | 旋钮触摸 6 | — |
| `knobTouch5` | 75 | 10.3 | 旋钮触摸 5 | — |
| `knobTouch4` | 76 | 10.4 | 旋钮触摸 4 | — |
| `knobTouch3` | 77 | 10.5 | 旋钮触摸 3 | — |
| `knobTouch2` | 78 | 10.6 | 旋钮触摸 2 | — |
| `knobTouch1` | 79 | 10.7 | 旋钮触摸 1 | — |

<!-- END GENERATED: button-table -->

## 输出报文 0x80:按钮 LED(载荷 62 字节)

偏移 1-62(含 id 计):白光键写亮度 0-63;索引色键(GROUP A-H @30-37、SAMPLING @6、4D 四向 @59-62)写 `色组×4+亮度`。
上表 LED 列即地址。

## 输出报文 0x81:触摸条 + 垫(载荷 41 字节)

| 偏移(含 id) | 内容 |
|---|---|
| 1-25 | 触摸条 LED 1-25(左→右),索引色 |
| 26-41 | 垫 1-16(HID 序,左上起),索引色 |

索引色 = 色组(0-17)× 4 + 亮度(0-3),调色板见 [LED 回控](LEDs.md)。

> [!WARNING]
> **SetReport 缓冲区必须含 reportID 前缀**:`IOHIDDeviceSetReport(dev, Output, 0x80, [0x80]+62B, 63)`。
> 与 hidapi `mac/hid.c set_report` 一致(它仅在 id == 0 时剥首字节)。裸载荷在 macOS 26 返回成功但不生效。

## 屏幕传输包

每屏一个 bulk 传输,`16 + 4 + 261120 + 8` 字节:

```
84 00 DD 60  00 00 00 00   XX XX YY YY  WW WW HH HH   ; DD = 屏号 0/1,x y w h 16-bit BE(整屏 0 0 480 272)
00 HH HH HH                                            ; 命令 0x00 + 半像素数 24-bit BE(整屏 65280 = 00 FF 00)
<RGB565 像素 480×272×2 字节>
03 00 00 00                                            ; blit
40 00 00 00                                            ; end
```

RGB565 大端(高字节在前)。整屏一次 `IOUSBHostPipe.sendIORequest` 即可(真机 8 fps 双屏流畅;单帧耗时未精确测量,估计 10 ms 量级)。
区域刷新(x/y/w/h 非整屏)协议上支持,SDK 未实现也未验证。

## IOKit 实战笔记

真机踩出来的,写在这里免得再踩:

- **输入回调缓冲区必须常驻**:`IOHIDDeviceRegisterInputReportCallback` 的 buffer 由 IOKit 持续写入,
  用 `Array.withUnsafeMutableBufferPointer` 逃逸出来的指针 = UB,表现为丢事件 / 按钮"不弹起"。SDK 用 `UnsafeMutablePointer.allocate` 常驻。
- **回调里 reportID 是否含在 buffer 里不确定**:按长度判定(0x01 裸 41 / 0x02 裸 63),不能看首字节(与按钮位撞车)。
- **`IOUSBHostInterface.__createMatchingDictionary` 在 macOS 26 匹配不到接口 5**:手动 `IOServiceMatching("IOUSBHostInterface")`
  枚举 + 按 `idVendor / idProduct / bInterfaceNumber` 过滤可靠。
- **`IOUSBHostInterface(__ioService:options:queue:)` 的 queue 必须传 nil**:与发同步 `sendIORequest` 的队列相同会死锁(完成回调永远等不到)。
- **谁占着接口**:ioreg 属性 `UsbExclusiveOwner` 直接给出 `pid N, ProcessName`。
- **按钮基线** — 每次连接时，引擎在注册回调前请求输入报文 0x01。解析器用完整的 41 字节载荷（可带报文 ID）建立基线。若读取失败，则使用收到的第一帧 0x01 报文。
- **旋钮量程不是文档里的 4096**:真机 ≈ 0-999 回绕,SDK 自适应。
- **触摸条量程不满 0-1024**:动态校准。
- MK3 上电有开机灯光动画,之后**灯全灭、无常亮待机光**;任何"插上就有白光"都是某个主机写的。
