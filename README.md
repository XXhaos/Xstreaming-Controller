# XStreaming Controller

在 Mac 上用鼠标或触控板操作 Xbox。这个独立应用提供半透明虚拟手柄、原版应用启动入口和纯游戏画面截屏。只打开控制器会进入本地预览，不会连接 Xbox。

**v1.1.0** · macOS 13 及以上 · Apple 芯片与 Intel 通用包 · 兼容目标为原版 XStreaming 1.13.0

[版本说明](docs/releases/v1.1.0.md) · [使用指南](docs/USAGE.md) · [输入与隐私](ARCHITECTURE.md) · [测试报告](TEST-REPORT.md) · [修改记录](CHANGELOG.md)

![控制器预览，顶部依次为眼睛、截屏和关闭，右上角为打开 XStreaming](docs/images/controller-preview.png)

## 安装

1. 保留 [XStreaming Desktop](https://github.com/Geocld/XStreamingDesktop/releases)，确认 `XStreaming.app` 位于系统或个人的「应用程序」文件夹。
2. 打开 `XStreaming-Controller-1.1.0-universal.dmg`，把 **XStreaming Controller** 拖入 **Applications**，然后推出磁盘映像。升级时先退出旧版控制器，只替换同名控制器。
3. 在控制器的设置页试按 A 或拖动左右摇杆。预览不会发送游戏输入，截屏和关闭仅在真实串流中可用。

本包使用本地临时签名，未获 Apple 公证。请核对[安装包校验值](docs/releases/v1.1.0.md)。若系统拦截，请核实来源并参阅 Apple 的[在 Mac 上安全地打开 App](https://support.apple.com/zh-cn/102445)，也可[从源码构建](docs/BUILD.md)。无需关闭 Gatekeeper 或 SIP。

## 开始游戏

- 点击 **打开 XStreaming** 启动原版，然后在原版中选择主机或 xCloud。原版已由控制器打开时，按钮会显示「切回 XStreaming」。
- 控制器不代点「开始串流」，也不切换列表。原版自身的自动连接设置保持不变。
- 原版若已独立运行，请先结束正在进行的会话。确认重新打开后，控制器才能建立专用管道。

## 顶部工具栏

| 控件 | 怎么用 |
| --- | --- |
| 眼睛 | 单击收起手柄，再点原位显示。工具栏在串流前台保持可用，显示状态会保存。 |
| 截屏 | 确认微信输入法已激活后，只取视频画面并复制到剪贴板。约等 3 秒，再恢复原输入源。没有图片文件。 |
| 关闭 | 在 3 秒内点击两次。第一次显示「确认关闭」。第二次断开串流，确认返回原版列表后退出 XStreaming。Xbox 主机和控制器继续运行。 |

截屏前需要在 macOS 中启用微信输入法。切换或确认失败会取消截屏。图片会替换通用剪贴板内容，控制器无法确认手机是否已接收。详见[截屏流程与失败处理](docs/USAGE.md#微信输入法与截屏)。

## 手柄与输入

左键按住按钮、松开释放，连续拖动摇杆可控制方向和幅度。手柄包含 ABXY、八向十字键、双摇杆、L3、R3、LB、RB、LT、RT、View、Menu 和 Guide。已移除锁定模式与右键锁键。单个指针一次可拖动一根摇杆，原键盘或实体手柄仍可配合使用。

设置支持 15%–100% 透明度、65%–150% 大小、三种位置预设和七组可拖动控件。使用原播放器当前映射，未绑定的按键不会自动改用默认键位。

## 工作原理与验证范围

非激活 AppKit 悬浮窗加载本地 WebKit 界面。控制器通过启动时继承的匿名调试管道，在原版的指定页面运行随包固定脚本，复用原版按键映射和 Gamepad 通道。不会发送系统键盘事件、注册全局快捷键、开启网络调试端口或安装驱动。截屏按需使用系统输入源和通用剪贴板，无需屏幕录制权限。

管道具备执行页面代码的能力，请只使用可信版本。原版的内部组件可能随版本更新而变化。v1.1.0 使用离线模拟、真实 WebKit 视频帧与独立测试剪贴板验证。没有重新连接主机或 xCloud，也没有验证手机端同步回执。

[构建与测试](docs/BUILD.md) · [验证摘要](TEST-RESULTS.txt) · [上游图标许可](Resources/LICENSE-XStreaming.txt)

本项目不包含原版客户端、Xbox 登录模块或云游戏服务。React、React DOM 与 Scheduler 的许可随应用分发。
