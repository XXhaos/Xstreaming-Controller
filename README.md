# XStreaming Controller

用 MacBook 触控板或鼠标操作 Xbox。控制器在原版 XStreaming 的串流画面上显示一套半透明手柄，支持长按、组合键和连续拖动摇杆。可先在设置窗口离线试用，打开控制器不会自动唤醒主机。

**v1.0.0** · macOS 13 及以上 · Apple 芯片与 Intel 通用包 · 原版 XStreaming 1.13.0 已做主机串流测试

[版本说明](docs/releases/v1.0.0.md) · [使用指南](docs/USAGE.md) · [输入与隐私](ARCHITECTURE.md) · [测试报告](TEST-REPORT.md) · [修改记录](CHANGELOG.md)

![控制器的离线预览，包含双摇杆、十字键、ABXY、肩键、扳机和布局设置](docs/images/controller-preview.png)

## 安装

1. 保留已有的 [XStreaming Desktop](https://github.com/Geocld/XStreamingDesktop/releases)，确认 `XStreaming.app` 位于系统或个人的「应用程序」文件夹。
2. 在本仓库的「版本发布 / Releases」中打开 **v1.0.0**，下载 `XStreaming-Controller-1.0.0-universal.dmg`。普通安装只需这个文件。
3. 打开映像，把 **XStreaming Controller** 拖入 **Applications**，推出映像。从「应用程序」启动控制器，先在本地预览试按 A 或拖动左右摇杆。

安装包使用本地临时签名，未经 Apple 公证。可对照[版本说明中的 SHA-256](docs/releases/v1.0.0.md) 校验文件。若 macOS 提示安全警告，请核对来源并参阅 Apple 的[在 Mac 上安全地打开 App](https://support.apple.com/zh-cn/102445)，也可[从源码构建](docs/BUILD.md)。无需关闭 Gatekeeper、SIP 或安装驱动。

## 开始和结束游戏

- **开始**　点击控制器中的「打开 XStreaming」，随后在原版中选择主机或云游戏。已有原版窗口时，先结束当前串流，再点「重新打开并连接」。原版需由控制器启动才能建立专用管道。
- **操作**　左键按住按钮，松开即释放。右键或触控板副点按可锁住按钮，再拖动摇杆。也可以打开「锁定按键」，依次左键点按多个按钮。切换应用会自动松开。
- **隐藏**　点击悬浮层的眼睛图标。通过 macOS 菜单栏的手柄图标恢复显示、打开设置或松开全部按键。
- **结束**　要把 Xbox 留给本地玩家，请在原版串流菜单选择 **「断开连接 / Disconnect」**。隐藏手柄或退出控制器会保留原版串流。

## 支持范围

| 项目 | 说明 |
| --- | --- |
| 控件 | ABXY、八向十字键、左右模拟摇杆、L3、R3、LB、RB、LT、RT、View、Menu、Xbox Guide |
| 操作 | 按住、连点、锁键组合、拖动、释放回中。单个指针一次可拖动一根摇杆，扳机为按下和松开两档 |
| 外观 | 透明度 15%–100%，大小 65%–150%，三种预设，七组控件可拖动，设置自动保存 |
| 输入 | 使用原播放器当前键盘映射，为玩家一生成 Gamepad 输入。未绑定动作没有默认键位回退 |
| 兼容性 | Apple 芯片实机和部分主机串流操作已验证。xCloud 实际会话、实体手柄和 Intel 实机尚未验证 |

## 工作原理

Swift 与 AppKit 提供非激活悬浮窗，WebKit 加载本地控件。经用户点击打开原版后，控制器使用启动时继承的匿名调试管道，在指定的串流页内存中运行随包提供的固定脚本。脚本调用原版键盘映射和 Gamepad 输入通道。原版安装文件、认证及串流连接流程保持不变。

控制器不发送系统键盘事件，不注册全局快捷键，不开启网络调试端口，无需辅助功能授权。调试管道具备执行页面代码的能力，请只运行可信版本。播放器内部接口在上游升级后可能发生变化。识别失败时控制器会停用输入。

## 开发和维护

- [独立构建、离线测试与打包](docs/BUILD.md)
- [架构和输入隔离](ARCHITECTURE.md)
- [自动检查摘要](TEST-RESULTS.txt)和[真实主机测试范围](TEST-REPORT.md)
- [上游素材许可](Resources/LICENSE-XStreaming.txt)

本项目是独立的 macOS 辅助应用。它不包含原版 XStreaming、Xbox 登录模块或云游戏服务。React、React DOM 与 Scheduler 的许可随应用分发。
