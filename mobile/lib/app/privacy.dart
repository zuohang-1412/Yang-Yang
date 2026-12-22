import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:local_auth/local_auth.dart';

import '../features/identity/data/identity_repository.dart';
import 'design.dart';

class PrivacyBack extends RootBackButtonDispatcher {
  bool blocked = true;
  @override
  Future<bool> didPopRoute() async => blocked || await super.didPopRoute();
}

class Privacy extends StatefulWidget {
  const Privacy({
    super.key,
    required this.back,
    required this.reset,
    required this.child,
  });
  final PrivacyBack back;
  final VoidCallback reset;
  final Widget child;
  @override
  State<Privacy> createState() => _PrivacyState();
}

class _PrivacyState extends State<Privacy> with WidgetsBindingObserver {
  static const vault = FlutterSecureStorage(
    iOptions: IOSOptions(
      accessibility: KeychainAccessibility.unlocked_this_device,
    ),
  );
  static const key = 'yangyang.device.display.v1';
  static const channel = MethodChannel('yangyang/privacy');
  final auth = LocalAuthentication();
  int flags = 0, epoch = 0;
  Completer<void>? resumed;
  bool ready = false,
      locked = true,
      busy = false,
      failed = false,
      inactive = false;
  bool get hidden => locked || inactive || !ready;
  bool get enabled => flags & 1 != 0;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    IdentityRepository.sessionRevision.addListener(changed);
    channel.setMethodCallHandler((call) async {
      if (call.method != 'active') return false;
      await WidgetsBinding.instance.endOfFrame;
      await WidgetsBinding.instance.endOfFrame;
      return mounted;
    });
    load();
  }

  @override
  void dispose() {
    channel.setMethodCallHandler(null);
    IdentityRepository.sessionRevision.removeListener(changed);
    WidgetsBinding.instance.removeObserver(this);
    resumed?.complete();
    super.dispose();
  }

  Future<void> load() async {
    try {
      final value = int.parse(await vault.read(key: key) ?? '0');
      if (value < 0 || value > 15) throw const FormatException();
      if (mounted) {
        setState(() {
          flags = value;
          ready = true;
          locked = enabled;
          failed = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => failed = true);
    }
  }

  void changed() {
    epoch++;
    if (enabled || busy) {
      cover();
      widget.reset();
    }
  }

  void cover() {
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      epoch++;
      locked = true;
      failed = false;
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    setState(() => inactive = state != AppLifecycleState.resumed);
    if (!inactive) {
      resumed?.complete();
      resumed = null;
    }
    if (inactive) {
      FocusManager.instance.primaryFocus?.unfocus();
      if (!busy ||
          state == AppLifecycleState.paused ||
          state == AppLifecycleState.hidden) {
        epoch++;
        if (enabled) cover();
      }
    }
  }

  Future<void> apply([int? bit]) async {
    if (busy) return;
    final ticket = epoch;
    setState(() {
      busy = true;
      failed = false;
    });
    try {
      if (bit == 1 || bit == null && enabled) {
        final ok = await auth.authenticate(localizedReason: '验证本机身份以访问秧秧');
        // 系统验证可能在窗口重新获得焦点前完成。后台和换号仍会作废本次验证。
        if (mounted && inactive && ok && ticket == epoch) {
          await (resumed ??= Completer<void>()).future;
        }
        if (!mounted || ticket != epoch || inactive) return;
        if (!ok) {
          failed = true;
          return;
        }
      }
      if (bit == null) {
        locked = false;
        return;
      }
      final next = flags ^ bit;
      await vault.write(key: key, value: '$next');
      if (bit == 1 && enabled && (ticket != epoch || !mounted || inactive)) {
        locked = true;
        await vault.write(key: key, value: '$flags');
        return;
      }
      flags = next;
      if (ticket != epoch && enabled) locked = true;
    } catch (_) {
      failed = true;
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final contrast = media.highContrast || flags & 4 != 0;
    final theme = Theme.of(context);
    final blocked = hidden;
    widget.back.blocked = blocked;
    return MediaQuery(
      data: media.copyWith(
        highContrast: contrast,
        textScaler: flags & 2 == 0
            ? media.textScaler
            : media.textScaler.clamp(minScaleFactor: 1.35),
      ),
      child: Theme(
        data: contrast ? _highContrast(theme) : theme,
        child: Stack(
          fit: StackFit.expand,
          children: [
            // 由页面的 SafeArea 保护内容，整页背景始终铺到窗口底边。
            ExcludeFocus(
              excluding: blocked,
              child: ExcludeSemantics(
                excluding: blocked,
                child: Offstage(
                  offstage: blocked,
                  child: _PrivacyScope(
                    flags: flags,
                    busy: busy,
                    failed: failed,
                    toggle: apply,
                    cover: cover,
                    child: widget.child,
                  ),
                ),
              ),
            ),
            if (blocked)
              Scaffold(
                body: inactive || (!ready && !failed)
                    ? null
                    : SafeArea(
                        child: ListView(
                          padding: const EdgeInsets.all(24),
                          children: [
                            const Text('内容已遮挡'),
                            if (ready)
                              FilledButton(
                                onPressed: busy ? null : () => apply(),
                                child: Text(enabled ? '验证并查看' : '解除遮挡'),
                              )
                            else
                              TextButton(
                                onPressed: load,
                                child: const Text('重新读取设置'),
                              ),
                            if (failed) const Text('操作未完成，请检查设备锁屏设置后重试。'),
                          ],
                        ),
                      ),
              ),
          ],
        ),
      ),
    );
  }
}

ThemeData _highContrast(ThemeData theme) {
  final fields = theme.inputDecorationTheme;
  return theme.copyWith(
    colorScheme: ColorScheme.fromSeed(seedColor: Leaf.green, contrastLevel: 1),
    scaffoldBackgroundColor: Colors.white,
    inputDecorationTheme: fields.copyWith(
      enabledBorder: fields.enabledBorder?.copyWith(
        borderSide: const BorderSide(color: Leaf.ink, width: 2),
      ),
      focusedBorder: fields.focusedBorder?.copyWith(
        borderSide: const BorderSide(color: Leaf.green, width: 3),
      ),
      labelStyle: fields.labelStyle?.copyWith(color: Leaf.ink),
      hintStyle: fields.hintStyle?.copyWith(color: Leaf.ink),
    ),
  );
}

// 沿用设备上的四个独立设置，升级时不重置已启用的锁或阅读偏好。
class _PrivacyScope extends InheritedWidget {
  const _PrivacyScope({
    required this.flags,
    required this.busy,
    required this.failed,
    required this.toggle,
    required this.cover,
    required super.child,
  });

  final int flags;
  final bool busy;
  final bool failed;
  final ValueChanged<int> toggle;
  final VoidCallback cover;

  static _PrivacyScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_PrivacyScope>();

  @override
  bool updateShouldNotify(_PrivacyScope oldWidget) =>
      flags != oldWidget.flags ||
      busy != oldWidget.busy ||
      failed != oldWidget.failed;
}

bool simpleHome(BuildContext context) =>
    (_PrivacyScope.maybeOf(context)?.flags ?? 0) & 8 != 0;

class CoverButton extends StatelessWidget {
  const CoverButton({super.key});

  @override
  Widget build(BuildContext context) {
    final state = _PrivacyScope.maybeOf(context);
    if (state == null) return const SizedBox.shrink();
    return IconButton(
      tooltip: '一键遮挡',
      onPressed: state.cover,
      icon: const Icon(Icons.visibility_off_outlined),
    );
  }
}

class PrivacySettingsTile extends StatelessWidget {
  const PrivacySettingsTile({super.key});

  @override
  Widget build(BuildContext context) {
    if (_PrivacyScope.maybeOf(context) == null) return const SizedBox.shrink();
    return ListTile(
      leading: const Icon(Icons.tune_rounded),
      title: const Text('隐私与显示'),
      trailing: const Icon(Icons.chevron_right_rounded),
      onTap: () => Navigator.of(
        context,
      ).push(MaterialPageRoute<void>(builder: (_) => const _PrivacySettings())),
    );
  }
}

class _PrivacySettings extends StatelessWidget {
  const _PrivacySettings();

  @override
  Widget build(BuildContext context) {
    final state = _PrivacyScope.maybeOf(context)!;
    Widget option(int bit, String label, String description) => SwitchListTile(
      title: Text(label),
      subtitle: Text(description),
      value: state.flags & bit != 0,
      onChanged: state.busy ? null : (_) => state.toggle(bit),
    );

    return Scaffold(
      appBar: AppBar(title: const Text('隐私与显示')),
      body: SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 500),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Text('仅在这台设备上生效，所有账号共用。', style: Leaf.caption),
                  const SizedBox(height: 14),
                  Surface(
                    padding: 2,
                    child: Column(
                      children: [
                        option(1, '应用锁', '打开或切回秧秧时，需要通过手机的身份验证。'),
                        const Divider(height: 1),
                        option(8, '简明首页', '保留提醒、日记、待办和个人空间，收起首页预览和助手。'),
                      ],
                    ),
                  ),
                  const SizedBox(height: 14),
                  ExpansionTile(
                    title: const Text('阅读显示'),
                    subtitle: Text(state.flags & 6 == 0 ? '跟随系统' : '已单独调整'),
                    childrenPadding: EdgeInsets.zero,
                    children: [
                      option(2, '增大字号', '仅在秧秧内放大较小的文字，保留系统设置的更大字号。'),
                      option(4, '高对比度', '加深文字和输入框边线，让内容更容易看清。'),
                    ],
                  ),
                  if (state.failed) const Text('未能更改设置，请重试。'),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
