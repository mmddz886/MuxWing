<p align="center">
  <img src="assets/muxwing.png" width="84" alt="MuxWing">
</p>
<h1 align="center">MuxWing 2.2.0</h1>
<p align="center">Use your Codex subscription and multiple APIs, keep projects in separate windows, or switch providers in one window.</p>
<p align="center"><a href="README.md">简体中文</a> · <strong>English</strong></p>
<p align="center">
  <a href="https://github.com/mmddz886/MuxWing/releases/latest">Download</a> ·
  <a href="https://github.com/mmddz886/MuxWing/releases">Release notes</a> ·
  <a href="https://github.com/mmddz886/MuxWing/issues">Report an issue</a>
</p>

## What's in 2.2.0

- **Multiple providers in one window**: choose from your selected API models by model and provider, or open a separate window for each API profile.
- **Your subscription alongside APIs**: check the subscription allowance for the combined window and switch between subscription + APIs and APIs only.
- **Fast mode for third-party APIs**: enable priority processing per profile. A ⚡ next to its name shows that fast mode is enabled.
- **A reorganized home screen and settings**: launch windows on the left, browse combined models on the right, and find settings by category. Smaller windows are supported too.
- **Automatic compaction for everyday use and long tasks**: use context usage when available, fall back to a generation count when it is missing, and optionally continue after compaction during a task.
- **Everyday management tools**: profile groups, connection checks, generation speed tests, usage estimates, chat import, backups, and local diagnostics.

MuxWing is an independent third-party tool for the **Codex desktop app**. The MuxWing interface is currently in Chinese. This guide includes the Chinese labels where you need them.

## Download and install

Install and open the Codex desktop app at least once, then download MuxWing for your system.

