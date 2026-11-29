# taotan.apptime

Omarchy / Quickshell 插件：记录每个应用的使用时长，在 bar 上显示，并在每天 22:00 启动宵禁锁屏。家长可通过单独密码临时放行到次日早上。

## 功能

- bar 图标显示今日总时长；点击弹出面板。
- 面板可切换「今日 / 本周 / 总时长」，按应用排序列出使用时间和占比。
- 每分钟采样焦点窗口（Hyprland `hyprctl activewindow -j`），按天写入 `~/.local/state/taotan.apptime/usage.json`，保留最近 60 天。
- 22:00–07:00（可配置）自动调用 `omarchy-system-lock` 锁屏。解锁后默认 60 秒内会重新锁上；家长输入密码后放行至 07:00。
- 家长密码使用 PBKDF2-HMAC-SHA256 + 随机盐保存，不保存明文。面板输入密码时通过 stdin 传递，不进入进程列表。

## 安装 / 启用

```sh
git clone https://github.com/zhaoyul/omarchy.apptime.git \
  ~/.config/omarchy/plugins/taotan.apptime

omarchy-shell shell rescanPlugins
```

启用到 bar：

```sh
omarchy plugin enable taotan.apptime right --after omarchy.monitor
```

若未自动加载，执行：

```sh
omarchy-shell shell rescanPlugins
omarchy restart shell
```

## 家长密码

初始密码为 **202612**（写在本公开仓库中，任何人可见）。安装后请立刻进入面板用「修改密码」改成自己的密码。

密码也可以完全在界面里设置/修改：

- 未设置时，面板宵禁卡片里点「设置密码」，输入两次新密码并保存。
- 已设置时，点「修改密码」，先通过密码验证进入编辑界面，再输入新密码、确认新密码后保存。修改必须先验证当前密码，避免别人直接覆盖。

终端方式仍然可用（输入不回显）：

```sh
python3 ~/.config/omarchy/plugins/taotan.apptime/app_time.py set-password
```

密码只保存加盐哈希到 `~/.local/state/taotan.apptime/config.json`，权限为 `600`，不保存明文。

修改宵禁时间（命令行方式也会要求输入同一个家长密码）：

```sh
python3 ~/.config/omarchy/plugins/taotan.apptime/app_time.py config --start 22 --end 7
```

面板里也可以改：点宵禁卡片中的「修改时间」，先输入家长密码进入编辑界面，再填开始/结束小时并保存。

## 使用方式

- 点击 bar 上的 `󰥔` 图标打开面板。
- 用「今日 / 本周 / 总时长」切换统计范围；面板里也能看到当前宵禁状态。
- 宵禁期间解锁屏幕后，在面板的密码框输入家长密码并点「解锁」，即可使用到次日早上。
- 点「修改时间」或「修改密码」时，会先要求输入家长密码；验证通过后才展开编辑界面。编辑时间时填开始/结束小时并点「保存」，后台最多 15 秒后生效。
- 手动查看报告：

```sh
python3 ~/.config/omarchy/plugins/taotan.apptime/app_time.py report day
python3 ~/.config/omarchy/plugins/taotan.apptime/app_time.py report week
python3 ~/.config/omarchy/plugins/taotan.apptime/app_time.py report all
```

## 统计口径与误差

- 归属依据：每秒读取 `hyprctl activewindow -j` 的 `class`（WM_CLASS，必要时回退到 `initialClass`），把这一秒记给**当时有焦点的窗口**。不是按进程名，也不是按窗口标题。
- 名称：`foot`/`alacritty`/`kitty`/`ghostty` 统一显示为「Terminal」；其余按 `class` 做映射和美化。同一 class 的多个窗口会合并。
- 不计入：锁屏、没有焦点窗口（桌面/总览）、`rofi`、Quickshell 面板等覆盖层。空 class 的时间会被直接丢弃，不会记成 `unknown`。
- 误差：窗口切换时最多约 1 秒会归给切换前或切换后的应用；系统休眠/进程被卡顿时，单次采样最多记 5 秒，会少算。每 10 秒写盘一次，异常退出最多丢 10 秒。
- 多显示器：Hyprland 只有「当前焦点窗口」的概念，另一块屏幕上没有焦点的应用不会被记录。
- 后台运行的应用（如音乐播放器）不算时间；窗口有焦点但人在发呆仍会算作该应用的使用时间。
- 「总时长」实际是**最近保留的 60 天**（超过 60 天的记录会被清理），不是安装以来的永久累计。

## 重要：这不是安全边界

插件运行在用户自己的会话里，懂技术的孩子仍可以停用插件、结束进程、切换到 TTY，或从 Live USB 启动。它适合「提醒 + 日常约束」，不适合作为真正的家长控制安全机制。真正的强制需要独立的用户账户、root 权限的定时器和固件/系统密码隔离。

同时，系统锁屏本身仍使用 Omarchy 的 PAM 登录密码。家长密码只是本插件的「放行开关」：如果孩子知道系统密码，可以解锁屏幕，但在输入家长密码前，插件会在约 60 秒后重新锁屏。

## 文件

- `manifest.json` — 插件声明（service + bar-widget）
- `Service.qml` — 后台采样进程 + 宵禁检查（每 15 秒）
- `Panel.qml` — bar 图标、统计面板、家长密码输入
- `app_time.py` — 采样、统计、密码哈希与宵禁状态
- `i18n/` — 英文与简体中文字符串
