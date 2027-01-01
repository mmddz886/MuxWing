part of 'main.dart';

extension _DiagnosticsPanel on _HomeState {
  Future<void> exportDiagnostics() async {
    if (exportingDiagnostics) return;
    update(() {
      exportingDiagnostics = true;
      diagnosticsNote = '';
      diagnosticsFailed = false;
    });
    try {
      final date = DateTime.now().toIso8601String().replaceAll(':', '-');
      final target = await getSaveLocation(
        suggestedName: 'MuxWing-diagnostics-$date.json',
        acceptedTypeGroups: const [
          XTypeGroup(label: '诊断信息 JSON', extensions: ['json']),
        ],
      );
      if (target == null) return;
      final file = File(target.path);
      if (!file.path.toLowerCase().endsWith('.json')) {
        throw '请使用 .json 扩展名保存诊断信息。';
      }
      final root = compressionRoot;
      if (root != null &&
          (path.equals(root, file.path) || path.isWithin(root, file.path))) {
        throw '请将诊断信息保存到应用数据目录之外。';
      }
      if (FileSystemEntity.isLinkSync(file.path)) throw '请选择普通文件。';
      final logs = diagnostic.DiagnosticsLog.shared;
      logs.record('diagnostics.export', level: diagnostic.DiagnosticLevel.info);
      final bytes = await logs.exportBundle(
        context: {
          'profileCount': profiles.length,
          'runningCount': status.values
              .where((value) => value is Map && value['pid'] != null)
              .length,
          'modelCount': aggregateModels.length,
          'compressionEnabled': compression?.enabled ?? false,
          'nativeDesktop': widget.nativeDesktop,
          'fixedStage': widget.setWide != null,
          'panel': panel?.name ?? 'home',
        },
      );
      atomic(file, bytes, privateFile: true);
      update(() => diagnosticsNote = '已导出诊断信息，可随问题反馈一起发送。');
      if (panel != Panel.settings ||
          settingsPage != _SettingsPage.diagnostics) {
        flash('诊断信息已导出');
      }
    } catch (error, stack) {
      recordFailure('diagnostics.exportFailed', error, stack);
      update(() {
        diagnosticsFailed = true;
        diagnosticsNote = message(error);
      });
      if (panel != Panel.settings ||
          settingsPage != _SettingsPage.diagnostics) {
        update(() => this.error = '诊断信息导出失败：${message(error)}');
      }
    } finally {
      update(() => exportingDiagnostics = false);
    }
  }

  Widget diagnosticsPanel() {
    final logs = diagnostic.DiagnosticsLog.shared;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        header('诊断与日志'),
        Expanded(
          child: ListView(
            key: const PageStorageKey('diagnostics-settings'),
            padding: inset,
            children: [
              section([
                preference(
                  '本地诊断日志',
                  Icon(
                    logs.available
                        ? Icons.check_circle_outline
                        : Icons.info_outline,
                    size: 18,
                    color: logs.available ? green : muted,
                  ),
                  hint: logs.available
                      ? '已启用，记录版本、时间、操作、异常与堆栈。'
                      : '磁盘日志暂不可用，导出仍会包含本次运行的内存记录。',
                ),
                Divider(height: 1, color: edge, indent: 14),
                preference(
                  '自动上报',
                  Text('不启用', style: small.copyWith(color: muted)),
                  hint: '日志只保存在本机，由你决定是否导出和分享。',
                ),
              ]),
              space,
              section([
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: 10,
                    children: [
                      toolTitle('一键导出诊断信息'),
                      toolHint('包含应用和系统版本、运行摘要，以及脱敏后的日志。'),
                      toolHint('不读取 API 配置文件、聊天记录或登录数据；密钥、令牌和用户目录会在落盘和导出时脱敏。'),
                      button(
                        exportingDiagnostics ? '正在导出…' : '导出诊断信息',
                        exportingDiagnostics ? null : exportDiagnostics,
                        primary: true,
                        icon: Icons.save_alt_rounded,
                      ),
                    ],
                  ),
                ),
              ]),
              const SizedBox(height: 12),
              toolHint('日志有大小上限并自动轮换。诊断文件不包含完整配置备份，请勿将配置备份作为诊断附件。'),
              if (logs.lastStorageError != null) ...[
                const SizedBox(height: 12),
                toolHint('最近一次日志写入未成功，应用仍可继续使用。'),
              ],
              if (diagnosticsNote.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 14),
                  child: noticeLine(
                    diagnosticsFailed
                        ? Icons.info_outline
                        : Icons.check_circle_outline,
                    diagnosticsNote,
                    color: diagnosticsFailed ? Colors.orange : green,
                    selectable: true,
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}
