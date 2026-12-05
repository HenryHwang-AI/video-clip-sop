# macOS 应用

在 Apple 芯片的 Mac 上双击打开现有工作台。窗口里的页面就是 `3-工具/工作台/`，不是另一套产品。

原作者：[呆胶布](https://daijiaobu.com/)（[CrazyGoudanli](https://github.com/CrazyGoudanli)）。本目录只是这个 SOP 的 Mac 入口，许可仍是仓库根目录的 [MIT](../LICENSE)。

## 构建

只能在 **Apple 芯片 Mac** 上构建。需要 Xcode 命令行工具（里面有 `swiftc`）。Linux 和其他系统做不出这个 `.app`。

在仓库根目录：

```sh
xcode-select --install
zsh 3-工具/脚本/build_mac_app.sh
```

产物：

```text
dist/视频剪辑SOP.app
```

`dist/` 已在 `.gitignore` 里。应用包内的 `project-root` 写着你这台电脑上的项目路径，不要提交。

脚本会：

1. 编译 `macos/WorkbenchApp/main.swift`（只出 `arm64`，系统要求 macOS 12 及以上）
2. 做本机临时签名（ad-hoc，`codesign -`）
3. 尽量生成图标

## 安装和打开

1. 双击 `dist/视频剪辑SOP.app`。
2. 也可以把这个文件拖到「应用程序」或 Dock。拖走之后，它仍然打开**构建时那一份项目**；若项目搬家了，再打开时按提示重新选文件夹。
3. 若系统说「无法打开」或「已损坏」：在访达中**右键应用 → 打开**，或到「系统设置 → 隐私与安全性」里允许。这是因为没有 Apple 公证，不是应用坏了。
4. 换一台 Mac 使用时，在那台 Mac 上重新运行构建脚本。不要把别人机器上编出来的 `.app` 拷来拷去当安装包。

## 它做什么

- 在自己的窗口里打开 `http://127.0.0.1:<端口>/`（端口来自 `配置.json` 的「工作台端口」，默认 8765）。
- 启动参数固定为 `--bind 127.0.0.1 --no-open`。即使配置里开了「工作台局域网」，**这个应用也不会听 `0.0.0.0`**。
- 命令行直接跑 `python3 3-工具/工作台/server.py` 时，原有行为不变（包括你显式加上局域网参数的情况）。
- 关掉窗口，会停止**本应用自己启动**的服务。终端里已经开着的工作台，应用只是连上去用，退出时不关。
- 若上次是这个应用启动的、窗口被强制退出后服务还在，下次打开会把它认回来，这次关掉窗口时会把它停掉。
- 网页只允许留在 `127.0.0.1` / `localhost`。别的链接交给系统浏览器。

## 第一次打开

还没有 `配置.json`、文件夹或数据库时，会先出现中文说明，而不是静默失败。

请按仓库里的 [`启动问卷.md`](../启动问卷.md) 生成 `配置.json`（让 AI 问你，或自己复制 `配置模板.json`）。不要把密钥、Cookie、账号写进去。应用不会替你写这个文件。

然后在项目根目录运行：

```sh
python3 3-工具/check_env.py --fix
```

窗口里的「运行 check_env.py --fix」做的是同一件事：只建还缺的文件夹和空数据库。标成「用户」的项（ChatCut、驱动 AI 登录、ego lite、平台登录）仍要你自己做。

下面这些**不在应用里**，缺了也能打开工作台，但剪辑或发布还做不了：

| 还要单独准备 | 说明 |
|---|---|
| ChatCut | 剪辑，需你安装并登录 |
| 驱动 AI | Claude Code / Codex / Cursor CLI / Pi |
| ffmpeg、uv | `check_env.py` 会告诉你怎么装 |
| ego lite | 定时发布用的浏览器，登录由你完成 |

人工关卡（挑选、看片、授权发布、同意改标准）仍在工作台里由你点。发布只定时，没有「立即发布」。

## 日志

服务输出在：

```text
~/Library/Logs/视频剪辑SOP/workbench.log
```

你选过的项目路径在：

```text
~/Library/Application Support/视频剪辑SOP/project-path
```

这两处都在你的个人目录，不在仓库里。

## 升级之后要不要重建

`safe_upgrade.sh` 会更新脚本和页面，但不会覆盖你的 `配置.json`、`2-标准/`、`学习/`、数据库和 `参考/`。

应用每次启动都去读项目里的 `3-工具/工作台/server.py` 和 `3-工具/mac应用/launcher.py`。页面和检查逻辑更新后，**不用**为了这些重新构建。只有 `macos/WorkbenchApp/main.swift` 改了，才需要再跑一次 `build_mac_app.sh`。

## 构建不了时

| 现象 | 处理 |
|---|---|
| 提示需要 Mac / Apple 芯片 | 换到 Apple 芯片的 Mac 上构建 |
| 找不到 swiftc | `xcode-select --install`，装完重跑脚本 |
| 右键打开仍被拦截 | 这是公证限制。自己的机器上构建并右键打开即可；本仓库不提供已公证的安装包 |
| 打开后说没有 python3 | 装好命令行工具，确认 `python3` 至少是 3.9 |
| 端口被占用 | 关掉另一个占用该端口的程序，或只在 `配置.json` 里改「工作台端口」 |

检查逻辑可以单独跑（不打开窗口）：

```sh
python3 3-工具/mac应用/launcher.py check
python3 3-工具/mac应用/test_launcher.py
```
