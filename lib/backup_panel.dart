part of 'main.dart';

extension _BackupPanel on _HomeState {
  static const _types = [
    XTypeGroup(label: 'MuxWing', extensions: ['muxwing']),
  ];
  File get restorePoint =>
      File(path.join(compressionRoot!, 'before-import.muxwing'));
  Future<String?> backupPassword({
    required bool create,
    int keyCount = 0,
  }) async {
    String value = '', repeat = '';
    var warn = false;
    return showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, change) {
          final theme = Theme.of(ctx);
          final font = theme.textTheme.bodyMedium?.fontFamily;
          final withoutPassword = create && value.isEmpty && repeat.isEmpty;
          final valid = create
              ? withoutPassword || (value.length >= 10 && value == repeat)
              : value.isNotEmpty;
          final (title, action) = switch ((create, warn)) {
            (false, _) => ('解锁备份', '解锁'),
            (_, true) => ('明文保存 API Key？', '仍然导出'),
            _ => ('设置备份密码', withoutPassword ? '不加密导出' : '加密导出'),
          };
          void submit() {
            if (withoutPassword && keyCount > 0 && !warn) {
              change(() => warn = true);
              return;
            }
            Navigator.pop(ctx, value);
          }

          Widget input(
            String hint,
            ValueChanged<String> set, {
            bool confirm = false,
          }) => TextField(
            obscureText: true,
            autofocus: !confirm,
            enableSuggestions: false,
            autocorrect: false,
            textInputAction: create && !confirm
                ? TextInputAction.next
                : TextInputAction.done,
            style: label.copyWith(
              fontWeight: FontWeight.normal,
              fontFamily: font,
            ),
            decoration: dialogInput(
              ctx,
              hint,
              error: confirm && repeat.length >= value.length && repeat != value
                  ? '两次输入的密码不一致'
                  : null,
            ),
            onChanged: (v) => change(() => set(v)),
            onSubmitted: (_) {
              if (valid && !withoutPassword && (!create || confirm)) {
                Navigator.pop(ctx, value);
              }
            },
          );
          return AlertDialog(
            scrollable: true,
            title: Text(title),
            titleTextStyle: theme.dialogTheme.titleTextStyle?.copyWith(
              fontFamily: font,
            ),
            contentTextStyle: theme.dialogTheme.contentTextStyle?.copyWith(
              fontFamily: font,
            ),
            contentPadding: const EdgeInsets.fromLTRB(24, 16, 24, 20),
            content: SizedBox(
              width: 280,
              child: warn
                  ? Text(
                      '备份将包含 $keyCount 个明文 API Key。任何拿到文件的人都能查看和使用这些密钥，请勿分享此文件。',
                    )
                  : Column(
                      spacing: 12,
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (create) toolHint('留空则不加密。设置密码需至少 10 个字符，忘记后无法恢复。'),
                        input(create ? '备份密码（选填）' : '备份密码', (v) => value = v),
                        if (create)
                          input('再次输入密码', (v) => repeat = v, confirm: true),
                      ],
                    ),
            ),
            actions: [
              button('取消', () => Navigator.pop(ctx)),
              button(
                action,
                valid ? submit : null,
                primary: true,
                danger: warn,
              ),
            ],
          );
        },
      ),
    );
  }

  Future<ProfileBackup> makeBackup(
    Iterable<Profile> items, {
    required bool withKeys,
  }) async {
    organizer.requireCurrent(compressionRoot!);
    final rows = <BackupRow>[];
    for (final p in items) {
      final tag = organizer[p.id];
      final selected = modelCache?.backupSelection(p) ?? [];
      final key = withKeys && p.hasKey
          ? validKey(await call('resolve', {'profile': p.toJson()}))
          : null;
      rows.add(
        BackupRow(
          p,
          tag.change(wanted: selected.isEmpty ? tag.wanted : selected),
          key,
        ),
      );
    }
    final used = rows.map((r) => r.tag.group).toSet();
    final complete = rows.length == profiles.length;
    return ProfileBackup(
      rows,
      groupOrder: groups.where((g) => complete || used.contains(g)).toList(),
      emptyGroups: complete
          ? groups.where((g) => !used.contains(g)).toList()
          : const [],
    );
  }

  Future<void> backupOperation(
    String title,
    Future<void> Function() action,
  ) async {
    if (preview || compressionRoot == null) {
      toolMessage('预览模式或配置目录不可用。', failed: true);
      return;
    }
    toolMessage('');
    await perform(title, () async {
      try {
        await action();
      } catch (e) {
        toolMessage(e is String ? e : '操作失败，请检查备份格式、文件权限和磁盘空间。', failed: true);
      }
    });
  }

  Future<void> exportBackup() => backupOperation('正在准备备份…', () async {
    final items = displayProfiles
        .where((p) => toolSelection.contains(p.id))
        .toList();
    final keyCount = backupWithKeys ? items.where((p) => p.hasKey).length : 0;
    final password = await backupPassword(create: true, keyCount: keyCount);
    if (password == null) return;
    final plaintextKeys = password.isEmpty && keyCount > 0;
    final date = DateTime.now().toIso8601String().substring(0, 10);
    final target = await getSaveLocation(
      suggestedName:
          'MuxWing-$date${backupWithKeys ? (plaintextKeys ? "-未加密" : "") : "-不含密钥"}.muxwing',
      acceptedTypeGroups: _types,
    );
    if (target == null) return;
    final file = File(target.path);
    if (!file.path.toLowerCase().endsWith('.muxwing')) {
      throw '请使用 .muxwing 扩展名。';
    }
    if (path.isWithin(compressionRoot!, file.path)) throw '请将备份保存到应用数据目录之外。';
    await call('checkWrite');
    final backup = await makeBackup(items, withKeys: backupWithKeys);
    final bytes = await backup.encode(
      password: password.isEmpty ? null : password,
      includePlaintextKeys: plaintextKeys,
    );
    if (FileSystemEntity.isLinkSync(file.path)) throw '请选择普通文件。';
    atomic(file, bytes, privateFile: plaintextKeys);
    final included = [
      if (items.isNotEmpty) '${items.length} 条配置',
      if (backup.emptyGroups.isNotEmpty) '${backup.emptyGroups.length} 个空分组',
    ].join('和');
    final action = password.isEmpty ? '已导出' : '已加密导出';
    final keys = !backupWithKeys
        ? '，不含 API Key'
        : items.isEmpty
        ? ''
        : '，包含 $keyCount 个 API Key';
    toolMessage('$action$included$keys${password.isEmpty ? "（未加密）" : ""}。');
  });

  Iterable<BackupRow> newRows(ProfileBackup source) {
    final existing = profiles.map((p) => p.name.toLowerCase()).toSet();
    return source.rows.where(
      (r) => !existing.contains(r.profile.name.toLowerCase()),
    );
  }

  Future<void> readBackup({bool local = false}) => backupOperation(
    '正在读取备份…',
    () async {
      final selected = local
          ? XFile(restorePoint.path)
          : await openFile(acceptedTypeGroups: _types);
      if (selected == null) return;
      if (FileSystemEntity.typeSync(selected.path, followLinks: false) !=
          FileSystemEntityType.file) {
        throw '请选择普通备份文件。';
      }
      final isRestorePoint =
          local ||
          (restorePoint.existsSync() &&
              FileSystemEntity.identicalSync(selected.path, restorePoint.path));
      if (await selected.length() >
          (isRestorePoint ? ProfileBackup.localLimit : ProfileBackup.limit)) {
        throw isRestorePoint ? '恢复点文件过大。' : '备份不能超过 32 MB。';
      }
      final data = ProfileBackup.envelope(
        await selected.readAsBytes(),
        local: isRestorePoint,
      );
      final encrypted = data['format'] == '${ProfileBackup.format}.encrypted';
      final password = encrypted ? await backupPassword(create: false) : null;
      if (encrypted && password == null) return;
      final backup = await ProfileBackup.decode(
        data,
        password: password,
        local: isRestorePoint,
      );
      update(() {
        incoming = backup;
        fromRestorePoint = isRestorePoint;
        restoreEmptyGroups = backup.emptyGroups.isNotEmpty;
        toolSelection
          ..clear()
          ..addAll(newRows(backup).take(500).map((r) => r.profile.id));
      });
    },
  );
  void cancelImport() {
    update(() {
      incoming = null;
      fromRestorePoint = false;
      toolSelection
        ..clear()
        ..addAll(displayProfiles.take(500).map((p) => p.id));
      toolNote = '';
      restoreEmptyGroups = false;
    });
  }

  Future<void> restoreBackup() => backupOperation('正在恢复配置…', () async {
    final backup = incoming!;
    final rows = newRows(
      backup,
    ).where((r) => toolSelection.contains(r.profile.id)).toList();
    final emptyGroups = restoreEmptyGroups
        ? backup.emptyGroups
        : const <String>[];
    if (rows.isEmpty && emptyGroups.isEmpty) return;
    if (rows.length > 500) throw '每次最多导入 500 条配置，请分批选择。';
    final keys = rows.where((r) => r.key != null).length;
    if (!await confirm(
      rows.isNotEmpty ? '添加 ${rows.length} 条配置？' : '恢复空分组？',
      (rows.isEmpty
              ? '不会修改配置、密钥或聊天。'
              : '将导入 $keys 个密钥。请核实文件来源和目标地址。现有配置、密钥和聊天保持不变。新配置首次使用前请核对模型。') +
          (emptyGroups.isEmpty
              ? ''
              : '\n将添加 ${emptyGroups.length} 个空分组，同名分组保持不变。'),
      '确认导入',
    )) {
      return;
    }
    final root = compressionRoot!;
    await call('checkWrite');
    File? pending;
    if (!fromRestorePoint &&
        (displayProfiles.isNotEmpty || groups.isNotEmpty)) {
      final previous = await makeBackup(displayProfiles, withKeys: false);
      final bytes = await previous.encode(local: true);
      if (FileSystemEntity.isLinkSync(restorePoint.path)) throw '恢复点路径异常。';
      pending = File(path.join(root, 'recovery-${uuid()}.muxwing'));
      atomic(pending, bytes);
    }
    try {
      await commitRestore(
        root: root,
        organizer: organizer,
        emptyGroups: emptyGroups,
        groupOrder: backup.groupOrder,
        rows: rows,
        backend: call,
      );
    } catch (_) {
      if (pending != null) {
        try {
          pending.deleteSync();
        } on FileSystemException {
          /* Keep a locked snapshot. */
        }
      }
      rethrow;
    }
    String? warning;
    if (pending != null) {
      try {
        pending.renameSync(restorePoint.path);
      } on FileSystemException {
        warning = '已导入。旧恢复点被占用，新恢复点保存在 ${pending.path}。';
      }
    }
    groupFilter = '';
    query.clear();
    await load();
    cancelImport();
    toolMessage(
      warning ??
          (rows.isEmpty
              ? '已恢复所选空分组。'
              : '已导入 ${rows.length} 条配置。请补充缺少的密钥，并在选择模型时应用备份勾选。'),
      failed: warning != null,
    );
  });

  static const _backupIconSize = 26.0;

  Widget backupList(List<BackupRow> items, Set<String> eligible) {
    final restoring = incoming != null;
    const radius = Radius.circular(14);
    return DecoratedSliver(
      decoration: BoxDecoration(
        color: sectionColor,
        borderRadius: const BorderRadius.all(radius),
        border: Border.all(color: edge, width: .7),
      ),
      sliver: SliverList.builder(
        itemCount: items.length,
        itemBuilder: (_, i) {
          return Material(
            type: MaterialType.transparency,
            clipBehavior: Clip.antiAlias,
            borderRadius: BorderRadius.vertical(
              top: i == 0 ? radius : Radius.zero,
              bottom: i == items.length - 1 ? radius : Radius.zero,
            ),
            child: Column(
              children: [
                if (i > 0)
                  Divider(
                    height: 1,
                    thickness: .6,
                    indent: restoring ? 12 : 12 + _backupIconSize + 10,
                    color: edge,
                  ),
                backupRow(items[i], eligible.contains(items[i].profile.id)),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget backupRow(BackupRow row, bool enabled) {
    final p = row.profile;
    final restoring = incoming != null;
    final checked = toolSelection.contains(p.id);
    void toggle() {
      if (!checked && toolSelection.length >= 500) {
        toolMessage('每次最多选择 500 条，请取消部分勾选。', failed: true);
        return;
      }
      update(() {
        if (!toolSelection.add(p.id)) toolSelection.remove(p.id);
      });
    }

    final address = Text(
      p.url,
      style: small.copyWith(fontSize: 11.5, height: 14 / 11.5, color: muted),
      // Show the complete destination when reviewing imported keys.
      maxLines: restoring ? null : 1,
      overflow: restoring ? TextOverflow.clip : TextOverflow.ellipsis,
    );
    return MergeSemantics(
      child: InkWell(
        onTap: enabled ? toggle : null,
        canRequestFocus: false,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          child: Row(
            spacing: 10,
            children: [
              if (!restoring)
                ExcludeSemantics(
                  child: SizedBox.square(
                    dimension: _backupIconSize,
                    child: FittedBox(child: avatar(p)),
                  ),
                ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      p.name,
                      style: label.copyWith(color: enabled ? fg : muted),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    if (restoring)
                      address
                    else
                      Tooltip(
                        message: p.url,
                        excludeFromSemantics: true,
                        child: address,
                      ),
                  ],
                ),
              ),
              if (!enabled)
                Tooltip(
                  message: '本机已有名为「${p.name}」的配置，无法勾选。',
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: fg.withValues(alpha: dark ? .11 : .055),
                      borderRadius: BorderRadius.circular(7),
                    ),
                    child: Text(
                      '同名 · 已跳过',
                      style: small.copyWith(color: fg.withValues(alpha: .68)),
                    ),
                  ),
                )
              else ...[
                if (restoring) toolHint(row.key == null ? '需填密钥' : '含密钥'),
                _selectionBox(checked, toggle),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget restoreSummary(int total, int available) {
    final skipped = total - available;
    if (skipped == 0) {
      return toolHint(
        total == 0 ? '这份备份仅包含空分组。' : '共 $total 条配置。仅添加选中项，不会向站点发送请求。',
      );
    }
    return Container(
      decoration: BoxDecoration(
        color: accent.withValues(alpha: dark ? .13 : .065),
        borderRadius: BorderRadius.circular(12),
      ),
      padding: const EdgeInsets.all(12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 8,
        children: [
          Icon(Icons.info_outline_rounded, color: accent, size: 18),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 4,
              children: [
                Text(switch (available) {
                  0 when total == 1 => '这条配置因重名无法勾选',
                  0 => '$total 条配置均因重名无法勾选',
                  _ => '可导入 $available 条，另有 $skipped 条因重名无法勾选',
                }, style: label.copyWith(fontWeight: FontWeight.w600)),
                Text(
                  '本机的同名配置和密钥不会被覆盖。如需保留两份，请先修改本机配置名称，再重新导入。',
                  style: small.copyWith(
                    color: fg.withValues(alpha: .72),
                    height: 1.5,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget backupPanel() {
    final source = incoming;
    final items =
        source?.rows ??
        [for (final p in displayProfiles) BackupRow(p, organizer[p.id])];
    final eligible = (source == null ? items : newRows(source))
        .map((r) => r.profile.id)
        .toSet();
    final onlyGroups = source == null && items.isEmpty && groups.isNotEmpty;
    final previewOnly =
        source != null && eligible.isEmpty && source.emptyGroups.isEmpty;
    final batch = eligible.take(500).toList();
    final all = batch.isNotEmpty && batch.every(toolSelection.contains);
    String actionLabel() {
      if (source == null) return onlyGroups ? '导出分组' : '导出所选配置';
      if (toolSelection.isEmpty && (restoreEmptyGroups || eligible.isEmpty)) {
        return '仅恢复空分组';
      }
      return '导入所选配置';
    }

    return toolPage(
      Panel.backup,
      [
        if (source == null) ...[
          toolCard(
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 7,
              children: [
                Row(
                  children: [
                    Expanded(child: toolTitle('从文件恢复')),
                    button(
                      '选择文件',
                      () => readBackup(),
                      icon: Icons.folder_open_outlined,
                    ),
                  ],
                ),
                toolHint('预览后选择要添加的配置，跳过同名项，聊天记录不变。导入前自动创建的本机恢复点不含密钥。'),
                if (compressionRoot != null && restorePoint.existsSync())
                  button(
                    '查看上次导入前的配置',
                    () => readBackup(local: true),
                    link: true,
                  ),
              ],
            ),
          ),
          if (items.isNotEmpty)
            toolCard(
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 4,
                      children: [
                        toolTitle('备份安全选项'),
                        toolHint(
                          backupWithKeys
                              ? '备份会包含 API Key。建议设置备份密码，避免文件泄露。'
                              : '备份不包含 API Key，恢复后需要重新填写每个配置的密钥。',
                        ),
                      ],
                    ),
                  ),
                  compactSwitch(
                    backupWithKeys,
                    (value) => update(() => backupWithKeys = value),
                  ),
                ],
              ),
            ),
        ] else ...[
          Row(
            children: [
              Expanded(child: toolTitle('恢复预览')),
              button(previewOnly ? '返回' : '取消导入', cancelImport, link: true),
            ],
          ),
          restoreSummary(items.length, eligible.length),
          if (source.emptyGroups.isNotEmpty)
            Row(
              children: [
                Expanded(
                  child: toolTitle('恢复空分组（${source.emptyGroups.length}）'),
                ),
                compactSwitch(
                  restoreEmptyGroups,
                  (v) => update(() => restoreEmptyGroups = v),
                ),
              ],
            ),
        ],
        if (eligible.length > 500) toolHint('每次最多选择 500 条。请分批操作。'),
        if (eligible.isNotEmpty)
          Row(
            children: [
              Expanded(
                child: toolTitle(
                  '已选 ${toolSelection.length} / ${eligible.length}',
                ),
              ),
              button(
                all
                    ? '取消全选'
                    : eligible.length > 500
                    ? '选前 500 条'
                    : '全选',
                () => update(() {
                  toolSelection.clear();
                  if (!all) toolSelection.addAll(batch);
                }),
                link: true,
              ),
            ],
          ),
        if (items.isEmpty && source == null && !onlyGroups)
          toolHint('还没有可导出的配置。'),
      ],
      listSliver: items.isEmpty ? null : backupList(items, eligible),
      footer: previewOnly
          ? null
          : button(
              actionLabel(),
              toolSelection.isEmpty && !restoreEmptyGroups && !onlyGroups
                  ? null
                  : source == null
                  ? exportBackup
                  : restoreBackup,
              primary: true,
              icon: source == null
                  ? Icons.file_download_outlined
                  : Icons.file_upload_outlined,
            ),
    );
  }
}
