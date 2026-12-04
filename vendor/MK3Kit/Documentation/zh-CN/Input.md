# 输入:垫、键、旋钮、触摸条

`MK3Event` 每个 case 的语义、真机上的量程与坑。

[English](../../Sources/MK3Kit/MK3Kit.docc/Input.md) | **简体中文**

## 事件一览

| 事件 | 触发 | 值域 |
|---|---|---|
| `MK3Event.button(_:_:)` | 任何按键按下 / 抬起 | `MK3Button` + Bool |
| `MK3Event.padDown(_:_:)` | 垫子压力越过阈值 | 垫 0-15,压力 257-4095 |
| `MK3Event.padPressure(_:_:)` | 已按下的垫压力变化(触后) | 垫 0-15,压力 257-4095 |
| `MK3Event.padUp(_:)` | 压力回落到阈值以下 | 垫 0-15 |
| `MK3Event.knobAbsolute(_:_:)` | 旋钮转动(已去抖) | 旋钮 0-10,值 0-127 |
| `MK3Event.encoder(_:)` | 4D 编码器每一格 | +1 顺时针 / -1 逆时针 |
| `MK3Event.strip(_:)` | 触摸条按下 / 移动 / 抬起 | 0-16383,`nil` = 抬起 |

所有事件在**主线程**投递。

## 垫子

### 编号

HID 索引 **0 = 左上**,逐行向右、向下:

```
 0  1  2  3
 4  5  6  7
 8  9 10 11
12 13 14 15
```

> [!WARNING]
> 这与 NI 软件里的鼓机习惯(左下 = PAD 1)**相反**。真机丝印是 NI 序。你决定 UI 上怎么标,SDK 只给 HID 索引。

### 压力

12-bit(0-4095)。阈值 `MK3InputParser.pressThreshold`(256)带滞回:压力 > 256 判按下,≤ 256 判抬起。
`padDown` 携带的是首次越过阈值时的压力,可当力度用;要更真实的力度可以取按下后 ~10ms 内 `padPressure` 的峰值。

一帧报文最多带 21 组垫子数据,同帧多垫会拆成多个事件,顺序按报文顺序。

## 按键

`MK3Button` 覆盖面板上除垫子外的全部 72 个可按 / 可触位置:走带、GROUP A-H、垫子模式、屏幕键 1-8、
4D 编码器四向 + 按下 + 触摸、8 个旋钮的**触摸检测**(手指碰到旋钮帽即触发,还没转)。

- 连接后的**首帧只采基线不发事件**,避免"插线瞬间 SHIFT 被按下"之类的幽灵事件
- 报文里两个不是按键的指示位被过滤:踏板已插入(1.1)、麦克风已插入(5.0)
- `MK3Button.rawValue` 稳定可持久化;`MK3Button.identifier` 是英文 case 名(`"play"`),`MK3Button.name` 是面板丝印(4D、屏幕键、旋钮触摸、翻页箭头等描述性名称,以及 `sections` 分区名目前为中文;需要稳定英文键用 `identifier`)
- `MK3Button.groupIndex` / `MK3Button.displayButtonIndex` / `MK3Button.knobTouchIndex` 把成组按键映射成 0-7
- `MK3Button.sections` 按面板物理分区分组,做选单直接用

## 旋钮

MK3 的 8 个屏下旋钮和顶部 3 个小旋钮(MIC IN / 耳机 / 主音量)都是**回绕的无限编码器**,硬件只报一个 0…≈1000 的相位。
解析器为每个旋钮维护一个**虚拟绝对值 0-127**:

- 一整圈 ≈ 0 → 127(灵敏度按观测到的相位量程自适应:≈1000 / 1024 / 4096)
- 到 0 或 127 停住,不回绕
- 内建电气抖动死区(±1 相位忽略)+ 0.75 的发出滞回,静止时不会来回横跳

事件索引:0-7 屏下旋钮(左→右),8 = MIC IN,9 = 耳机,10 = 主音量。

### 对齐初始值

因为是相对编码器,接管一个已有量(系统音量、参数)时先把虚拟值对齐,否则第一次碰会跳:

```swift
hid.setKnobValue(0, Int(currentVolume * 127))
```

`MK3HIDEngine.knobValues` 随时可读。断开重连时虚拟值回到 64。

### 只想要相对增量?

订阅 `knobAbsolute` 并与上一次的值做差即可;或者用 `MK3InputParser` 自己维护。

## 4D 编码器

硬件报 4-bit 循环计数(0-15,**顺时针递增**),解析器取 mod 16 最短路径得到真实步数,**每格一个** `MK3Event.encoder(_:)`(`+1` 顺时针 / `-1` 逆时针)。
快转时一份报文可能跳 2-3 格,会连发对应个数的 ±1,不会丢步。按下 / 四向拨动 / 触摸走 `MK3Button`。

> [!TIP]
> 想确认方向对不对:`swift run MK3KitDemo`,顺时针转 4D,触摸条上的白色光标应向右跑、日志打 `4D +`。

## 触摸条

硬件报第一触点位置,量程**不满** 0-1024(两端各有边距)。解析器动态校准 min/max(初始 [60, 960],见到更极端的值自动扩),
归一化后输出 14-bit(0-16383),便于直接当 pitch bend / 归一化位置用。抬手发 `strip(nil)`;要"松手回中"语义自己在 nil 时补一个中值。
±3 相位以内的抖动被忽略。

## 直接吃报文

如果你已经有 HID 传输栈(hidapi、libusb、别的框架),可以只用 `MK3InputParser`:

```swift
var parser = MK3InputParser()
// bytes 带不带 reportID 前缀都行,按长度判定
let events = parser.parse(reportID: 0x01, bytes: bytes)
```

它是纯值类型,没有 IOKit 依赖,线程无关。报文布局见 [硬件协议参考](Protocol.md)。
