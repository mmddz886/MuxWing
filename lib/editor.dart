part of 'main.dart';

const choices = {
  'book.closed.fill': Icons.book,
  'hammer.fill': Icons.handyman,
  'pencil.line': Icons.edit,
  'sparkles': Icons.auto_awesome,
  'bubble.left.and.bubble.right.fill': Icons.forum,
  'terminal.fill': Icons.terminal,
  'doc.text.fill': Icons.description,
  'globe': Icons.language,
  'paperplane.fill': Icons.send,
  'bolt.fill': Icons.bolt,
  'paintbrush.fill': Icons.brush,
  'star.fill': Icons.star,
};
const pngPrefix = 'data:image/png;base64,';

extension _Editor on _HomeState {
  Future<void> edit([Profile? p]) async {
    if (!loaded || testing) return;
    // A repeat click must not bring up the input method during native resize.
    if (opening &&
        panel == Panel.edit &&
        (p == null ? original == null : p.id == base.id)) {
      return;
    }
    if (!await leave()) return;
    if (p == null &&
        panel == Panel.edit &&
        !closing &&
        original == null &&
        !dirty) {
      if (!opening && !nameFocus.hasFocus) nameFocus.requestFocus();
      return;
    }
    reset();
    base = p ?? Profile.blank();
    icon = base.icon;
    responses = base.responses;
    fastMode = base.fastMode;
    url.text = base.url;
    name.text = base.name;
    if (!await show(Panel.edit)) return;
    if (p == null) {
      final focused = FocusManager.instance.primaryFocus?.context;
      if (focused?.findAncestorWidgetOfExactType<EditableText>() == null) {
        final focusWatch = traceMotion ? (Stopwatch()..start()) : null;
        nameFocus.requestFocus();
        if (focusWatch != null) {
          await WidgetsBinding.instance.endOfFrame;
          debugPrint('panel focusFrame=${focusWatch.elapsedMilliseconds}ms');
        }
      }
      return;
    }
    if (p.hasKey) {
      final serial = transition;
      try {
        final value = await call('resolve', {'profile': p.toJson()});
        if (mounted && serial == transition) {
          update(() => stored = value);
        }
      } catch (e) {
        if (mounted && serial == transition) result(message(e));
      }
    }
  }

  void hideKey() {
    if (!reveal) return;
    update(() {
      if (secret.text == stored) secret.clear();
      reveal = false;
    });
  }

  Future<void> toggle() async {
    if (reveal) {
      hideKey();
      return;
    }
    if (secret.text.isEmpty &&
        base.hasKey &&
        stored.isEmpty &&
        base.url == url.text) {
      final id = base.id;
      try {
        final key = await call('resolve', {'profile': base.toJson()});
        if (panel != Panel.edit || base.id != id) return;
        stored = key;
      } catch (e) {
        result(message(e));
        return;
      }
    }
    if (secret.text.isEmpty && url.text.trim() == base.url) {
      secret.text = stored;
    }
    update(() => reveal = true);
  }

  void result(String value, {bool ok = false}) {
    update(() {
      note = value;
      success = ok;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (scroll.hasClients) {
        scroll.animateTo(
          scroll.position.maxScrollExtent,
          duration: const Duration(milliseconds: 160),
          curve: Curves.easeOut,
        );
      }
    });
  }

  void changed() => update(() => note = '');
  Future<void> save() async {
    Profile? added;
    await perform('正在保存…', () async {
      final p = draft.checked();
      final adding = original == null;
      if (hub?.uses(p.id) == true) throw '请先关闭使用此配置的聚合订阅窗口，再保存修改。';
      final changedSite =
          entered.isNotEmpty ||
          p.url != base.url ||
          p.responses != base.responses;
      await call('save', {'profile': p.toJson(), 'key': entered});
      if (changedSite) {
        modelCache?.discard(p);
        speedModels.remove(p.id);
        speedResults.remove(p.id);
        speedErrors.remove(p.id);
      }
      if (adding) groupFilter = '';
      if (adding) {
        loadingModels = true;
      } else {
        close();
      }
      query.clear();
      await load();
      if (!mounted) return;
      if (adding) {
        // The host assigns a new revision and key ID when it stores the key.
        added = find(p.id);
        if (added == null) {
          loadingModels = false;
          throw '配置已保存，但未能重新读取配置。请重新打开 MuxWing。';
        }
        return;
      }
      flash(
        info(p.id)['stale'] == true ||
                status.values.any(
                  (v) => v['active'] == p.id && v['stale'] == true,
                )
            ? '已保存，重启对应窗口后生效'
            : '已保存「${p.name}」',
      );
    }, inline: true);
    // Keep the panel usable while the provider is responding.
    if (mounted && added != null) {
      await _openModels(added!, keepSettingsParent: true);
    }
  }

