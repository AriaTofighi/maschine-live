# Changelog

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to Semantic Versioning.

**English** | [简体中文](CHANGELOG.zh-CN.md)

## [Unreleased]

### Added
- Bilingual documentation: English is the default (README, DocC articles, CHANGELOG, CLAUDE.md, source comments), with a Simplified Chinese mirror in `README.zh-CN.md`, `CHANGELOG.zh-CN.md` and `Documentation/zh-CN/`.
- `Scripts/docs.py`: regenerates the Protocol button tables and checks bilingual structure parity, links, untranslated text and source comments.
- `DocConsistencyTests`: the button tables in both Protocol.md files must match `MK3Button` (32 tests in total).

### Changed
- Source comments and DocC symbol documentation are now in English. Runtime strings (descriptive `MK3Button.name` labels, `sections` names, log, error and status messages) are unchanged and still Chinese.

### Fixed
- 4D encoder: when a fast turn advanced 2+ steps within one report, only a single ±1 was emitted (dropped steps). It now takes the shortest path mod 16 and emits one event per step.

## [0.1.0] - 2026-08-16

First standalone release, extracted from the MK3RUN (MIDI2RUN) app. The protocol and transport paths are verified on real hardware with macOS 26; the locking, frame coalescing and automatic retry added during extraction are pending a hardware regression run.

### Added
- `MK3HIDEngine`: IOHIDManager hot-plug, event delivery on the main thread, thread-safe whole-frame LED writes (hidapi form, with the reportID prefix)
- `MK3InputParser`: parsing of 0x01 / 0x02 reports, first-frame baseline, adaptive knob range + dead zone + hysteresis, dynamic touch strip calibration, pad pressure hysteresis; `parse(reportID:bytes:)` accepts buffers with or without the id prefix; `setKnobValue` / `knobValues`
- `MK3LEDFrame` + `MK3ColorGroup` (18 color groups) + `MK3Brightness`; `report80` / `report81` for your own transport stack
- `MK3Button`: 72 buttons, stable numbering, LED addresses, `ledKind`, `sections`, `identifier`
- `MK3DisplayEngine`: exclusive access to IOUSBHost interface 5, latest-frame-per-display coalescing, automatic re-claim via `autoRetryInterval`, `lastError`, diagnostics for NI background agents holding the interface
- `MK3DisplayProtocol`: full-screen transfer packets, RGB565 conversion, `makeCanvas` / `rgb565(from: CGImage)`
- `MK3InputMonitoringAccess`: Input Monitoring permission check / request / direct link to System Settings
- DocC documentation (Getting Started / Permissions / Input / LEDs / Displays / Protocol reference / Troubleshooting), 29 XCTests (including compile tests for documentation examples), Demo (builds; not yet run on real hardware)

[Unreleased]: https://github.com/chaoyi-ai/MK3Kit/compare/v0.1.0...HEAD
[0.1.0]: https://github.com/chaoyi-ai/MK3Kit/releases/tag/v0.1.0
