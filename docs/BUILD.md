# 独立构建与离线测试

[返回首页](../README.md) · [验证记录](../TEST-REPORT.md) · [项目架构](../ARCHITECTURE.md)

## 构建环境

使用 macOS、Xcode 命令行工具、Node.js 22 和 npm 10。可使用 Git 工作树，或解压 `XStreaming-Controller-1.3.2-source.zip`，进入 `XStreaming-Controller-1.3.2` 目录。在仓库根目录执行以下命令。首次安装需要访问 npm 软件包或已有完整缓存。构建不需要原版客户端源码、登录令牌、真实游戏账户或主机。

```sh
npm ci
npm run typecheck
npm test
npm run test:ui
npm run test:pages
npm run test:background
npm run test:fullscreen
```

锁文件固定依赖。开发测试使用 `xstreaming-player@0.3.4` 的键盘驱动、手柄驱动和输入序列化代码。正式包在运行时使用已安装的原版播放器。

## 验证输入

| 命令 | 验证内容 |
| --- | --- |
| `npm test` | 映射、连续轴、快速点击、释放、合并实体输入的模拟用例、协议数据、Swift 路由与偏好、双进程匿名管道和一次性同用户 Unix 套接字。管道测试只启动测试程序自身。另测原版启动后的被动等待、退出保护、模拟输入源、恢复子进程和命名剪贴板。账号测试用内存绘制的模拟菜单和登录页验证 Vision，覆盖不同账号数量、访客、动画、失焦和错误提示。另测主机白名单隔离、完整 ID、账号重排、同名后缀、两次点击与超时、直接移除和旧版请求拒绝、移除后返回设置或主页的复核、设置焦点和中英文文字识别、进度顺序与计数、兼容旧脚本及双进程通信。 |
| `npm run test:ui` | 在独立 AppKit 和 WebKit 测试窗口内点按、拖动、调整布局和验证焦点、取消导航以及原生登录码浮窗的清除。测试版无法查找或启动原版。面板输出的数值样本交给播放器离线回放。 |
| `npm run test:pages` | 在离线 WebKit 中加载 React 测试页面和生成的视频。确认手动打开时列表不触发操作，显式命令只启动唯一选定的主机且不会触发云游戏或更改偏好，并检查原版操作栏显示与隐藏时均可请求普通断开，对比遮罩下的像素，验证真实视频三色连拍、1080p 大图分片和缺帧重试。还会用动态生成的虚构登录页串联编译后的播放器桥、Vision 和独立命名剪贴板。只读检测到当前已使用微信输入法时，额外以独立剪贴板走完等待流程。 |
| `npm run test:background` | 测试主程序在失焦时完成模拟主机启动、Vision 识别与独立剪贴板交付。将 `XSC_ELECTRON` 指向本地开发用 Electron 可执行文件可额外验证无焦点和隐藏窗口。该命令自行生成并检查离线测试页面，无需先运行 `test:pages`。即使 Electron 返回零退出码，也必须看到最终检查通过的记录。 |
| `npm run test:fullscreen` | 使用两个本地进程和临时全屏窗口，验证悬浮窗层级、边界和焦点。 |

界面和全屏测试需要可用的图形桌面。它们会短暂显示窗口，不会发起主机或云端串流。首次执行时系统可能需要准备 Vision 语言模型。顺序执行构建与界面测试，避免同时写入同一输出目录。

可选地把环境变量 `XSC_WIDGET_MODULES` 指向已安装 HeroUI Button 和 React 的本地 node_modules，界面集成测试将用真实 HeroUI 按钮。若设置 `XSC_TEST_ASSETS` 为已签名应用的 Contents/Resources 目录，可直接测试打包后的脚本。两项仅供测试脚本使用，成品不读取这些参数。自动化测试不会切换真实输入源或写入通用剪贴板。

## 生成安装包

```sh
npm run dmg
bash Scripts/verify.sh
```

`npm run dmg` 会先生成通用应用，再创建只读磁盘映像，检查挂载、应用复制、签名和架构。仅需要应用时运行 `npm run build`。结果位于 `dist/`。安装窗口的 Finder 布局已经随源码提供，正常构建无需 Python。图标由 `Scripts/icon.swift` 生成。

本地构建采用 ad-hoc 签名。签名检查只验证当前包内容的完整性，不表示已获得 Developer ID 签名或 Apple 公证。新建磁盘映像的卷元数据可能不同，请用各次发布附带的摘要校验对应文件。

## 避免重复的应用图标

图形测试退出时自动注销并清理生成的 QA 应用。打包会留下 `dist/XStreaming Controller.app`。这些文件均不纳入版本控制，macOS 仍可能把它们列入搜索。如需长期安装，保留一份安装在「应用程序」中的正式版即可。可从 Finder 将本项目里的多余构建副本移到废纸篓，保留所需的 DMG。不要移除原版 XStreaming。

## 发布核对

1. 对齐 `package.json`、`Resources/Info.plist`、快速说明和版本号。核对变更记录、实测覆盖范围与限制。
2. 运行离线检查，核对最终镜像的签名、两种架构与 SHA-256。需要回放时，将 `Tests/replay.cjs` 的第一个参数指向打包后的 `Contents/Resources/stream.js`，第二个参数为界面测试生成的 `build/panel-frames.json`。
3. 从对应标签生成源码归档，检查归档中没有应用副本、开发环境、临时文件、私有端点、个人资料或认证信息。
4. 发布 DMG、源码归档和校验文件，检查附件可下载、标签指向正确提交，保留未实测项目说明。

## 可选的 Floorp 集成

手动获取登录码所需的全部代码均在控制器中。构建、测试与手动使用不需要 Python、Bot 凭证或任何配对文件。另行部署私人 Bot 时请参阅 [Floorp 接入](FLOORP.md)。
