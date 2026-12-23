# ThermoHz (RootHide 融合版：120Hz 高刷解锁 + CPU 温控/频率调度)

借鉴 `Hello 120Hz` 与 `Hello CPU` 的核心机制，专为 **iOS 15–17+ / Dopamine-roothide (`iphoneos-arm64e`)** 重写并整合为**单个 `.deb` + 单个桌面管理 App**，不依赖 `PreferenceLoader`、`AltList`、`libSandy` 或 `CCSupport`。

## 模块结构（进程隔离设计）
1. **`ThermoHzThermal.dylib`**（仅注入 `thermalmonitord`，零 `UIKit`/`QuartzCore` 链接）：
   - 支持解除温控（屏蔽传感器升温上报与默认降频动作）与防降亮度（锁定 `/System/Library/ThermalMonitor/` 背光表上限）。
   - 支持通过 Darwin 通知实时热切换 4 档原生温控压力等级：`nominal`（满血常温）、`light`（轻度）、`moderate`（中度甜点区）、`heavy`（低频省电 ~1400MHz）。
2. **`ThermoHzDisplay.dylib`**（注入 `SpringBoard`、`backboardd`、`replayd` 及用户态 App，不硬链接 `UIKit`）：
   - 拦截 `CADisplayLink` 与 `CAAnimation` 的 `setPreferredFrameRateRange:` / `setPreferredFramesPerSecond:`，解除 80Hz 动态刷新率上限（可自定义目标 `120 / 90 / 80 / 60 Hz`，支持可选锁底 80Hz 防掉帧）。
   - 支持按 App 白名单或全局生效、低电量模式下保持高刷、屏蔽应用层发热降帧（`NSProcessInfo.thermalState`），以及 `replayd` 录屏高帧兼容。
3. **`ThermoHzApp.app`**（桌面独立 App）：
   - 实时读取当前电池温度、瞬时充放电功率、系统当前温控压力状态与屏幕刷新率上限。
   - 一页集成 CPU 温控热切档位、120Hz 高刷参数与内置 App 白名单选择器。

## 编译打包为 `.deb`

### 方式 A：GitHub Actions 云端打包（免本地环境）
1. 在 GitHub 新建仓库，上传除 `.github` 外的所有文件。
2. 在网页端新建 `.github/workflows/build.yml` 并粘贴构建脚本，提交后自动编译。
3. 在 **Actions** 构建记录底部的 **Artifacts** 下载 `ThermoHz-RootHide-deb`，解压即得 `.deb`。

### 方式 B：本地 RootHide Theos 编译
```bash
make clean package FINALPACKAGE=1
```

## 安装与避坑提示
- 安装前请先卸载 `Hello 120Hz`、`Hello CPU`、`insulation` 或 `Powercuff`，避免同类温控/高刷 Hook 冲突。
- 首次安装后请按 Sileo 提示执行**重启用户空间（Userspace Reboot）**，确保 `thermalmonitord`、`backboardd` 与 `replayd` 重新加载。
- 之后在 `ThermoHz` App 里切换 4 个 CPU 温控档位可**实时热生效**，无需再次重启用户空间。