  Future<void> testConnection() async {
    if (testing) {
      probe!.stop();
      update(() => probe = null);
      return;
    }
    ConnectionCheck? check;
    try {
      if (preview) throw '预览模式不发送网络请求。';
      final raw = url.text;
      final address = endpoint(raw);
      final typed = entered;
      final id = base.id;
      // A catalog request needs only the endpoint and key. Keep the saved
      // credential bound to its original endpoint, even for an unsaved draft.
      if (typed.isEmpty) {
        if (original == null || !base.hasKey) throw '请填写 API Key。';
        if (address != base.url) throw '端点已变化，请为新地址重新输入 API Key。';
      }
      final String key = typed.isNotEmpty
          ? validKey(typed)
          : await call('resolve', {'profile': base.toJson()});
      bool current() =>
          mounted &&
          panel == Panel.edit &&
          !closing &&
          base.id == id &&
          url.text == raw &&
          entered == typed;
      if (!current() || testing) return;
      final approved = await confirm(
        '测试 ${Uri.parse(address).host} 的连接',
        '只读取模型列表，获取到任意一个模型即为成功。不会发送聊天消息或文件。',
        '测试连接',
      );
      if (!approved || !current() || testing) return;
      diagnostic.DiagnosticsLog.shared.registerSecrets([key]);
      check = ConnectionCheck();
      update(() {
        note = '';
        probe = check;
      });
      final text = await check.run(raw, key);
      if (probe == check) result(text, ok: true);
    } catch (e, stack) {
      if (check != null && check == probe) {
        recordFailure('profiles.testConnection', e, stack);
      }
      if (check == probe) result(message(e));
    } finally {
      if (check == probe) update(() => probe = null);
    }
  }

  Future<void> loadSymbol(String raw) async {
    if (!Platform.isMacOS ||
        symbols.containsKey(raw) ||
        raw.startsWith(pngPrefix) ||
        raw.characters.length == 1) {
      return;
    }
    final data = await call('symbol', {'id': raw});
    if (data != null) update(() => symbols[raw] = data);
  }

  Future<void> choose(String raw) async {
    try {
      var value = raw.trim();
      if (Platform.isMacOS) {
        value = await call('icon', {'id': value}) ?? '';
        await loadSymbol(value);
      } else if (value.isNotEmpty) {
        value = value.replaceFirst(RegExp('^sf:'), '');
        if (!choices.containsKey(value) && value.characters.length != 1) {
          final file = File(value);
          if (!file.isAbsolute ||
              value.startsWith(r'\\') ||
              await FileSystemEntity.type(value, followLinks: false) !=
                  FileSystemEntityType.file ||
              await file.length() > 12 * 1024 * 1024) {
            throw '请选择内置图标、单个字符、Emoji 或 12 MB 以内的图片。';
          }
          final buffer = await ui.ImmutableBuffer.fromUint8List(
            await file.readAsBytes(),
          );
          final desc = await ui.ImageDescriptor.encoded(buffer);
          final codec = await desc.instantiateCodec(
            targetWidth: desc.width >= desc.height ? 160 : null,
            targetHeight: desc.height > desc.width ? 160 : null,
          );
          final frame = await codec.getNextFrame();
          final png = await frame.image.toByteData(
            format: ui.ImageByteFormat.png,
          );
          frame.image.dispose();
          codec.dispose();
          desc.dispose();
          buffer.dispose();
          value = pngPrefix + base64Encode(png!.buffer.asUint8List());
        }
      }
      update(() {
        icon = value.isEmpty ? null : value;
        pruneImages();
        note = '';
      });
    } catch (e) {
      result(message(e));
    }
  }

