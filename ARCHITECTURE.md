# 输入路径与安全边界

[返回首页](README.md) · [使用指南](docs/USAGE.md) · [测试报告](TEST-REPORT.md)

鼠标或触控板 → 非激活悬浮窗 → 动作与幅度校验 → 本地匿名管道 → 指定的串流页面 → 原版键盘映射与 Gamepad 输入通道。

## 上游依据

- 对照 [XStreaming Desktop 源码](https://github.com/Geocld/XStreamingDesktop/tree/71a4fe212635644a81673422b638aacffcfbc668)。串流页创建 xStreamingPlayer 时将 `settings.input_mousekeyboard_maping` 传给 `input_mousekeyboard_config`，保留 `input_legacykeyboard`。原版的 `input_touch` 和 `ui_touchenabled` 均未改动。键位以当前播放器的实际配置为准。
- 对照 [Android XStreaming 源码](https://github.com/Geocld/XStreaming/tree/74f91a9678f06902172a7a78572674da29a6c8c4)。`NativeTouchOverlay` 处理视频区域的触点坐标，`PortraitVirtualGamepad`、`VirtualGamepad`、`DPadView` 和摇杆组件提供布局及交互参考。Mac 版使用 AppKit、React 与 Pointer Events，未移植 React Native 的触摸输入协议。
- 离线测试使用 npm 中的 `xstreaming-player@0.3.4`。打包时把播放器类型和测试程序排除在应用之外，实际游戏使用原版运行中的播放器。

## 从鼠标到游戏

1. `Sources/Windows.swift` 建立透明、不激活、不接管键盘焦点的 NSPanel。WebKit 报告控件区域，面板根据鼠标位置更新穿透状态，拖动时保留捕获。在其他应用的原生全屏空间中使用 AppKit 的 [canJoinAllApplications](https://developer.apple.com/documentation/appkit/nswindow/collectionbehavior-swift.struct/canjoinallapplications) 和全屏辅助窗口行为。
2. `Web/components/VirtualGamepad.tsx` 将鼠标的按下、移动、释放、取消和捕获丢失交给 `gamepadContacts.ts`。普通按键、锁定按钮与摇杆都有独立状态。摇杆使用 6% 圆形死区，幅度归一化至 0 到 1。预览只显示当前数值。
3. `Sources/AppDelegate.swift` 和 `StreamLink.swift` 核对消息来源、会话代次、前台进程与可见性，接受 17 个按钮和 8 个带方向的轴动作。仅允许有限数字。拒绝布尔值、未知动作、非法幅度和同轴矛盾方向。设置页没有游戏输入入口。
4. `Sources/PrivatePipe.swift` 用 `posix_spawn` 启动安装目录中原有的 XStreaming，匿名管道使用继承的文件描述符。仅识别固定安装位置、包标识 `com.Geocld.xstreaming`、可执行文件路径与本次子进程 PID。这里检查的是进程及路径，无法代替对原版发布者身份的验证。安装的原版须由用户信任。
5. 原版的 Chromium 调试管道具备执行页面代码的能力。控制器自身仅查询页面目标并选择唯一符合条件的本地串流页。允许的语言标识为 en、zh、zht、pt、jp。没有可配置的浏览器地址、PID、命令行脚本、网络调试端口或用户脚本输入框。目标枚举中的 URL 仅用于内存判断，不保存查询参数。
6. `Web/stream.ts` 在串流主页面再次确认路由，从 `videoHolder` 附近的 React 状态定位已经连接的播放器。检查 WebRTC 状态、输入通道、焦点、指针锁和文字输入。固定脚本返回私有对象，只提供状态、施加动作、释放和销毁方法，不向页面全局变量公开控制入口。
7. `Web/lib/virtualKeyboard.ts` 从 `_keyboardDriver._mouseKeyboardConfig` 反查按键。直接对同一键盘驱动调用 `onKeyDown({key})` 和 `onKeyUp({key})`。传入的是普通对象。没有创建或派发 DOM 键盘事件，也没有发出 macOS 键盘事件。轴方向由原版映射确定，幅度来自摇杆。映射或驱动状态对象变化时，先释放旧状态再等待重新识别。
8. `Web/lib/playerBridge.ts` 调用原版的 `requestStates`、`mergeState` 和 `queueGamepadState`。每个输入变化生成独立快照，确保快于轮询的点击仍有按下和松开两帧。Web 版沿用原轮询和二人模式。Native 模式只在有虚拟输入的期间使用原版虚拟按键标志，将已有的 `gpState` 快照与映射输入合并，松开即恢复。没有替换原版函数、原型或游戏协议。

## 安全和释放

| 条件 | 行为 |
| --- | --- |
| 鼠标松开、移出普通按钮、取消捕获 | 移除对应指针。摇杆回中，主动锁定的按钮保留至解锁。 |
| 失焦、切换应用、睡眠、关闭、隐藏或串流失效 | 主进程或渲染页释放控制器持有的输入。重新显示时不沿用旧锁键。 |
| 映射更改、驱动报错、页面替换 | 清理当前实例中由控制器修改的字段，保留既有实体键盘输入。不会通过旧键位释放新动作。 |
| 断开控制器或消息丢失 | 正常退出主动清理并分离，关闭管道前最多等待 250 毫秒排空写入。空闲心跳重申中立状态。渲染页心跳超时阈值为 1.2 秒，面板心跳超时阈值为 1.5 秒。实际执行受事件循环调度影响。 |
| 原版已在运行 | 不附加到外部实例。明确确认重开后才会请求原版正常退出。原版未退出时不强制结束。 |

控制器仅在本地 WebKit 加载自带资源，使用非持久网站存储和禁止联网的内容安全策略。用户偏好仅存入控制器自己的 UserDefaults。只在原版串流页监听真实键盘事件以处理同一动作的重叠，按键内容不写日志、不经管道发送。管道可返回玩家当前的键位配置以提示绑定。不读取登录凭据，不给 Finder、浏览器或系统发送按键，不使用全局输入监听或辅助功能。

退出控制器不会结束原版游戏会话。原版进程内的备用管道文件描述符随原版退出而关闭，避免控制器退出时 Chromium 同时结束原版。重新连接控制器需要从控制器重新启动原版。

## 兼容范围

当前验证对象是原版 1.13.0。调试管道、React 组件结构和播放器内部字段都可能在升级后变化。路径或播放器无法确认时停用输入，不尝试系统按键或驱动。若操作系统、播放器主线程或网络长时间完全挂起，无法保证即时送达释放帧。控制器不负责账号授权、主机唤醒、网络连接、游戏权限及串流质量。
