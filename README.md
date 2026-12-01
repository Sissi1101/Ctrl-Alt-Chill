# MY Reminder

> 给长时间坐着办公的人一个及时的休息提醒。

基于 [Adabuli 的 Ctrl-Alt-Chill](https://github.com/Adabuli/Ctrl-Alt-Chill) 继续开发。

## v8.3.2 · Tauri 便携 ZIP

下载 **MY-Reminder-v8.3.2-windows-x64.zip**，将整个文件夹解压到可写目录，然后双击 **MY Reminder.exe**。Windows 10/11 x64 需要系统的 WebView2 Evergreen 运行时。请将 `runtime` 文件夹和 EXE 放在同一目录。

Tauri/Rust 应用负责设置窗口、托盘和定时。独立的 Windows 运行组件负责本地起身检测和联网内容，姿态模型随 ZIP 单独提供。原有的 `config.json`、`wallpapers` 和 `videos` 可以复制到新版 EXE 所在目录。

- 收起到托盘时会关闭设置窗口，避免留下空白框。双击托盘图标或再次双击 EXE 可重新打开设置。
- Windows 设为「扩展」时，休息会在所有已连接的屏幕全屏显示，各屏共享倒计时。可在任一屏结束休息，所有休息窗口会一起关闭。
- 开启摄像头时，确认起身后开始计时，可以离开镜头。检测到重新坐下就暂停，再起身后从剩余时间继续。摄像头在本次休息结束后关闭，画面只在本机内存处理。

## v8.2.4 · 墨笔鱼形图标

下载 **MY Reminder.exe** 即可在 Windows 10 / 11 上使用。程序使用 Windows 自带的 .NET Framework 和 Windows PowerShell 5.1，界面资源已装进 EXE。

1. 把 EXE 放在可写入的固定目录，例如 `文档\MY Reminder`。双击打开设置。
2. 点击 **启动提醒** 保存并开始计时。配置窗口收起到右下角托盘，任务栏没有程序按钮。
3. 双击托盘里的 MY 鱼形图标，或再次双击 EXE，即可打开设置。图标可能在托盘的 `^` 菜单里。

设置和提醒采用暖米白、青瓷绿和淡茶褐，休息界面采用深青色。支持系统亚克力效果的 Windows 11 会模糊设置和提醒窗口背后的内容。其余环境使用程序内的渐变背景。

- **联网语录**默认开启。每次提醒或手动休息时，轮换关键词搜索反内卷、准点下班和安心休息相关的中文网页，筛选符合主题与长度的原句，并避开近期显示过的结果。语录下方显示来源网站，鼠标移到出处上可查看原网址。搜索中、离线或搜索结果没有合适的句子时显示本地语录。可在「语录与动作」关闭联网。设置页的「工作是老板的，身体是自己的」固定显示在下次提醒时间上方。[Exa 网页搜索](https://exa.ai/mcp)
- **联网放松指引**默认开启。没有跟练视频时，从英国 HSE 和美国 NIH 的指南匹配适合在办公室做的动作，轮换显示中文提示和出处。成功后，超过 6 小时会在下一次显示放松动作时重新检查资料。也可在「语录与动作」关闭联网，或编辑离线时使用的本地动作。[HSE 屏幕工作休息指南](https://www.hse.gov.uk/contact/faqs/vdubreaks.htm) · [NIH 工位伸展指南](https://ors.od.nih.gov/sr/ds/HealthAndWellness/Ergonomics/Pages/exercises.aspx)
- **摄像头起身确认**默认开启，可在「休息方式」关闭。「上半身（办公桌）」会先记下平常的坐姿位置，再根据肩膀上移检测起身。站起时头部可以出画，起身后可以直接离开去接水。还可选「全身（侧面）」，从侧面检查肩、髋、膝和脚踝。要试用，从托盘右键选择「现在就休息」。
- 起身确认使用 EXE 内的 [MoveNet 姿态模型](https://www.tensorflow.org/hub/tutorials/movenet)，只在确认时打开摄像头。画面在本机内存处理，程序不访问麦克风，也不保存或上传画面。确认、跳过、超时或退出后会释放摄像头。
- 起身确认需要 Windows 10 1809 或更新版本及可用摄像头。镜头角度、遮挡和光线会影响识别。可手动跳过检测，或按 Esc 结束本次休息。「预览休息」不会开启摄像头。

从旧版升级时，先退出托盘中的旧版，再把 EXE 放到旧版所在目录。新版读取同目录的 `config.json`、`wallpapers` 和 `videos`。旧配置里的摄像头开关优先，可在「休息方式」重新设置。已启用开机启动时，点「启动提醒」或按 `Ctrl + S` 可将旧快捷方式换成新版。

## ✨ 功能

| 功能 | 说明 |
|---|---|
| ⏰ 定时提醒 | 默认工作日 9:00–18:00 每小时一次，午休 11:30–13:00 自动跳过 |
| 🙅 不强制 | 推迟 10 / 30 分钟、跳过本次，**次数不限**，重要会议随便推 |
| 🖥️ 全屏休息 | 随机壁纸、语录和倒计时，多屏幕同时生效 |
| 🏃 视频跟练 | `videos` 文件夹放视频，休息时自动播放（默认静音） |
| 🆘 有急事 | 休息界面点击「提前结束休息」或按 `Esc` 返回工作 |
| 🙈 共享屏幕不尴尬 | 开会共享屏幕 / 录屏时，别人看不到提醒和休息界面 |
| 💤 人不在不打扰 | 到点时已离开电脑一段时间，自动跳过 |
| 🔇 全程静音 | 不打扰同事 |
| ⚙️ 设置窗口 | 双击托盘里的 MY 鱼形图标，或直接双击 EXE |

**托盘菜单（右键）：** 下次提醒时间 · 现在就休息 · 暂停提醒 1 小时 · 设置… · 打开程序文件夹 · 退出

## ⚙️ 设置窗口

| 页面 | 能改什么 |
|---|---|
| 提醒时间 | 上下班时间、提醒间隔、午休时段、哪几天提醒。顶部实时显示每天的提醒时间 |
| 休息方式 | 摄像头起身确认与取景模式、休息时长、弹窗倒计时、空闲时跳过、共享屏幕隐藏、开机自动启动 |
| 语录与动作 | 联网语录和联网放松指引开关、本地语录和本地动作 |
| 壁纸与视频 | 打开壁纸 / 视频文件夹、是否用 Windows 自带壁纸、视频是否静音 |

「预览休息」可以使用当前设置预览 15 秒。点击「启动提醒」保存并启动，按 `Ctrl + S` 可以单独保存。启动后重新打开设置，点击「保存并收起」应用修改。

修改后关闭窗口，会询问是否放弃修改；选择「继续编辑」可以回到原来的草稿。

## ❓ 常见问题

- **找不到托盘图标？** 点一下右下角的 `^`，也可以再次双击 EXE 打开设置。
- **设置保存失败？** 请把 EXE 放到自己可写入的目录，例如「文档」，然后重试。
- **视频放不出来？** 建议用 H.264 编码的 MP4 文件。播放失败会切换到放松动作。
- **办公桌模式没检测到起身？** 开始时先按平常的位置坐好，看到「坐姿参照已记录，请起身」后再站起来。镜头需要捕捉到一段实际的上移动作，单纯离开画面时可以用「跳过检测，开始休息」。
- **出错了？** 看程序文件夹里的 `ctrlaltchill.log`。

## 开发与打包

通过 Rust 的 Windows MSVC 工具链、Microsoft C++ Build Tools 和 Windows SDK 构建 Tauri 版。安装构建依赖后，在 x64 开发者终端中运行以下命令。

```powershell
powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File .\tools\Build-Tauri.ps1
```

ZIP 输出到 `dist\v8.3.2`。构建同时验证随包的姿态模型能够在本机进行推理。

在项目目录中运行 WPF 检查，验证页面切换、表单校验、草稿保存、启动和托盘状态。检查同时生成界面预览图。

```powershell
powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File .\tools\Test-Ui.ps1
```

检查使用独立的临时配置，渲染图默认输出到 `dist\preview`。

以下检查验证姿态转换、模型读帧和联网内容解析。加 `-Online` 还会实际请求语录和放松指引的数据源。这些检查不会打开摄像头。

```powershell
powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File .\tools\Test-Services.ps1
```

使用 Windows PowerShell 5.1 构建可上传到本仓库 GitHub Releases 的便携程序。

```powershell
powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File .\tools\Build-Release.ps1
```

输出为 `dist\MY Reminder.exe`。程序、界面、姿态模型和许可证都在 EXE 内。项目代码使用 MIT 许可证，模型另按 [Apache 2.0](./assets/Apache-2.0.txt) 分发，[来源及版本](./assets/MoveNet.NOTICE.txt)随包提供。

Body guidance contains public sector information published by the Health and Safety Executive and licensed under the [Open Government Licence](https://www.nationalarchives.gov.uk/doc/open-government-licence/version/3/).

> 动作建议仅供日常放松，如有不适请停止；颈椎、腰椎有问题的同事请以医生建议为准。
>
> *工作是老板的，身体是自己的。*
