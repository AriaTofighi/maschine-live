# 排障

按症状查。每条按"最可能 → 次可能"排。

[English](../../Sources/MK3Kit/MK3Kit.docc/Troubleshooting.md) | **简体中文**

## 灯不亮

写入返回成功却全黑,按顺序:

1. **输入监控权限** —— `MK3InputMonitoringAccess.current` 是不是 `.granted`?不是就去系统设置开([权限与启动方式](Permissions.md))
2. **启动方式** —— 是不是终端直跑二进制?改 `open App.app`
3. **刚重新构建过** —— 系统设置里把 App 的输入监控开关关一次再开,重启 App
4. **自带传输栈** —— SetReport 缓冲区含 reportID 前缀了吗?63 / 42 字节,不是 62 / 41
5. `hid.lastPushResults` 两个都是 0(`kIOReturnSuccess`)?非零对照 IOReturn:`0xE00002E2` notPermitted(权限)、`0xE00002C0` noDevice / `0xE00002D9` notAttached(设备不在)、`0xE00002C5` exclusiveAccess(被独占)
6. 亮度用的 `dim`(0)?日光下看不见,换 `dimFlash` 以上

> [!NOTE]
> MK3 上电动画结束后灯**本来就全灭**,"插上有白光"不是它的默认状态。

## 没有事件 / 事件只来一部分

1. 还是输入监控权限(被拒时报文可能停发)
2. `onConnected(true)` 收到了吗?没有 → 匹配失败:另一台 MK3 已被占?VID/PID 对吗(MK3 = 0x17CC:0x1600,MK3 不是 Mikro/Jam)
3. 按钮"按下不弹起" → 如果你自己用 IOKit:输入回调 buffer 是不是逃逸指针?见 [硬件协议参考](Protocol.md)
4. 只有按钮没有垫 → 0x02 报文的长度判定,`MK3InputParser.parse(reportID:bytes:)` 兼容带 / 不带 id
5. `MK3Log.verbose = true`(或环境变量 `MK3KIT_LOG=1`)打印每个事件和每种报文的首帧长度

## 旋钮怪

| 症状 | 原因 / 处理 |
|---|---|
| 一碰就跳到别处 | 相对编码器的虚拟值没对齐 → `hid.setKnobValue(i, 当前值)` |
| 拧不到 0 / 127 | 老版本量程算错;当前 SDK 一整圈 ≈ 全量程,若仍不到头请报 issue 附 `MK3KIT_LOG` 日志 |
| 静止时来回跳 | 死区已内建;若仍跳说明电气噪声 > ±1,报 issue |
| 拧顶部小旋钮没事件 | 索引是 8 / 9 / 10,不是 0-7 |

## 屏幕黑

1. `display.status` 是 `.busy(…)`?看 `display.lastError`:
   - `MK3DisplayError.exclusivelyOwned(owner:)` → `pkill -f NIHostIntegrationAgent; pkill -f NIHardwareAgent`,几秒后自动重试(开了 `autoRetryInterval`)或手动 `claim()`
   - `MK3DisplayError.interfaceNotFound` → 设备没插 / 刚插还在枚举,稍后重试
2. `.connected` 但没画面 → 你 `send` 了吗?`send` 在 `.connected` 之前调用会被丢弃(不缓存),状态回调里重画一次
3. 画了但颜色怪(红蓝反 / 偏色)→ `bigEndian: false`,然后 `invalidateCache()`
4. 画面停在旧内容 → 状态没变 SDK 会跳过;确认你的画面输入真的变了,或 `invalidateCache()`
5. 拔线重插后黑 → `release()` + 再 `claim()`;NI 后台在插入瞬间会重新抢一次

## 崩溃

| 栈 | 原因 |
|---|---|
| `IOHIDDeviceInputReportApplier` → 野指针 | 引擎对象在回调期间被释放。持有引擎到 App 结束,在主线程释放 |
| `IOUSBHostPipe sendIORequest` 永远不返回 | 你自己创建 `IOUSBHostInterface` 时 queue 传了和发送相同的队列 → 传 nil |
| `precondition` 像素长度 | `pixels565` 必须恰好 261120 字节 |

## 性能

- 事件洪水(旋钮微动几百次/秒)已在解析器去抖;若你的 UI 仍卡,检查是不是每个事件都在触发整窗刷新
- 屏幕 `send` 不积压(每屏只留最新一帧),但**渲染**在你的线程:把 CoreGraphics 作画放到后台队列
- LED `push` 与上一帧相同就跳过,动画相位量化后写入次数会大幅下降

## 还是不行

开 `MK3KIT_LOG=1`,把 Console 里 `MK3Kit:` 开头的日志(首帧报文长度、权限状态、LED 首帧结果、屏幕接口错误)一起附上。
