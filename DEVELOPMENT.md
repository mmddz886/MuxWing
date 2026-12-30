# MuxWing 2.0.0 开发与构建说明

使用已打包的应用请看[下载与安装](README.md)。

## 构建

推荐使用 Flutter 3.44.9 / Dart 3.12.2。进入本目录运行命令。两个脚本都会执行依赖解析、Dart 静态检查和 Flutter 测试。

### macOS

使用 macOS 14 或更新版本及 Xcode，执行 `bash build_macos.sh`。产物在 dist/MuxWing-macOS.zip，本地临时签名，未公证。构建完成后可执行以下命令打开隔离预览，运行前请先完全退出切换器。

```sh
open -n "build/macos/Build/Products/Release/MuxWing.app" --args --preview
```

macOS 侧栏沿用原版的 Swift 窗口动画。左栏宽 516 点，侧栏宽 397 点，完整展开和收起的目标时长分别为 255 和 205 毫秒。开启系统“减弱动态效果”后直接切换。要检查动画，可以在终端运行以下命令，再点击“新增配置”、按 Esc 或在收起途中点击“导入聊天”。这个预览会额外创建三条临时图片配置，方便检查连续点击和状态刷新时图标是否稳定。首次展开期间连续点击“新增配置”只会触发一次展开。按 Esc 可以立即反向收起。预览日志中的 prepare 表示表单提交首帧所需的时间，motion 表示窗口动画耗时，maxGap 表示相邻窗口更新的最长间隔，focusFrame 表示请求输入焦点到下一帧提交的时间。以上时间单位为毫秒。stage 是 Flutter 视图宽度，widths 是逐次采样的窗口宽度。

```sh
"build/macos/Build/Products/Release/MuxWing.app/Contents/MacOS/MuxWing" --preview --trace-motion
```

### Windows x64

在 Windows 上安装 Flutter、Visual Studio 2022 的“使用 C++ 的桌面开发”工作负载和 Windows SDK。建议解压到短路径，如 C:\src\muxwing。用命令提示符执行 `build_windows.cmd`。完成后解压 dist\MuxWing-Windows-x64.zip，双击 MuxWing.exe。请保留同目录 DLL 和 data 目录。目标电脑可能需要 Microsoft Visual C++ x64 运行库。

#### Windows 侧栏动画验收

构建完成后双击工程目录里的 `preview_windows.cmd`。该脚本会运行刚构建的 Release 版本，使用临时配置目录和独立的预览窗口，不会启动真实客户端。也可以从已解压的发布目录运行 `MuxWing.exe --preview --trace-motion`。正常启动不显示性能读数。

1. 首次连续点击四次“新增配置”。左侧列表应保持原位，侧栏只展开一次，名称输入框在展开完成后获得焦点。按 Esc 收回。
2. 展开一半时按 Esc，再立即点“导入聊天”。窗口应从当前宽度平滑反向，最后停在导入面板。
3. 拖到屏幕右侧再开合，确认窗口边缘稳定，收起后回到原位。若有不同缩放比例的显示器，跨屏拖动后再试一次。可用宽度不足时窗口会向左展开或移动内容以优先显示右侧表单。可用宽度不足 516 个逻辑像素时改用单栏。
4. 预览窗口左栏底部显示最近一次动画用时和最长窗口更新间隔。完整展开目标约 255 ms，收起约 205 ms，反向操作按剩余距离缩短。间隔是应用更新窗口的时间差，屏幕实际呈现还受系统合成器、显卡和负载影响。关闭 Windows 的动画效果后，面板应直接切换。
5. 测试结束后，从预览窗口的托盘菜单选择退出。直接关闭窗口会保留托盘进程。

也可以在 GitHub 仓库的 Actions 页面选择 Windows release，点击 Run workflow 手动打包。构建完成后可从 Artifacts 下载 Windows 压缩包。

## 发布