| System | Installer | Archive |
| --- | --- | --- |
| macOS 14 or later | [Download DMG](https://github.com/mmddz886/MuxWing/releases/latest/download/MuxWing-macOS.dmg) | [Download ZIP](https://github.com/mmddz886/MuxWing/releases/latest/download/MuxWing-macOS.zip) |
| Windows x64 | [Download EXE installer](https://github.com/mmddz886/MuxWing/releases/latest/download/MuxWing-Windows-x64-Setup.exe) | [Download portable ZIP](https://github.com/mmddz886/MuxWing/releases/latest/download/MuxWing-Windows-x64.zip) |

- **macOS**: open the DMG, drag MuxWing to Applications, then launch it from there. For the ZIP, extract it and move `MuxWing.app` to Applications. The app is locally signed and has not been notarized by Apple. The combined window, third-party API fast mode, and automatic compaction require Apple silicon.
- **Windows**: run the installer to install for the current user. For the portable version, extract the entire ZIP and run `MuxWing.exe`. Keep the DLL files and `data` folder beside it. The installer is unsigned.

You can verify downloads against the checksums in [SHA256SUMS.txt](https://github.com/mmddz886/MuxWing/releases/latest/download/SHA256SUMS.txt).

## Get started

| Mode | How to open it | Chat history |
| --- | --- | --- |
| Official subscription | Click **官方订阅** on the home screen and use your Codex account. No API key is needed | Uses the official app's history |
| Separate API window | Add an API profile, select models, then click **打开** beside that profile on the home screen | Stored separately for each profile |
| Combined window | Click **聚合订阅**, then choose a model and provider at the bottom right of the Codex message box | Stored separately for the combined window |

### Add an API profile

1. Click the gear on the home screen, then **API 配置 → 新增配置** (API profiles → Add profile). You can also press `⌘ N` on macOS or `Ctrl + N` on Windows.
2. Enter a name, API key, and the full base URL supplied by your provider, such as `https://api.example.com/v1`.
3. Keep **使用 Responses API** enabled if the provider supports the Responses API. For Chat Completions only, turn it off and keep MuxWing running while you use the API.
4. Save and select the models you want to use. Return home and click **打开** (Open). Check the endpoint and choose **信任并打开** (Trust and open) on the first launch.

The numbers beside a profile mean selected models / available models. Click a profile row on the home screen, or its model count under **设置 → API 配置**, to change the selection. Click **编辑** (Edit) to change its name, icon, endpoint, or key. Model selections are saved automatically and shared by separate and combined windows. Finish the current task, then reopen the relevant Codex window to apply changes.

If loading models fails, the profile remains saved. Refresh from the model page to retry. Refreshing preserves selections that are still available; new models start unselected. Failed key validation or denied access clears that profile's model list and selections. Changing an endpoint requires entering its API key again.

### Find your way around

The left side of the home screen contains launch controls. The right side lists combined models and their providers, with separate entries for identical model names from different providers. While the combined window is running, it shows the models loaded there; otherwise, it shows those selected for the next launch. Click a model to manage its profile's selection.

An open client shows **运行中** (Running) and memory usage beside its profile. Click to return to that window. In a smaller window, use the **启动入口** (Launch) and **聚合模型** (Combined models) tabs.

Click the gear to open settings and choose a category on the left, or from the top dropdown in a smaller window. Click **返回主页** (Back home) to leave settings. Press Esc in a subpage to go back. Unsaved edits prompt you before they are discarded.

## Switch providers in one window

The combined window loads your selected API models. Codex supplies the official models, and you may need to sign in on first use. Wait for the current turn to finish, then choose a model and provider at the bottom right of the message box.

- **Between two third-party APIs**: select the target model in the same chat. Your next message goes to that provider. Start a new chat if you want separate histories.
- **Between the official subscription and a third-party API**: start a new chat. **带摘要续聊** (Continue with a summary) creates a draft for you to review and send. Summarizing a long chat may use the original model and consume allowance. Reattach any original files you still need.

On macOS, MuxWing tries to open the target chat and attach **会话摘要.pdf** (Chat summary). On Windows, or if automatic insertion fails, create a chat, select the model, and paste the draft yourself. For five minutes after generation, you can right-click **聚合订阅** to copy the latest draft.

> [!IMPORTANT]
> Continuing a chat with another provider may send its previous messages, code, images, and tool results to that provider. Check the endpoint and make sure you trust the provider.

### Subscription allowance and APIs-only mode

The allowance below **聚合订阅** belongs to the account used in the combined window. Click it to refresh. On the right, choose **官方 + API** (Subscription + APIs) or **仅 API** (APIs only). A yellow warning appears below 10%. If only percentages are available, MuxWing shows the lowest remaining percentage across allowance periods. You can choose a mode manually if you are signed out or the check fails.

Once the official allowance is confirmed exhausted, new combined windows must use APIs-only mode. If the combined window is already running, save drafts and finish the current task before switching modes and confirming the restart.

APIs-only mode preserves API chats in the combined window and temporarily hides official models and chats. When the allowance returns, switch back to **官方 + API** to restore the previous official sign-in and chats. Changing modes does not send drafts or forward official chats automatically.

Right-click **聚合订阅** to view connection notices or close its window. Close the combined window before editing an API profile loaded in it. If a provider is unavailable, MuxWing does not automatically switch providers or forward messages elsewhere.

## Fast mode for third-party APIs

Edit a profile under **设置 → API 配置**, enable **快速模式** (Fast mode), save, and reopen the relevant Codex window. A ⚡ appears beside the profile name. If it is loaded in the combined window, close that window before saving.

Fast mode is off by default and saved per profile. It applies to both separate and combined windows and works without automatic compaction. Supported models request priority processing. **Providers may charge extra, ignore the request, or reject it.** If it is rejected, disable fast mode, save, reopen the window, and retry manually.

## Automatic compaction and long tasks

Open **设置 → 自动压缩** (Settings → Automatic compaction), enable **启用自动压缩**, and choose a preset. This applies to API chats in separate and combined windows; the official subscription is unaffected. Finish the current task and reopen the relevant API window after changing settings. A notice appears when a running window has not yet applied them.

| Preset | Use it for | Default behavior |
| --- | --- | --- |
| 日常使用 — Everyday | Occasional questions and code edits | Compact before the next message when context usage reaches 80%; fall back to 90 successful generations if usage is unavailable |
| 长任务 — Long tasks | Tasks that should continue after making room in context | Use the same 80% threshold and 90-generation fallback; allow compaction during a task and continue after success |
| 自定义 — Custom | Provider-specific or task-specific needs | Use **调整详细规则** (Adjust detailed rules) to set triggers, thresholds, and whether to compact during a task |

Selecting a preset does not enable the feature automatically. Context-first mode uses the generation count only when valid usage data is missing. You can also choose count-only, context-only, or a mixed strategy that triggers when either threshold is reached. One message may involve several successful generations.

Progress uses the chat titles from the Codex sidebar. Switch between chats to see current progress, compaction counts, trigger reasons, and status.

Summaries may consume allowance or omit information. Automatic continuation may still repeat actions. Compaction failures, stopping a task, repeated-action protection, or a provider's turn limit can pause work. Messages submitted during compaction wait; after a failure or stop, check what was sent before retrying.

Some providers impose a conversation turn limit that can be reached before context is full. Compaction is not guaranteed to lift it. If **轮数已达上限** (Turn limit reached) appears, try `/compact` in Codex and continue after it succeeds. Start a new chat if it is still rejected. Codex's own compaction may still occur when MuxWing automatic compaction is off.

## Other useful tools

Open these from the settings sidebar or the dropdown in a smaller window.

| Feature and menu label | What it does |
| --- | --- |
| Profile groups — 配置分组 | Organize, reorder, and move profiles. Deleting a group keeps its profiles and chats. Home search by name or endpoint appears once you have five profiles |
| Connection checks — 连接检测 | Enable automatic checks every five minutes per provider, or check enabled providers immediately. Only reads the model list; no chat messages are sent |
| Generation speed — 生成测速 | Test time to first token and average generation speed using a selected model. Sends a short generation request and may incur charges |
| Usage — 用量统计 | View token usage for today, the last seven days, or this month. Enter prices in CNY for cost estimates; budgets are reminders only |
| Import chats — 导入聊天 | With the target client closed, copy unarchived local chats from another window. Existing chats are skipped and originals are kept |
| Backup and restore — 备份与恢复 | Export or import profiles, groups, and model selections, optionally with a password. Chats and sign-in data are excluded |
| Batch delete — 批量删除 | Remove multiple profiles while keeping chats by default. **同时删除聊天记录** also removes chats; profiles in use are skipped |
| General and appearance — 通用与外观 | Choose light, dark, or system appearance, launch at login, and what happens when the main window closes |
| Current version — 当前版本 | Check for updates, read release notes, and download a new version. Automatic checks at startup can be disabled |
| Diagnostics and logs — 诊断与日志 | Export local diagnostics as JSON and choose whether to share it with an issue report |

Usage estimates depend on readable local records. Combined-window usage is grouped by model and cannot be split by provider. Separate official windows, speed tests, and chats without usage records are excluded. Your provider's bill is authoritative.

> [!WARNING]
> **Profile backups include the saved API keys for selected profiles.** An optional password must be at least 10 characters; a lost password cannot be recovered. Anyone with an unprotected backup can read it. Before restoring, review names, endpoints, and selections. Profiles whose names already exist locally are skipped; rename the local profile first if you want both copies.

## Background operation and local data

Closing the main window keeps MuxWing running in the background by default. Restore it from the macOS menu bar icon or by left-clicking the Windows tray icon. Keep MuxWing running when using the combined window, Chat Completions forwarding, or compaction progress monitoring.

To quit completely, choose **退出 MuxWing** from the menu bar or tray menu. On macOS, you can also press `⌘ Q`. Wait for tasks, saves, and imports to finish first; quitting interrupts local forwarding.

- **macOS keys**: stored in plain text by default at `~/Library/Application Support/MuxWing/api-keys.json`.
- **Windows keys**: stored by default at `%LOCALAPPDATA%\MuxWing\keys.dat`, encrypted for the current Windows account. Uninstalling keeps profiles, keys, and chats.
- **Diagnostics**: local logs are size-limited and rotated, with keys, tokens, request content, and user paths redacted. Exports exclude configuration files, chats, and sign-in data. Nothing is uploaded automatically.

Do not share your configuration directory. For support, export diagnostics from **设置 → 诊断与日志** and check screenshots for keys or private conversations before sharing them.

## FAQ

**What if Codex is not detected?**

Make sure the Codex desktop app is installed and has been opened at least once. On macOS, place it in Applications, then click a subscription launch entry to check again.

**Why does a connection check pass when chat does not work?**

Connection checks and **测试连接** (Test connection) in the profile editor only read the model list. Check model access, account allowance, and API type. A generation speed test can help confirm that a model returns content, but it sends a generation request.

**Why have model or setting changes not appeared?**

Finish the current task, then close and reopen the relevant Codex window. The combined window also needs reopening to load updated model selections and profiles.

**Why is compaction progress missing, or the combined window unable to open?**

Make sure the feature is enabled and reopen the relevant window from MuxWing. Right-click **聚合订阅** for notices. If the installed Codex version is incompatible, use a separate window for now. If compaction interfaces are incompatible, MuxWing prompts you to temporarily disable automatic compaction and continuation.

## License and project

MuxWing's original code and documentation are available under the [MIT License](LICENSE), allowing free use, modification, distribution, and commercial use. Keep the copyright and license notices when distributing it. The software is provided without warranty. The Codex app, third-party dependencies, and API services have their own licenses or terms.

To build MuxWing or contribute, see the [development and build guide](DEVELOPMENT.md) (Chinese).
