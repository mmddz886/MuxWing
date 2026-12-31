# MuxWing 2.2.0 开发与构建说明

使用已打包的应用请看[下载与安装](README.md)。

## 构建

推荐使用 Flutter 3.44.9 / Dart 3.12.2。进入本目录运行命令。两个脚本都会执行依赖解析、Dart 静态检查和 Flutter 测试。

### macOS

使用 macOS 14 及以上系统、Xcode 和 Python 3.12，执行 `bash build_macos.sh`。脚本会在临时目录中验证配置读取、密钥回滚和并发写入保护。脚本会在 `build/dmg-venv` 中安装固定版本的 dmgbuild，生成带有拖放布局的 `dist/MuxWing-macOS.dmg`，再以只读方式挂载，校验应用签名、压缩助手和「应用程序」链接。同一份应用还会打包为 `dist/MuxWing-macOS.zip`，解压后验证签名并与原应用逐文件比较。使用本地临时签名，未公证。构建完成后可执行以下命令打开隔离预览，运行前请先完全退出 MuxWing。

```sh
open -n "build/macos/Build/Products/Release/MuxWing.app" --args --preview
```

macOS 支持拖动窗口边缘调整尺寸、系统缩放和全屏。手动调整宽度或全屏后，侧栏在窗口内开合，宽度不足 795 点时切换为单栏。默认紧凑窗口保留 Swift 侧栏动画，左栏宽 516 点，侧栏宽 397 点，完整展开和收起的目标时长分别为 255 和 205 毫秒。开启系统“减弱动态效果”后直接切换。要检查动画，可以在终端运行以下命令，再按 ⌘N、按 Esc 或在收起途中点击“导入聊天”。这个预览会额外创建三条临时图片配置，方便检查连续点击和状态刷新时图标是否稳定。首次展开期间连续点击“新增配置”只会触发一次展开。按 Esc 可以立即反向收起。预览日志中的 prepare 表示表单提交首帧所需的时间，motion 表示窗口动画耗时，maxGap 表示相邻窗口更新的最长间隔，focusFrame 表示请求输入焦点到下一帧提交的时间。以上时间单位为毫秒。stage 是 Flutter 视图宽度，widths 是逐次采样的窗口宽度。

```sh
"build/macos/Build/Products/Release/MuxWing.app/Contents/MacOS/MuxWing" --preview --trace-motion
```

### Windows x64

