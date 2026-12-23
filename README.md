# ThermoHz v1.1.0 (RootHide 设置集成版：120Hz 高刷解锁 + CPU 温控/频率调度)

无桌面 App，安装后直接在 **iOS 设置 → ThermoHz** 中调节全部参数，原生适配 **iOS 15–17+ / Dopamine-roothide (`iphoneos-arm64e`)**，无需 `AltList`、`libSandy` 或 `CCSupport`。

## v1.1.0 修复与改动
1. **移除桌面 App，改为原生「设置」入口（`ThermoHzPrefs.bundle`）**：支持实时硬件遥测（温控状态、电池温度与实时功率）、CPU 温控四档热切、120Hz 高刷参数调节与内置应用白名单选择器。
2. **修复切换 90Hz 及重启后触发安全模式（Safe Mode）的根因**：
   - 修复 `CAFrameRateRange` 合法性约束：当系统传入 `CAFrameRateRangeDefault ({0, 0, 0})` 时，若只将 `maximum/preferred` 改为 `90/120` 而保留 `minimum = 0`，QuartzCore 会直接抛出 `NSInvalidArgumentException: invalid range` 导致 SpringBoard 崩溃进安全模式。现已强制保证 `minimum >= 10`（锁底时 `>= 80`）且 `minimum <= preferred <= maximum`，并加上异常兜底保护。
   - 拆分 `CAWindowServerDisplay` 与 `CADisplay` 的 `accessibilityFrameRateLimitEnabled` 原始函数指针，彻底消除双类覆盖导致的内存异常。
   - 跳过 `com.apple.Preferences` 进程注入，确保「设置」自身稳定性与真实温控状态读取准确。
3. **修复 Sileo 安装时报 `awk: not found`（exit status 127）**：`postinst` 改为纯 POSIX `/bin/sh` 写法，不依赖 `awk`。

## 构建 `.deb`

### GitHub Actions 云端打包
1. 上传除 `.github` 外的所有文件到仓库根目录。
2. 网页端新建 `.github/workflows/build.yml` 并提交，构建完成后在 **Artifacts** 下载 `ThermoHz-RootHide-deb`。

### 本地 RootHide Theos 编译
```bash
make clean package FINALPACKAGE=1
```
