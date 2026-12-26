part of 'host_view.dart';

Future<void> showHostSettings(BuildContext context, StartupAction startup) =>
    showDialog<void>(
      context: context,
      barrierColor: const Color(0x99070a0b),
      builder: (_) => _SettingsDialog(startup),
    );

class _SettingsDialog extends StatefulWidget {
  const _SettingsDialog(this.startup);
  final StartupAction startup;

  @override
  State<_SettingsDialog> createState() => _SettingsDialogState();
}

class _SettingsDialogState extends State<_SettingsDialog> {
  static const _rowHeight = 58.0;

  StartupMode? mode;
  bool busy = false;
  String? error;

  @override
  void initState() {
    super.initState();
    _apply(null);
  }

  Future<void> _apply(StartupMode? request) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final confirmed = await widget.startup(request);
      if (mounted) setState(() => mode = confirmed);
    } catch (cause) {
      if (!mounted) return;
      setState(() {
        error = cause is StartupError ? cause.message : '无法确认开机自启动状态，请重试。';
      });
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Widget _option(
    String icon,
    String title,
    bool value,
    ValueChanged<bool>? change,
  ) {
    final available = change != null && error == null;
    // Flutter's default hovered thumb can match our mint track.
    WidgetStateProperty<Color> colors(Color on, Color off) =>
        WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected) ? on : off,
        );

    final toggle = Switch(
      value: value,
      onChanged: available && !busy ? change : null,
      padding: EdgeInsets.zero,
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      overlayColor: const WidgetStatePropertyAll(Colors.transparent),
      thumbColor: colors(
        const Color(0xff143b32),
        available ? const Color(0xffe0e9e6) : muted,
      ),
      trackColor: colors(
        available ? accent : muted,
        available ? const Color(0xff374342) : const Color(0xff242c2e),
      ),
      trackOutlineColor: colors(
        Colors.transparent,
        available ? const Color(0xff81918e) : const Color(0xff414d4c),
      ),
      trackOutlineWidth: const WidgetStatePropertyAll(1.5),
    );

    return MergeSemantics(
      child: InkWell(
        // Keep keyboard focus during a save. _apply guards repeat activations.
        onTap: available ? () => change(!value) : null,
        hoverColor: const Color(0x12b2ecd7),
        focusColor: const Color(0x16b2ecd7),
        highlightColor: const Color(0x1ab2ecd7),
        splashFactory: NoSplash.splashFactory,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: _rowHeight),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 6, 10, 6),
            child: Row(
              children: [
                _LineIcon(icon, size: 18, color: available ? accent : muted),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    title,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w500,
                      color: available ? null : muted,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                // Let the row handle focus and keep the full switch drag target.
                Builder(
                  builder: (context) => DecoratedBox(
                    decoration: ShapeDecoration(
                      shape: StadiumBorder(
                        side: Focus.of(context).hasFocus
                            ? const BorderSide(color: accent, width: 2)
                            : BorderSide.none,
                      ),
                    ),
                    child: ExcludeFocus(
                      child: Transform.scale(
                        scale: .75,
                        transformHitTests: false,
                        child: toggle,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final started = mode != null && mode != StartupMode.off;
    final saving = busy && mode != null;
    return PopScope(
      canPop: !saving,
      child: Dialog(
        backgroundColor: const Color(0xff191f21),
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: const BorderSide(color: Color(0x14ffffff)),
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 392),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(22, 14, 22, 22),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Text(
                      '设置',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const Spacer(),
                    if (saving)
                      const SizedBox.square(
                        dimension: 15,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    IconButton(
                      tooltip: '关闭设置',
                      onPressed: saving ? null : () => Navigator.pop(context),
                      style: IconButton.styleFrom(
                        foregroundColor: muted,
                        hoverColor: const Color(0x14b2ecd7),
                      ),
                      icon: const _LineIcon('close', size: 18),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                if (mode == null && busy)
                  const SizedBox(
                    height: _rowHeight * 2 + 1,
                    child: Center(
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  )
                else if (mode != null)
                  Material(
                    color: const Color(0xff111719),
                    borderRadius: BorderRadius.circular(12),
                    clipBehavior: Clip.antiAlias,
                    child: Column(
                      children: [
                        _option(
                          'power',
                          '开机自启动',
                          started,
                          (on) =>
                              _apply(on ? StartupMode.tray : StartupMode.off),
                        ),
                        const Divider(
                          height: 1,
                          thickness: 1,
                          indent: 16,
                          endIndent: 16,
                          color: Color(0x10ffffff),
                        ),
                        _option(
                          'tray',
                          '自启动时收起到托盘',
                          mode == StartupMode.tray,
                          started
                              ? (on) => _apply(
                                  on ? StartupMode.tray : StartupMode.window,
                                )
                              : null,
                        ),
                      ],
                    ),
                  ),
                if (error != null) ...[
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: Semantics(
                          liveRegion: true,
                          child: Text(
                            error!,
                            style: const TextStyle(
                              color: Color(0xffe5aea3),
                              fontSize: 13,
                              height: 1.5,
                            ),
                          ),
                        ),
                      ),
                      TextButton(
                        onPressed: () => _apply(null),
                        child: const Text('重试'),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