在 `pubspec.yaml` 更新版本号，提交到 `main` 后，在 [Publish MuxWing](https://github.com/mmddz886/MuxWing/actions/workflows/release.yml) 中点击 Run workflow，选择 `main` 并填写相同的三段版本号，本次为 `2.0.0`。也可以推送匹配的数字标签，不加 `v` 前缀。两种方式任选一种。

两个平台都通过测试与打包后，工作流会检查压缩包、生成 SHA-256 校验文件并发布 Release。手动从 `main` 发布时会为实际构建的提交创建标签。请勿复用已发布的版本号。

## 验证与兼容性

- 2.0.0 的 macOS 与 Windows x64 构建结果见 [GitHub Actions](https://github.com/mmddz886/MuxWing/actions/workflows/release.yml)。Windows 图形界面和真实 Codex 客户端的交互仍需在桌面上验证。
- 可用 C++17 编译并运行 `test/panel_geometry_test.cpp`，覆盖不同缩放、刷新率、负坐标、贴边与反向操作。
- Windows 首次验收请用独立测试账户，创建两个测试配置，核对窗口目录和进程相互独立，再验证切换、关闭、重开、导入、清理取消和恢复目录。客户端未确认完全退出时请勿清理。

## 聚合订阅（测试版）

- macOS 和 Windows 使用单独的 MuxWingShared/CodexHome 和 DesktopData。官方登录由此窗口的 Codex 处理。服务商的标识由配置 UUID 与端点共同确定。临时本地转接凭据与 API Key 分开，第三方 API Key 只交给对应的转接服务。
- 启动前在临时目录读取内置 CLI 的协议定义。收到 initialize 成功响应后立即通过 modelProvider/list 确认官方默认服务商及本次成功加载的 API。新增配置保存后自动进入模型面板。仅在首次查看未缓存的列表或手动刷新时向该站点获取目录。ModelCache 按配置保存模型 ID、勾选结果和 /v1 路径标记，用密钥校验数据与配置。旧缓存没有勾选记录，默认不选。独立窗口的 model_catalog_json 和聚合路由都使用已选模型。运行中的转接列表固定，变更在下次启动生效。401 和 403 会移除缓存。右键聚合订阅可查看站点异常。macOS 立即检查客户端锁和进程，不预先休眠。桌面端可能省略 initialized 通知，收到通知时只转发。首次创建聊天会等到 MuxWing 确认本地转接就绪。API 聊天保留原有 modelProvider。单窗口组件以 thread-id 和原服务商的临时凭证校验本机请求，按聊天将流量转交给选定的 LocalBridge。API 间直接切换，无需弹窗。原生 thread/settings/update 成功后原子保存来源与目标标识到单窗口的 switcher-compact/route-<id>.json。运行中、缺少路由、缺少来源凭证或恢复的目标不可用时停止切换或转发。压缩和续跑读取当前目标配置。
- 桌面端优先使用 `collaborationMode.settings.model`。切站、恢复及设置通知都要让该字段和外层 `model` 带上同一目标服务商的前缀，官方模型保留原名。若通知早于切站结果，等路由保存成功后再转发。`--desktop` 测试用同名模型切站，复用通知和恢复结果中的协作模式发送下一条消息，核对只有目标模拟站点收到请求。
- 桌面端会用 `config/batchWrite` 保存带服务商前缀的全局模型。新聊天未指定模型时，读取该设置并校验服务商。恢复已有聊天时，先从 `thread/read` 核实归属，剥离旧版本误存的全局前缀，显式把模型原名传给 CLI，再按该聊天的已确认路由生成菜单标签。只删除恢复请求里的 `model` 会让 CLI 继承全局偏好，导致官方聊天也显示为第三方。
- 桌面端从侧栏恢复聊天时可能同时提供 `threadId` 和 `path`。单窗口在 `thread/resume` 和 `thread/fork` 中移除附带路径及空历史列表，只按已核验的聊天编号操作，避免 CLI 优先读取其他文件。若缺少有效编号或携带非空历史列表，则拒绝请求。
- macOS 的官方与 API 互切、跨站分支确认通过 `switchConsent` 交给非激活式 NSPanel。按聚合订阅运行编号和已校验的进程匹配前台窗口，在面板可见期间跟随窗口位置，不读取窗口标题或截取屏幕。窗口失效、切走或等待 110 秒均取消，确认后再次校验启动记录。Windows 仍由切换器显示确认框。
- 官方与 API 跨服务商切换保持原聊天路由，不转发原请求或创建分支。仅在协议支持隔离工具且用户明确选择「带摘要续聊」时，使用一次性凭证交付草稿。读取已完成回合的用户文字和助手回复，过滤常见凭据，不超过 1200 个 Unicode 码点时本机整理文字，更长时通过原服务商的无工具临时会话生成摘要，10 秒后终止摘要进程，失败时使用本地节选。待发文字和文档内容分字段传输。macOS 使用 Core Text 生成 PDF，向输入框预填本地文件引用和待发文字，正文不进入链接。PDF 保存在临时目录 MuxWing-Handoffs 下的随机私有目录中，启动和下次生成文件时清理超过 24 小时的文档。模型菜单确认续聊时先返回设置结果，立即准备草稿。刷新标准输出不能保证 Codex 已完成模型和强度校验。等桌面端成功恢复本次新建的目标聊天后，再同步原聊天设置。若未收到匹配的恢复事件，交付草稿后最多等 2 秒。取消或失败时也将原设置与响应至少间隔 300 毫秒，等待和草稿生成并行。若期间已有更新的设置通知，则不再回放旧快照。跨官方的发送和分支请求仍明确拒绝。macOS 将选择器明确指定的推理强度仅应用于新聊天，校验新线程、模型、所选强度和空历史后，向已核验的聚合进程定向发送带预填参数的打开事件。不会向目标模型发送消息。Windows 仅提供复制。最近一份草稿在 MuxWing 内存保留最多 5 分钟。
- macOS 用下条命令的 `--desktop --handoff` 组合验证双向摘要续聊，默认启用阈值为 90 的自动压缩，增加 `--no-compression` 可验证关闭压缩的情况。官方服务也使用本地模拟站点，覆盖取消、生成草稿、重启后的模型归属和手动发送的目标。运行 `swiftc macos/Runner/Core/SwitchConsentPanel.swift macos/Runner/Core/HandoffPDF.swift test/draft_link_check.swift -o /tmp/muxwing-draft-test && /tmp/muxwing-draft-test` 检查链接编码。升级客户端后请验证新聊天定位、输入框及手动发送。
- 在项目目录执行 `python3 test/shared_window_check.py <SwitcherCompact路径> <Codex内置CLI路径>`，再分别附加 `--desktop --compact` 和 `--api-only --compact` 运行。前者模拟桌面端不发送 initialized 通知的情况，并验证可以创建官方会话，不向官方发送聊天。测试使用临时目录和两个回环服务，核对同名模型、分支、密钥及压缩。还应在真实桌面单独验收选择菜单、官方登录和窗口激活。

## 自动压缩组件

- 全局设置保存在切换器配置目录的 compression.json。文件不存在时保留各配置原有行为。独立 API 启动时接收统一阈值和续跑选项，单窗口将同一策略应用到所有 API 路由，官方路由没有压缩策略。主页只读取匹配运行编号且心跳新鲜的状态快照，无需查询前台窗口或侧栏位置。

- 为已开启压缩的独立 API 窗口及单窗口设置 CLI 路径，运行内置 SwitcherCompact 并调用桌面端自带的 CLI。不注册用户级市场、不写全局环境变量、不改动已有官方客户端。单窗口按会话判断是否启用压缩，官方会话不触发 MuxWing 自动压缩。组件只在标准流 app-server 上接入，核对四个临时事件的来源、命令、事件类型和哈希。仅开启中途续跑时另加 PreToolUse 检查。通过进程参数将服务商显示名设为 Switcher API，保持原有服务商 ID、端点、密钥与模型，避免要求第三方返回 OpenAI 专用的压缩结果。摘要由同一个配置的模型处理。
- 会话计数与响应 ID 保存在对应 CODEX_HOME 下的 switcher-compact 子目录。运行状态快照不含聊天内容和密钥。原始协议消息在本地内存中转发，Hook 只用本机回环端口传递计数元数据、调用标识和参数指纹。切换器不向计数文件写入工具参数和结果。此版没有额外的网页服务。用户端无需安装 Python。
- 构建脚本会把 tool/compact.dart 编译为独立程序。Mac 版位于应用包的 Contents/Helpers，Windows 版 SwitcherCompact.exe 与主程序放在一起。请保留完整目录。开发复测可以用 Python 3 运行 test/compact_loopback.py，依次传入组件和桌面端原始 CLI 的绝对路径。默认测试普通请求，附加 --tools 测试工具中途续跑，附加 --repeat 验证对故意重复调用的拦截，附加 --official 检查临时的模拟官方目录。测试使用新建的临时目录和模拟服务。

## 本地数据

- macOS 使用同一 APFS 卷上的写时复制，为配置窗口建立临时应用副本，仅对副本设置 Finder 图标。不会改写或重签已安装的客户端。副本位于 ~/Library/Caches/com.bike.chatgptSwitcher/DockClients.noindex，客户端退出或切换器下次启动时清理已退出的副本。请从切换器启动，不要将临时副本固定到 Dock。磁盘不支持克隆或无法设置图标时会回退到原应用。若客户端自行指定了其他图标，可能覆盖 Finder 图标。

- Mac 端沿用 `~/Library/Application Support/ChatGPT Switcher`。新建的 API 窗口在该目录下的 `Windows/<UUID>/` 中独立保存数据。新旧版共用数据，修改会互相影响，避免同时运行。按原版方式运行，未启用 App Sandbox。api-keys.json 为明文文件，权限 0600。首次缺少该文件时会尝试从旧钥匙串迁移。请勿分享数据目录。
- Windows 数据位于 %LOCALAPPDATA%\ChatGPT Switcher。profiles.json 只存配置，keys.dat 由 Windows DPAPI 按当前用户保护。没有自动跨机同步，Windows 端需重新填写密钥。
- Windows 启动 PowerShell 检测和桌面客户端时均关闭父进程环境继承。检测只传入允许的系统变量，桌面客户端还保留代理和证书设置。窗口目录、API 密钥、转接令牌和压缩参数按本次启动单独传入。依赖自定义环境变量的工具需要另行配置。
- 单条及批量删除配置默认保留聊天。勾选「同时删除聊天记录」后先统计所选窗口的会话，确认后按配置逐项校验并消费本批清理计划。清理失败则保留相应配置。清理前请退出对应桌面和命令行客户端。Mac 端将备份移到废纸篓，Windows 端在对应 Codex 主目录内保留“ChatGPT 聊天记录-…”恢复文件夹。不要用索引备份直接覆盖整个数据库。
- 支持从未归档的标准日期目录导入 JSONL。对已有会话按 ID 去重，归档和压缩文件不作为导入来源。清理额外覆盖归档与 .jsonl.zst。数据库版本不匹配、目录含链接或存在排队消息时可能拒绝操作。建议先备份。
- 清理仅允许已登记的 API 窗口。官方订阅可能与命令行共用 ~/.codex，仅可作为导入来源。聚合订阅也不参与清理。请勿用生产数据测试未经验证的客户端版本。

## 代码入口

- lib/main.dart、editor.dart、history_panel.dart 实现列表、表单及历史管理。
- lib/model_panel.dart 和 lib/model_cache.dart 负责模型筛选与勾选保存。lib/shared.dart 和 lib/shared_panel.dart 管理聚合订阅窗口。
- lib/model.dart、connection.dart 实现共享数据约束和网络测试。
- macos/Runner/Host.swift 连接 Flutter 与 Core 内独立复制的 Swift 模块。
- lib/windows.dart、bridge.dart、history.dart、windows_path.dart 负责 Windows 数据、启动、协议转换与会话管理。windows/runner/switcher.cpp 实现托盘、进程识别与 DPAPI。windows/runner/panel_motion.cpp 和 panel_geometry.h 实现 Windows 侧栏动画、显示器同步与位置计算。
- test 目录提供可重复执行的界面和核心测试。
