# 独立构建与离线测试

[返回首页](../README.md) · [验证记录](../TEST-REPORT.md) · [项目架构](../ARCHITECTURE.md)

## 构建环境

使用 macOS、Xcode 命令行工具、Node.js 22 和 npm 10。在仓库根目录执行以下命令。首次安装需要访问 npm 软件包或已有完整缓存。构建不需要原版客户端源码、登录令牌、真实游戏账户或主机。

```sh
npm ci
npm run typecheck
npm test
```

锁文件固定依赖。开发测试使用 `xstreaming-player@0.3.4` 的键盘驱动、手柄驱动和输入序列化代码。正式包在运行时使用已安装的原版播放器。

## 验证输入

| 命令 | 验证内容 |
| --- | --- |
| `npm test` | 映射、连续轴、快速点击、释放、合并实体输入的模拟用例、协议数据、Swift 路由与偏好、双进程匿名管道。管道测试只启动测试程序自身。 |
| `npm run test:ui` | 在独立 AppKit 和 WebKit 测试窗口内点按、拖动、调整布局和验证焦点。测试版无法查找或启动原版。面板输出的数值样本交给播放器离线回放。 |
| `npm run test:fullscreen` | 使用两个本地进程和临时全屏窗口，验证悬浮窗层级、边界和焦点。 |

界面和全屏测试需要可用的图形桌面。它们会短暂显示窗口，不会发起主机或云端串流。顺序执行构建与界面测试，避免同时写入同一输出目录。

## 生成安装包

```sh
npm run dmg
bash Scripts/verify.sh
```

`npm run dmg` 会先生成通用应用，再创建只读磁盘映像，检查挂载、应用复制、签名和架构。仅需要应用时运行 `npm run build`。结果位于 `dist/`。安装窗口的 Finder 布局已经随源码提供，正常构建无需 Python。图标由 `Scripts/icon.swift` 生成。

本地构建采用 ad-hoc 签名。签名检查只验证当前包内容的完整性，不表示已获得 Developer ID 签名或 Apple 公证。新建磁盘映像的卷元数据可能不同，请用各次发布附带的摘要校验对应文件。

## 避免重复的应用图标

图形测试可能留下 `build/XStreaming Controller QA.app`，打包会留下 `dist/XStreaming Controller.app`。这些文件均不纳入版本控制，macOS 仍可能把它们列入搜索。测试结束后退出测试程序，保留一份安装在「应用程序」中的正式版即可。可从 Finder 将本项目里的多余构建副本移到废纸篓，保留所需的 DMG。不要移除原版 XStreaming。

## 发布核对

1. 对齐 `package.json`、`Resources/Info.plist`、快速说明和版本号。核对变更记录、实测覆盖范围与限制。
2. 运行离线检查，核对最终镜像的签名、两种架构与 SHA-256。需要回放时，将 `Tests/replay.cjs` 的第一个参数指向打包后的 `Contents/Resources/stream.js`，第二个参数为界面测试生成的 `build/panel-frames.json`。
3. 从对应标签生成源码归档，检查归档中没有应用副本、开发环境、临时文件、私有端点、个人资料或认证信息。
4. 发布 DMG、源码归档和校验文件，检查附件可下载、标签指向正确提交，保留未实测项目说明。
