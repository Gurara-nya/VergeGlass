# VergeGlass

VergeGlass 是一个原生 macOS SwiftUI 客户端，可连接正在运行的 Clash Verge / Mihomo 内核。支持查看网速、管理节点和订阅、监控应用流量、查看分流规则和日志。

## 安装与启动

**[下载 VergeGlass 1.2.0 · Apple 芯片](https://github.com/Gurara-nya/VergeGlass/releases/download/v1.2.0/VergeGlass-1.2.0-arm64.dmg)**　[版本说明与校验文件](https://github.com/Gurara-nya/VergeGlass/releases/tag/v1.2.0)

需要 Apple 芯片 Mac、macOS 26.0 或更高版本，以及正在运行的 Clash Verge 或 Mihomo。

1. 在同一目录下载 DMG 和对应的 `.sha256` 文件，运行 `shasum -a 256 -c VergeGlass-1.2.0-arm64.dmg.sha256` 校验文件。
2. 打开 DMG，把 VergeGlass 拖到「应用程序」。更新时先退出正在运行的 VergeGlass。
3. 启动 Clash Verge，再打开 VergeGlass。点击菜单栏网速即可打开控制面板。

此版本使用临时签名（ad hoc），未经过 Apple 公证。macOS 可能会阻止首次打开。也可以按照下方说明从源码构建。

应用默认连接 `/var/run/clash-verge-service/users/<uid>/verge-mihomo.sock`，也可以在「设置」中选择其他 Unix Socket 或 HTTP Controller。应用不包含 Mihomo 内核。订阅管理与 Clash Verge 共用 `profiles.yaml` 和 `profiles/` 目录，编辑、更新和删除订阅会同步修改对应文件。

## 日常使用

- **菜单栏**　左键打开控制面板，用「显示网速」切换监控。右键也可选择「隐藏网速监控」或「显示网速监控」。关闭后仅保留图标，再打开会恢复原有网速样式。
- **完全隐藏菜单栏项目**　在「设置 → 菜单栏显示样式」中选择「完全隐藏菜单栏项目」。要恢复显示，可从「应用程序」重新打开 VergeGlass，在设置里选择双行、波形、单行或仅图标。
- **悬浮胶囊**　按 ⌘⇧H 或点击主窗口工具栏的画中画按钮。悬停可展开代理控制，点击节点名可展开节点面板。选择节点后面板会收起。切换节点会保留订阅和路由模式，直连模式下流量仍走直连。
- **切换节点与一键测速**　菜单栏与悬浮胶囊共用节点面板。滚动可查看当前手动策略组中的全部节点。点击「一键测速」可查看进度、信号格和各节点的延迟。结果按原顺序显示，测速不会自动排序或切换节点。
- **拖动和贴边隐藏**　按住胶囊左侧的波形或网速拖动。靠近屏幕任一边松手可吸附，移开指针后收为小把手。悬停在把手上展开，向屏幕内拖动即可解除吸附。位置和吸附方向会在下次启动时恢复。
- **概览**　将指针移到曲线上可查看历史网速，点击连接数可进入实时连接。曲线会跟随系统的「减弱动态效果」设置。
- **日志**　支持筛选、暂停和跟随最新记录，保留最近 400 条。主窗口不可见时暂停日志和内存订阅。菜单栏面板也关闭后暂停连接详情轮询，网速仍会更新。

### 贴边状态指示

把手上的圆点表示代理接管状态。绿色表示已接管，黄色表示已暂停，橙色表示正在连接，红色表示内核断开。

旁边的信号条显示当前出口最近一次测得的延迟。四格表示低于 120 ms，三格表示 120–279 ms，两格表示 280–499 ms，一格表示至少 500 ms。灰色空格表示暂无数据，闪电表示测速中，红叉表示超时。

### 快捷键

应用内快捷键包括 ⌘⇧K 切换代理接管、⌘⇧T 切换 TUN、⌘⇧S 切换系统代理、⌘⇧1/2/3 切换规则、全局和直连模式，以及 ⌘R 刷新内核数据。

## 从源码构建

需要 Swift 6.2 及以上版本和支持 macOS 26 的 SDK。

```bash
swift test -c release
./Scripts/build_app.sh release --dmg
(cd build && shasum -a 256 -c VergeGlass-1.2.0-arm64.dmg.sha256)
open build/VergeGlass.app
```

省略 `--dmg` 可只生成 `.app`。脚本按当前构建架构命名镜像，默认使用本机临时签名并校验应用及 DMG。可通过环境变量 `CODESIGN_IDENTITY` 指定签名身份。脚本不执行 Apple 公证。
