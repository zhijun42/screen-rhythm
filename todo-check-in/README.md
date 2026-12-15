# Todo Check-in

每天按本机时间在 16:30–16:50 之间随机选一个时刻，用全屏遮罩问「今天的 Todo 进度怎么样了？」。在两行高的输入框键入进度后，点击「确认」保存并关闭遮罩。文字会自动换行，也可按回车另起一行。输入框禁用粘贴和拖入文本，纯空白不会启用按钮。同一天重启程序会保留抽中的时间和确认状态。

如果电脑在抽中的时刻休眠，且在 16:50 前醒来，提醒会在唤醒后显示。错过整段可提醒时间则跳过当天。

程序在后台运行时，按全局快捷键 `⌘ \` 可随时手动弹出提醒。手动确认后，当天的随机提醒仍会照常触发。

## 历史记录

点击「历史记录」可以查看每次确认的日期、时间和全文，最新记录在末尾。定时提醒和手动打开的 Check-in 都会保存，同一天可以有多条记录。

每次确认都向本机的 `~/Library/Application Support/Screen Rhythm/Todo Check-in/History.txt` 追加一条记录。可以直接用编辑器打开这份 UTF-8 文本文件。升级后，旧 JSON 记录会在首次创建 `History.txt` 时按时间顺序导入。

## 编译与预览

在本目录运行以下命令。预览会立即弹出提醒，点击确认后结束。预览输入不会写入历史记录。

```sh
swiftc -target "$(uname -m)-apple-macosx13.0" -O todo_check_in.swift -o todo_check_in
./todo_check_in --preview
```

## 登录后自动启动

编译后在本目录执行。如果已经加载过同名任务，先执行下面的停用命令。

```sh
mkdir -p "$HOME/Library/LaunchAgents"
agent="$HOME/Library/LaunchAgents/com.zhijun.todo_check_in.plist"
cp extras/com.zhijun.todo_check_in.plist "$agent"
plutil -replace ProgramArguments.0 -string "$PWD/todo_check_in" "$agent"
launchctl bootstrap "gui/$(id -u)" "$agent"
```

停用本次登录的提醒可运行 `launchctl bootout "gui/$(id -u)/com.zhijun.todo_check_in"`。要取消登录启动，也可将该 plist 移出 `~/Library/LaunchAgents`。