  Widget avatar(Profile? p) {
    final value = p?.icon;
    Widget image(Widget child) => SizedBox.square(
      dimension: 36,
      child: OverflowBox(maxWidth: 44, maxHeight: 44, child: child),
    );
    if (p == null) {
      return originalIcon == null
          ? Icon(Icons.account_circle_outlined, size: 36, color: muted)
          : image(Image.memory(originalIcon!, width: 44));
    }
    if (value != null && value.startsWith(pngPrefix)) {
      try {
        return ClipRRect(
          borderRadius: BorderRadius.circular(10),
          // MemoryImage keys use byte identity. Re-decoding during build
          // would detach a loaded frame on every poll or field update.
          child: Image(
            key: ValueKey(p.id),
            image: profileImages.putIfAbsent(
              value,
              () =>
                  MemoryImage(base64Decode(value.substring(pngPrefix.length))),
            ),
            gaplessPlayback: true,
            width: 36,
            height: 36,
            fit: BoxFit.cover,
            errorBuilder: (_, _, _) => const Icon(Icons.broken_image_outlined),
          ),
        );
      } catch (_) {
        return const Icon(Icons.broken_image_outlined);
      }
    }
    const palette = [
      Color(0xff5856d6),
      Color(0xff27a8ad),
      Color(0xffaf52de),
      Color(0xffff9500),
      Color(0xffff2d55),
      Color(0xff32ade6),
    ];
    final tint = p.id == base.id && original == null
        ? palette.first
        : palette[int.parse(p.id.substring(0, 2), radix: 16) % palette.length];
    final letter =
        value ?? p.name.trim().characters.take(1).toString().toUpperCase();
    return Container(
      width: 36,
      height: 36,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: tint.withValues(alpha: .13),
        borderRadius: BorderRadius.circular(10),
      ),
      child: symbols.containsKey(value)
          ? Image.memory(symbols[value]!, width: 18, color: tint)
          : choices.containsKey(value) || letter.isEmpty
          ? Icon(choices[value] ?? Icons.photo_outlined, size: 18, color: tint)
          : Text(
              letter,
              style: TextStyle(
                color: tint,
                fontSize: 17,
                fontWeight: FontWeight.w600,
              ),
              maxLines: 1,
            ),
    );
  }

  Future<void> pickIcon() async {
    var input = icon?.startsWith(pngPrefix) == false ? icon! : '';
    final value = await showDialog<String>(
      context: context,
      builder: (ctx) {
        void pick(String v) => Navigator.pop(ctx, v);
        return Dialog(
          child: Container(
            width: 276,
            padding: const EdgeInsets.all(16),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                spacing: 12,
                children: [
                  Row(
                    children: [
                      const Text('选择图标', style: label),
                      const Spacer(),
                      button('恢复默认', () => pick(''), link: true),
                    ],
                  ),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final item in choices.entries)
                        IconButton(
                          tooltip: item.key,
                          style: IconButton.styleFrom(
                            fixedSize: const Size.square(34),
                            minimumSize: Size.zero,
                            backgroundColor: icon == item.key ? blue : edge,
                          ),
                          onPressed: () => pick(item.key),
                          icon: Icon(
                            item.value,
                            size: 16,
                            color: icon == item.key ? Colors.white : fg,
                          ),
                        ),
                    ],
                  ),
                  Row(
                    children: [
                      Expanded(
                        child: TextFormField(
                          initialValue: input,
                          onChanged: (s) => input = s,
                          onFieldSubmitted: pick,
                          style: label,
                          decoration: InputDecoration(
                            hintText: Platform.isMacOS
                                ? 'Emoji 或 SF Symbol 名称'
                                : '单字或 Emoji',
                          ),
                        ),
                      ),
                      button('应用', () => pick(input)),
                    ],
                  ),
                  Divider(height: 1, color: edge),
                  button(
                    '选择本地图片…',
                    () => pick('__file__'),
                    link: true,
                    tint: fg,
                    icon: Icons.photo_outlined,
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
    if (value == '__file__') {
      final file = await openFile(
        acceptedTypeGroups: [
          const XTypeGroup(
            label: '图片',
            extensions: [
              'png',
              'jpg',
              'jpeg',
              'webp',
              'gif',
              'heic',
              'icns',
              'bmp',
            ],
          ),
        ],
      );
      if (file != null) await choose(file.path);
    } else if (value != null) {
      await choose(value);
    }
  }

  Widget field(String title, Widget child, {bool border = true}) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    spacing: 7,
    children: [
      Text(title, style: label),
      if (!border)
        child
      else
        Focus(
          canRequestFocus: false,
          child: Builder(
            builder: (ctx) {
              final focus = Focus.of(ctx).hasFocus;
              return Container(
                constraints: const BoxConstraints(minHeight: _rowHeight),
                padding: const EdgeInsets.symmetric(horizontal: 12),
                decoration: BoxDecoration(
                  color: fg.withValues(alpha: dark ? .045 : .019),
                  borderRadius: BorderRadius.circular(9),
                ),
                // Paint focus without changing the text inset.
                foregroundDecoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(9),
                  border: Border.all(
                    color: focus ? accent : edge,
                    width: focus ? 1.4 : .8,
                  ),
                ),
                alignment: Alignment.centerLeft,
                child: child,
              );
            },
          ),
        ),
    ],
  );
  Widget input(
    TextEditingController value,
    String hint, {
    FocusNode? focus,
    bool key = false,
  }) => TextField(
    controller: value,
    focusNode: focus,
    obscureText: key && !reveal,
    maxLines: key && reveal ? 6 : 1,
    minLines: 1,
    autocorrect: false,
    enableSuggestions: false,
    enableIMEPersonalizedLearning: !key,
    textAlignVertical: TextAlignVertical.center,
    style: label.copyWith(
      fontWeight: FontWeight.normal,
      fontFamily: key ? 'monospace' : null,
    ),
    decoration: InputDecoration(
      hintText: hint,
      contentPadding: const EdgeInsets.symmetric(vertical: 7),
    ),
    onSubmitted: (_) => save(),
    onChanged: (s) {
      if (value == url) hideKey();
      changed();
    },
  );
  Widget header(String title, {Widget? trailing}) => bar([
    if (openedFromSettings)
      IconButton(
        tooltip: '返回设置',
        style: panelButtonStyle,
        onPressed: testing ? null : cancel,
        icon: const Icon(Icons.chevron_left_rounded, size: 20),
      ),
    Expanded(
      child: Text(title, style: heading, overflow: TextOverflow.ellipsis),
    ),
    ?trailing,
  ]);
  Widget feedback() => note.isEmpty
      ? const SizedBox.shrink()
      : Container(
          margin: const EdgeInsets.only(top: 12),
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(9),
            color: (success ? green : Colors.orange).withValues(alpha: .1),
          ),
          child: noticeLine(
            success ? Icons.check_circle : Icons.info_outline,
            note,
            color: success ? green : Colors.orange,
            selectable: true,
          ),
        );
  Widget editor() {
    final p = original;
    final prompt = stored.isNotEmpty && base.url == url.text.trim()
        ? '留空保留原密钥'
        : '请输入 API Key';
    final masked = secret.text.isEmpty && url.text.trim() == base.url
        ? mask(stored)
        : !keyFocus.hasFocus
        ? mask(secret.text)
        : '';
    final overlay = !reveal && masked.isNotEmpty;
    return Column(
      children: [
        header(
          p == null
              ? '新增配置'
              : p.hasKey
              ? '编辑配置'
              : '设置密钥',
          trailing: p == null
              ? null
              : IconButton(
                  tooltip: '删除配置「${p.name}」',
                  style: panelButtonStyle.copyWith(
                    foregroundColor: WidgetStateProperty.resolveWith(
                      (states) => states.contains(WidgetState.disabled)
                          ? muted
                          : dark
                          ? Colors.redAccent.shade100
                          : Colors.red.shade700,
                    ),
                  ),
                  onPressed: testing ? null : () => removeProfiles([p]),
                  icon: const Icon(Icons.delete_outline_rounded, size: 18),
                ),
        ),
        Expanded(
          child: ListView(
            controller: scroll,
            padding: inset,
            children: [
              IgnorePointer(
                ignoring: testing,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 15,
                  children: [
                    Row(
                      spacing: 14,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SizedBox(
                          width: 52,
                          child: field(
                            '图标',
                            DropTarget(
                              enable: panel == Panel.edit && !closing,
                              onDragDone: (event) {
                                if (event.files.isNotEmpty) {
                                  choose(event.files.first.path);
                                }
                              },
                              child: Tooltip(
                                message: '选择配置图标，也可拖入本地图片',
                                child: InkWell(
                                  onTap: pickIcon,
                                  child: Row(
                                    children: [
                                      avatar(draft),
                                      Icon(
                                        Icons.keyboard_arrow_down,
                                        size: 16,
                                        color: muted,
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                            border: false,
                          ),
                        ),
                        Expanded(
                          child: field(
                            '名称',
                            input(name, '例如  写作助手', focus: nameFocus),
                          ),
                        ),
                      ],
                    ),
                    field(
                      'API Key',
                      Row(
                        spacing: 6,
                        children: [
                          Expanded(
                            child: Stack(
                              alignment: Alignment.centerLeft,
                              children: [
                                Opacity(
                                  opacity: overlay ? 0 : 1,
                                  child: input(
                                    secret,
                                    prompt,
                                    key: true,
                                    focus: keyFocus,
                                  ),
                                ),
                                if (overlay)
                                  IgnorePointer(
                                    child: Text(
                                      masked,
                                      style: label.copyWith(
                                        fontFamily: 'monospace',
                                        fontWeight: FontWeight.normal,
                                      ),
                                      maxLines: 1,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                          Tooltip(
                            message: reveal ? '隐藏密钥' : '显示完整密钥',
                            child: InkWell(
                              onTap: toggle,
                              child: SizedBox(
                                width: 22,
                                height: 30,
                                child: Icon(
                                  reveal
                                      ? Icons.visibility_outlined
                                      : Icons.visibility_off_outlined,
                                  size: 17,
                                  color: muted,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    field('API 端点', input(url, 'https://api.example.com/v1')),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 5,
                      children: [
                        Row(
                          children: [
                            const Text('使用 Responses API', style: label),
                            const Spacer(),
                            compactSwitch(responses, (v) {
                              responses = v;
                              changed();
                            }),
                          ],
                        ),
                        Text(
                          !responses
                              ? '转接到 /chat/completions，请保持 MuxWing 运行。'
                              : p == null
                              ? '保存后自动读取模型列表，请勾选要使用的模型。'
                              : '保存后在 API 配置中选择模型，勾选后自动保存。',
                          style: small.copyWith(color: muted, height: 1.5),
                        ),
                      ],
                    ),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 5,
                      children: [
                        Row(
                          children: [
                            const Icon(Icons.bolt_rounded, size: 17),
                            const SizedBox(width: 5),
                            const Text('快速模式', style: label),
                            const Spacer(),
                            Semantics(
                              label: '快速模式',
                              child: compactSwitch(fastMode, (v) {
                                fastMode = v;
                                changed();
                              }),
                            ),
                          ],
                        ),
                        Text(
                          '对支持的模型请求优先处理，服务商可能额外收费。适用于此配置的独立窗口和聚合订阅，保存后重启对应窗口生效。',
                          style: small.copyWith(color: muted, height: 1.5),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              feedback(),
            ],
          ),
        ),
        bar([
          button(
            testing ? '停止测试' : '测试连接',
            testConnection,
            link: true,
            icon: Icons.monitor_heart_outlined,
          ),
          const Spacer(),
          button('取消', cancel),
          button('保存', testing ? null : save, primary: true),
        ], bottom: true),
      ],
    );
  }
}
