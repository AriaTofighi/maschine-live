# Changelog

格式遵循 [Keep a Changelog](https://keepachangelog.com/zh-CN/1.1.0/),版本号遵循语义化版本。

[English](CHANGELOG.md) | **简体中文**

## [Unreleased]

### Added
- 双语文档:英文为默认(README、DocC 文章、CHANGELOG、CLAUDE.md、源码注释),简体中文镜像位于 `README.zh-CN.md`、`CHANGELOG.zh-CN.md` 与 `Documentation/zh-CN/`
- `Scripts/docs.py`:重新生成 Protocol 按键表,并检查双语结构一致、链接、未翻译文本与源码注释
- `DocConsistencyTests`:两份 Protocol.md 的按键表必须与 `MK3Button` 一致(共 32 个测试)

### Changed
- 源码注释与 DocC 符号文档改为英文。运行时字符串(描述性的 `MK3Button.name` 名称、`sections` 分区名、日志、错误与状态信息)不变,仍为中文

### Fixed
- 4D 编码器快转时一份报文跳 2+ 格只发一个 ±1(丢步)→ 现按 mod 16 最短路径每格发一个事件

## [0.1.0] - 2026-08-16

从 MK3RUN(MIDI2RUN)App 中抽出的首个独立版本。协议与传输路径已在真机 + macOS 26 验证;抽出时新增的加锁 / 帧合并 / 自动重试待真机回归。

### Added
- `MK3HIDEngine`:IOHIDManager 热插拔、主线程事件投递、线程安全的整帧 LED 写入(hidapi 形态,含 reportID 前缀)
- `MK3InputParser`:0x01 / 0x02 报文解析,首帧基线、旋钮自适应量程 + 死区 + 滞回、触摸条动态校准、垫压力滞回;`parse(reportID:bytes:)` 兼容带 / 不带 id 前缀;`setKnobValue` / `knobValues`
- `MK3LEDFrame` + `MK3ColorGroup`(18 色组)+ `MK3Brightness`;`report80` / `report81` 给自带传输栈
- `MK3Button`:72 个按键、稳定编号、LED 地址、`ledKind`、`sections`、`identifier`
- `MK3DisplayEngine`:IOUSBHost 独占接口 5、每屏最新一帧 coalescing、`autoRetryInterval` 自动重占、`lastError`、NI 后台占用诊断
- `MK3DisplayProtocol`:整屏传输包、RGB565 转换、`makeCanvas` / `rgb565(from: CGImage)`
- `MK3InputMonitoringAccess`:输入监控权限自检 / 申请 / 设置直达
- DocC 文档(上手 / 权限 / 输入 / LED / 双屏 / 协议参考 / 排障)、29 个 XCTest(含文档示例编译测试)、Demo(编译通过,待真机跑)

[Unreleased]: https://github.com/chaoyi-ai/MK3Kit/compare/v0.1.0...HEAD
[0.1.0]: https://github.com/chaoyi-ai/MK3Kit/releases/tag/v0.1.0