在 Windows 上安装 Flutter、Visual Studio 2022 的“使用 C++ 的桌面开发”工作负载、Windows SDK 以及 [Inno Setup 6.7.1](https://github.com/jrsoftware/issrc/releases/tag/is-6_7_1)。自定义安装路径可设置环境变量 `ISCC` 指向 `ISCC.exe`。如果缺少简体中文语言包，打包脚本会下载指定版本并校验 SHA-256。建议解压到短路径，如 C:\src\muxwing。用命令提示符执行 `build_windows.cmd`。脚本会把 x64 Visual C++ 运行库和应用一起打入 `dist\MuxWing-Windows-x64-Setup.exe` 和 `dist\MuxWing-Windows-x64.zip`。免安装版请完整解压后运行。

安装版使用固定的 AppId，安装到 `%LOCALAPPDATA%\Programs\MuxWing`，与用户数据目录分开。安装或卸载前请等任务完成，退出正在使用压缩助手的客户端，再从托盘退出 MuxWing。安装程序检查主程序和隔离预览的运行锁，不强制结束进程。卸载移除已安装的文件、快捷方式和指向该安装目录的登录启动项，保留用户数据。

#### Windows 侧栏动画验收

构建完成后双击工程目录里的 `preview_windows.cmd`。该脚本会运行刚构建的 Release 版本，使用临时配置目录和独立的预览窗口，不会启动真实客户端。也可以从已解压的发布目录运行 `MuxWing.exe --preview --trace-motion`。正常启动不显示性能读数。

1. 首次连续按四次 ⌘N 或 Ctrl+N。左侧列表应保持原位，侧栏只展开一次，名称输入框在展开完成后获得焦点。按 Esc 收回。
2. 展开一半时按 Esc，再立即点“导入聊天”。窗口应从当前宽度平滑反向，最后停在导入面板。
3. 拖到屏幕右侧再开合，确认窗口边缘稳定，收起后回到原位。若有不同缩放比例的显示器，跨屏拖动后再试一次。可用宽度不足时窗口会向左展开或移动内容以优先显示右侧表单。可用宽度不足 516 个逻辑像素时改用单栏。
4. 预览窗口左栏底部显示最近一次动画用时和最长窗口更新间隔。完整展开目标约 255 ms，收起约 205 ms，反向操作按剩余距离缩短。间隔是应用更新窗口的时间差，屏幕实际呈现还受系统合成器、显卡和负载影响。关闭 Windows 的动画效果后，面板应直接切换。
5. 测试结束后，从预览窗口的托盘菜单选择退出。直接关闭窗口会保留托盘进程。

也可以在 GitHub 仓库的 Actions 页面选择 Windows release，点击 Run workflow 手动打包。构建完成后可从 Artifacts 下载包含安装器和免安装版的产物。两个 Windows 工作流都在 GitHub 托管的临时构建机上执行安装、重复覆盖安装和卸载检查，对比两种发行包的程序文件，并验证卸载后配置、密钥和聊天测试文件保持不变。

## 发布

开发分支为 `dev_2.2.0`，应用版本由 `pubspec.yaml` 中的 `version` 定义。将发布内容合入 `main` 后，在 [Publish MuxWing](https://github.com/mmddz886/MuxWing/actions/workflows/release.yml) 中点击 Run workflow，选择 `main` 并填写 `2.2.0`。也可以推送匹配的数字标签，不加 `v` 前缀。两种方式任选一种。

两个平台都通过测试与打包后，工作流会检查 macOS 的 DMG 和 ZIP、Windows 的 EXE 和 ZIP，生成包含四项摘要的 `SHA256SUMS.txt`，再一并发布 Release。手动从 `main` 发布时会为实际构建的提交创建标签。请勿复用已发布的版本号。

## 验证与兼容性

- 在 [GitHub Actions](https://github.com/mmddz886/MuxWing/actions/workflows/release.yml) 查看 macOS 与 Windows x64 的构建记录。Windows 图形界面和真实 Codex 客户端的交互仍需在桌面上验证。
- 可用 C++17 编译并运行 `test/panel_geometry_test.cpp`，覆盖不同缩放、刷新率、负坐标、贴边与反向操作。
- Windows 首次验收请用独立测试账户，创建两个测试配置，核对窗口目录和进程相互独立，再验证切换、关闭、重开、导入、清理取消和恢复目录。客户端未确认完全退出时请勿清理。

## 聚合订阅

- 主页通过内置 CLI 的标准输入输出查询聚合目录的 `account/rateLimits/read`。前台每两分钟刷新，恢复前台或准备启动混合模式时可复用 30 秒内的结果。点击余量可手动刷新。隔离预览不查询。当前协议仅提供 `usedPercent`，取主、副窗口剩余比例的较小值。只有明确提供 Token 余额时才使用 K/M/B 简写，不用积分或历史用量推算。比例不足 10% 时显示黄色，百分比取整到 0 不单独锁定模式。确认耗尽后显示红色，网络错误不能解除已知限制。运行中显示真实模式，切换前沿用模型检查和重启确认。

- macOS 和 Windows 使用单独的 MuxWingShared/CodexHome 和 DesktopData。官方登录由此窗口的 Codex 处理。服务商的标识由配置 UUID 与端点共同确定。临时本地转接凭据与 API Key 分开，第三方 API Key 只交给对应的转接服务。
- 部分桌面版本在创建聊天前就根据官方账号额度禁用发送。「仅 API」沿用聚合目录，在本次内置 CLI 进程中指定 API 默认服务商和 `cli_auth_credentials_store="ephemeral"`。不改写原登录文件或官方额度结果。此模式下不显示官方模型与聊天，读取配置时忽略未带服务商前缀的官方模型，保留已选 API 别名，失效别名仍会阻止发送。
- 混合模式读取到已保存的 API 选择或成功写入新选择后，通过内置 CLI 的 `account/rateLimits/read` 查询官方状态。明确受限时通过本机控制通道 `/usage-blocked` 通知 MuxWing，内容只含服务商标识和模型。核对当前运行编号、模型和任务状态后才提示重启。无法查询时仍可手动选择「仅 API」。
- 启动前在临时目录读取内置 CLI 的协议定义。收到 initialize 成功响应后立即通过 modelProvider/list 确认官方默认服务商及本次成功加载的 API。新增配置保存后自动进入模型面板。仅在首次查看未缓存的列表或手动刷新时向该站点获取目录。ModelCache 按配置保存模型 ID、勾选结果和 /v1 路径标记，用密钥校验数据与配置。未勾选的模型默认不加载。独立窗口的 model_catalog_json 和聚合路由都使用已选模型。运行中的转接列表固定，变更在下次启动生效。401 和 403 会移除缓存。右键聚合订阅可查看站点异常。macOS 立即检查客户端锁和进程，不预先休眠。桌面端可能省略 initialized 通知，收到通知时只转发。首次创建聊天会等到 MuxWing 确认本地转接就绪。API 聊天保留原有 modelProvider。单窗口组件以 thread-id 和原服务商的临时凭证校验本机请求，按聊天将流量转交给选定的 LocalBridge。API 间直接切换，无需弹窗。原生 thread/settings/update 成功后原子保存来源与目标标识到单窗口的 muxwing-compact/route-<id>.json。运行中、缺少路由、缺少来源凭证或恢复的目标不可用时停止切换或转发。压缩和续跑读取当前目标配置。
- 桌面端优先使用 `collaborationMode.settings.model`。切站、恢复及设置通知都要让该字段和外层 `model` 带上同一目标服务商的前缀，官方模型保留原名。若通知早于切站结果，等路由保存成功后再转发。`--desktop` 测试用同名模型切站，复用通知和恢复结果中的协作模式发送下一条消息，核对只有目标模拟站点收到请求。
- 桌面端会用 `config/batchWrite` 保存带服务商前缀的全局模型。新聊天未指定模型时，读取该设置并校验服务商。恢复已有聊天时，先从 `thread/read` 核实归属，移除模型名称中的全局服务商前缀，显式把模型原名传给 CLI，再按该聊天的已确认路由生成菜单标签。只删除恢复请求里的 `model` 会让 CLI 继承全局偏好，导致官方聊天也显示为第三方。
- 桌面端从侧栏恢复聊天时可能同时提供 `threadId` 和 `path`。单窗口在 `thread/resume` 和 `thread/fork` 中移除附带路径及空历史列表，只按已核验的聊天编号操作，避免 CLI 优先读取其他文件。若缺少有效编号或携带非空历史列表，则拒绝请求。
- macOS 的官方与 API 互切、跨站分支确认通过 `switchConsent` 交给非激活式 NSPanel。按聚合订阅运行编号和已校验的进程匹配前台窗口，在面板可见期间跟随窗口位置，不读取窗口标题或截取屏幕。窗口失效、切走或等待 110 秒均取消，确认后再次校验启动记录。Windows 仍由 MuxWing 显示确认框。
- 官方与 API 跨服务商切换保持原聊天路由，不转发原请求或创建分支。仅在协议支持隔离工具且用户明确选择「带摘要续聊」时，使用一次性凭证交付草稿。读取已完成回合的用户文字和助手回复，过滤常见凭据，不超过 1200 个 Unicode 码点时本机整理文字，更长时通过原服务商的无工具临时会话生成摘要，10 秒后终止摘要进程，失败时使用本地节选。待发文字和文档内容分字段传输。macOS 使用 Core Text 生成 PDF，向输入框预填本地文件引用和待发文字，正文不进入链接。PDF 保存在临时目录 MuxWing-Handoffs 下的随机私有目录中，启动和下次生成文件时清理超过 24 小时的文档。模型菜单确认续聊时先返回设置结果，立即准备草稿。刷新标准输出不能保证 Codex 已完成模型和强度校验。等桌面端成功恢复本次新建的目标聊天后，再同步原聊天设置。若未收到匹配的恢复事件，交付草稿后最多等 2 秒。取消或失败时也将原设置与响应至少间隔 300 毫秒，等待和草稿生成并行。若期间收到设置通知，则以最新通知为准。跨官方的发送和分支请求仍明确拒绝。macOS 将选择器明确指定的推理强度仅应用于新聊天，校验新线程、模型、所选强度和空历史后，向已核验的聚合进程定向发送带预填参数的打开事件。不会向目标模型发送消息。Windows 仅提供复制。最近一份草稿在 MuxWing 内存保留最多 5 分钟。
- macOS 用下条命令的 `--desktop --handoff` 组合验证双向摘要续聊，默认启用阈值为 90 的自动压缩，增加 `--no-compression` 可验证关闭压缩的情况。官方服务也使用本地模拟站点，覆盖取消、生成草稿、重启后的模型归属和手动发送的目标。运行 `swiftc macos/Runner/Core/SwitchConsentPanel.swift macos/Runner/Core/HandoffPDF.swift test/draft_link_check.swift -o /tmp/muxwing-draft-test && /tmp/muxwing-draft-test` 检查链接编码。实机验收时请验证新聊天定位、输入框及手动发送。
- 在项目目录执行 `python3 test/shared_window_check.py <MuxWingCompact路径> <Codex内置CLI路径>`，再分别附加 `--desktop --compact` 和 `--api-only --compact` 运行。前者模拟桌面端不发送 initialized 通知的情况，并验证可以创建官方会话，不向官方发送聊天。测试使用临时目录和两个回环服务，核对同名模型、分支、密钥及压缩。还应在真实桌面单独验收选择菜单、官方登录和窗口激活。
- 附加 `--desktop --api-only --compact` 验证混合与仅 API 模式往返切换，覆盖登录隔离、历史恢复、默认模型和同名 API。最后在混合模式选第二个站点，切到仅 API 后省略模型创建聊天，确认只有第二个模拟站点收到一次请求。

## 第三方 API 快速模式

- `Compatibility.inspect` 核对内置 CLI 的速度字段。`lib/service_tier.dart` 读取目录中的 `priority` 或旧版 `fast` 能力。站点只提供模型 ID，是否接受优先处理由实际服务商决定。
- 快速模式由 API 配置的 `fastMode` 布尔字段控制，缺省为 `false`。编辑页保存后重开窗口生效；聚合订阅正在运行时须先关闭。独立窗口通过 `MUXWING_SPEED_FAST=1/0` 和 `MUXWING_SPEED_PROVIDER` 传给辅助程序，聚合窗口通过每条路由的 `fastMode` 传入，顶层 `speedPicker` 仍表示 CLI 的速度兼容能力。
- `tool/speed_picker.dart` 位于桌面端与路由、压缩组件之间。仅在配置开启且模型支持快速档时发送优先处理参数，配置关闭时清除桌面端残留或单次指定的快速档。官方模型保持原行为。模型菜单每个模型只保留一个真实条目，不再生成 `mw_fast/` 别名或保存 `muxwing-compact/fast-models.json`；旧偏好文件不再读取，升级后的配置默认关闭。恢复时核对目录能力，切换时以路由确认的目标为准。
- 桌面端的 `thread_title` 任务可复制首条消息，却不一定提供原聊天编号。聚合窗口存在多个目的地时在本机拒绝该任务。单站点标题走普通档，不覆盖聊天的速度选择。
- 编译后执行 `python3 test/compact_loopback.py <MuxWingCompact路径> <Codex内置CLI路径> --speed`，验证关闭压缩的独立窗口在重启后应用配置开关、服务商拒绝及关闭后手动重试。再运行 `python3 test/shared_window_check.py <MuxWingCompact路径> <Codex内置CLI路径> --desktop --api-only --compact --speed`，覆盖模型菜单不重复、同名模型的配置隔离、早期配置读取、恢复、标题普通档及关闭后清除残留快速档。将最后四个参数换为 `--desktop --handoff --speed` 可验证摘要续聊。以上测试均使用临时目录和本机回环服务，并检查不生成旧偏好文件或将临时别名写入历史。

## 自动压缩组件

- 全局设置保存在 MuxWing 配置目录的 compression.json。独立 API 启动时接收统一阈值和续跑选项，单窗口将同一策略应用到所有 API 路由，官方路由没有压缩策略。主页只读取匹配运行编号且心跳新鲜的状态快照，无需查询前台窗口或侧栏位置。

- 为已开启压缩的独立 API 窗口及单窗口设置 CLI 路径，运行内置 MuxWingCompact 并调用桌面端自带的 CLI。不注册用户级市场、不写全局环境变量、不改动已有官方客户端。单窗口按会话判断是否启用压缩，官方会话不触发 MuxWing 自动压缩。组件只在标准流 app-server 上接入，核对四个临时事件的来源、命令、事件类型和哈希。仅开启中途续跑时另加 PreToolUse 检查。通过进程参数将服务商显示名设为 MuxWing API，保持原有服务商 ID、端点、密钥与模型，避免要求第三方返回 OpenAI 专用的压缩结果。摘要由同一个配置的模型处理。
- 会话计数、响应 ID 和聊天路由默认保存在对应 `CODEX_HOME` 下的 `muxwing-compact` 子目录。按会话查找路由和计数，不能仅凭 `status.json` 判断数据位置。路由损坏时停止恢复，避免误用其他服务商。运行状态快照不含聊天内容和密钥。原始协议消息在本地内存中转发，Hook 只用本机回环端口传递计数元数据、调用标识和参数指纹。MuxWing 不向计数文件写入工具参数和结果。无需额外的网页服务。用户端无需安装 Python。
- 构建脚本会把 tool/compact.dart 编译为独立程序。Mac 版位于应用包的 Contents/Helpers，Windows 版 MuxWingCompact.exe 与主程序放在一起。请保留完整目录。开发复测可以用 Python 3 运行 test/compact_loopback.py，依次传入组件和桌面端原始 CLI 的绝对路径。默认测试普通请求，附加 --tools 测试工具中途续跑，附加 --repeat 验证对故意重复调用的拦截，附加 --official 检查临时的模拟官方目录。测试使用新建的临时目录和模拟服务。

## 本地数据

- macOS 使用同一 APFS 卷上的写时复制，为配置窗口建立临时应用副本，仅对副本设置 Finder 图标。不会改写或重签已安装的客户端。副本位于 ~/Library/Caches/com.bike.muxwing/DockClients.noindex，客户端退出或 MuxWing 下次启动时清理已退出的副本。请从 MuxWing 启动，不要将临时副本固定到 Dock。磁盘不支持克隆或无法设置图标时会回退到原应用。若客户端自行指定了其他图标，可能覆盖 Finder 图标。

- MuxWing 选择数据目录时依次检查 `profiles.json`、窗口数据和设置。同级优先使用默认目录。显式保存的空配置列表也有效，避免恢复用户已删除的配置。聊天索引中包含绝对路径，请勿手动合并或搬移目录。预览模式仅使用临时目录。
- macOS 默认使用 `~/Library/Application Support/MuxWing`。新建的 API 窗口在该目录下的 `Windows/<UUID>/` 中独立保存数据。未启用 App Sandbox。api-keys.json 为明文文件，权限 0600。未绑定地址的密钥不用于请求，仅在重新填写并保存成功或删除对应配置后清理。macOS 写入时会锁定目录并校验配置文件，检测到外部更改时，请重新打开 MuxWing。请勿分享数据目录。
- Windows 默认使用 `%LOCALAPPDATA%\MuxWing`。profiles.json 只存配置，keys.dat 由 Windows DPAPI 按当前用户保护。密钥不会跨机或跨账户自动同步。保存时锁定写入并校验两个文件，检测到外部更改后请重新打开 MuxWing。密钥轮换会先完成加密，再替换文件。转接窗口若显示「待重启」，请先确认任务已完成再重启窗口。
- Windows 启动 PowerShell 检测和桌面客户端时均关闭父进程环境继承。检测只传入允许的系统变量，桌面客户端还保留代理和证书设置。窗口目录、API 密钥、转接令牌和压缩参数按本次启动单独传入。依赖自定义环境变量的工具需要另行配置。
- 单条及批量删除配置默认保留聊天。勾选「同时删除聊天记录」后先统计所选窗口的会话，确认后按配置逐项校验并消费本批清理计划。清理失败则保留相应配置。清理前请退出对应桌面和命令行客户端。Mac 端将备份移到废纸篓，Windows 端在对应 Codex 主目录内保留“MuxWing 聊天记录-…”恢复文件夹。不要用索引备份直接覆盖整个数据库。
- 支持从未归档的标准日期目录导入 JSONL。对已有会话按 ID 去重，归档和压缩文件不作为导入来源。清理额外覆盖归档与 .jsonl.zst。数据库版本不匹配、目录含链接或存在排队消息时可能拒绝操作。建议先备份。
- 清理仅允许已登记的 API 窗口。官方订阅可能与命令行共用 ~/.codex，仅可作为导入来源。聚合订阅也不参与清理。请勿用生产数据测试未经验证的客户端版本。

## 代码入口

- lib/tray.dart 生成两端共用的快捷菜单，状态轮询、分组排序和压缩设置变化后通过 `tray` 按需同步。macOS 的 NSMenu 和 Windows 的 TrackPopupMenu 在展开时生成菜单。原生层通过 `trayAction` 回传命令，配置启动前核对 ID 和修订版本，复用首页的信任确认、模型选择与启动流程。显示窗口和退出仍走各端已有流程。
- lib/tools_panel.dart、backup_panel.dart、profile_backup.dart 负责分组与备份。分组和待确认的模型勾选保存在 `profile-groups.json`。`@groups.names` 记录独立组名和标签顺序，配置 ID 对应所属分组。无索引时从已有配置读取组名，首次修改分组时再写入索引。配置显示顺序沿用 `profile-order.json`，不改变注册表和路由顺序。跨组拖动先保存显示顺序，分组写入失败时仅回滚本次写入。备份中的 `groupOrder` 和 `emptyGroups` 可选，恢复时保留本地分组顺序，仅追加选中的新分组。外部导入开始前生成不含密钥的临时恢复点，成功后才替换 `before-import.muxwing`。外部文件上限 32 MB，本机恢复点上限 256 MB。手动导出始终包含所选配置已保存的 API Key。密码留空且包含密钥时，须经用户确认后才以 `MuxWing.profiles.v1.plaintext` 格式写出。本机恢复点不写入密钥。设置密码时使用 cryptography 包，以随机盐和 PBKDF2-HMAC-SHA256（600000 次）派生密钥，用 AES-256-GCM 加密整个文件内容。备份与本机恢复点均不写入压缩设置。导入时生成新 ID，先写入分组，再由平台后端校验并提交配置和密钥。失败时只回滚仍与本次写入一致的分组，保留外部更改。
- lib/metrics_panel.dart、speed_test.dart、usage.dart 负责手动生成测速与本地用量汇总。按线程和响应 ID 去重 `token_usage_record`，以 `event_msg.token_count` 的增量补充缺失的用量。两个平台只给新导入副本的历史用量事件添加 `muxwing_imported` 标记，保留源文件。来源不明的跨窗口重复记录不套用单价。单价和月预算保存在 `usage-prices.json`。测速结果和用量汇总只保留在内存。
- lib/main.dart、editor.dart、history_panel.dart 实现列表、表单及历史管理。
- lib/model_panel.dart 和 lib/model_cache.dart 负责模型筛选与勾选保存。lib/shared.dart 和 lib/shared_panel.dart 管理聚合订阅窗口。
- lib/model.dart、connection.dart 实现共享数据约束和网络测试。
- macos/Runner/Host.swift 连接 Flutter 与 Core 内独立复制的 Swift 模块。
- lib/windows.dart、bridge.dart、history.dart、windows_path.dart 负责 Windows 数据、启动、协议转换与会话管理。windows/runner/muxwing.cpp 实现托盘、进程识别与 DPAPI。windows/runner/panel_motion.cpp 和 panel_geometry.h 实现 Windows 侧栏动画、显示器同步与位置计算。
- test 目录提供可重复执行的界面和核心测试。
