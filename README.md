# Perf120 (RootHide)

适用于 **iOS 15–17+ / Dopamine-roothide (`iphoneos-arm64e`)** 的整合型性能与高刷插件，将温控/CPU 频率档位调节与 120Hz 刷新率解锁合并为单一插件，无需常驻 `root` 守护进程与 `libSandy`。

## 功能特性

- **CPU 与温控档位接管**
  - 直接在 `thermalmonitord` 内接管系统温控模拟状态，支持「跟随系统 / 解除温控（常温满血）/ 轻度 / 中度 / 重度锁频（低电量省电档）」五档热切换，无需注销立即生效。
- **120Hz 动态刷新率解锁**
  - 支持 `60–120Hz`、`80–120Hz` 及「全程锁定 120Hz」下限配置。
  - 可独立开关「低电量模式保持高刷」与「高温状态保持高刷」。
  - 集成 `AltList` 按应用勾选，动态维护 `0Perf120.plist` 软链接注入列表，升级插件自动保留已选应用。
- **高帧率录屏与原生调试浮窗**
  - 注入 `replayd` 解锁 `60 / 90 / 120 FPS` 录屏并自动按比例提升码率。
  - 设置页内置 QuartzCore 系统原生刷新率浮窗开关，以及「重启 replayd」「注销桌面」快捷按钮。

## 依赖环境

- `mobilesubstrate` (>= 0.9.5000)
- `preferenceloader`
- `com.opa334.altlist`
- 自动声明与 `cn.zqbb.holdcpu`、`cn.zqbb.fix120hz`、`com.rpetrich.powercuff` 互斥，避免重复 Hook 冲突。

## 构建 `.deb`

### GitHub Actions 自动打包
1. 将完整工程文件推送到仓库根目录，通过 **Actions → set up a workflow yourself** 创建 `.github/workflows/build.yml`。
2. 触发工作流运行后，在构建详情页底部的 **Artifacts** 中下载 `Perf120-roothide-deb`。

### 本地 RootHide Theos 编译
```bash
chmod 755 layout/DEBIAN/postinst layout/DEBIAN/postrm
make clean package DEBUG=0 FINALPACKAGE=1 THEOS_PACKAGE_SCHEME=roothide
