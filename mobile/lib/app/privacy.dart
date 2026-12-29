import '../features/lock_entry.dart';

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
  int epoch = 0;
  bool enabled = false;
  Completer<void>? resumed;
  bool ready = false,
      locked = true,
      busy = false,
      failed = false,
      inactive = false;
  bool get hidden => locked || inactive || !ready;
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
          // 兼容旧版四位设置。只读最低位的应用锁，忽略已停用的显示偏好。
          enabled = value.isOdd;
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
    LockEntry.revoke();
    // 会话边界同样适用于未开启应用锁的共用设备。
    imageCache.clear();
    imageCache.clearLiveImages();
    epoch++;
    if (enabled || busy) {
      if (enabled) _lock();
      widget.reset();
    }
  }

  void _lock() {
    LockEntry.revoke();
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
        if (enabled) _lock();
      }
    }
  }

  Future<void> authenticate({bool? newLockState}) async {
    if (busy) return;
    final ticket = epoch;
    setState(() {
      busy = true;
      failed = false;
    });
    try {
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
      if (newLockState == null) {
        locked = false;
        return;
      }
      await vault.write(key: key, value: newLockState ? '1' : '0');
      if (!newLockState && (ticket != epoch || !mounted || inactive)) {
        locked = true;
        await vault.write(key: key, value: '1');
        return;
      }
      enabled = newLockState;
      if (ticket != epoch && enabled) locked = true;
    } catch (_) {
      failed = true;
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final blocked = hidden;
    widget.back.blocked = blocked;
    return Theme(
      data: MediaQuery.highContrastOf(context) ? _highContrast(theme) : theme,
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
                  enabled: enabled,
                  busy: busy,
                  failed: failed,
                  toggle: (value) => authenticate(newLockState: value),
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
                          Text(ready ? '秧秧已锁定' : '暂时无法读取隐私设置'),
                          if (ready)
                            FilledButton(
                              onPressed: busy ? null : authenticate,
                              child: const Text('验证并查看'),
                            )
                          else
                            TextButton(
                              onPressed: load,
                              child: const Text('重新读取设置'),
                            ),
                          if (ready && failed) const Text('验证未完成，请重试。'),
                        ],
                      ),
                    ),
            ),
        ],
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

class _PrivacyScope extends InheritedWidget {
  const _PrivacyScope({
    required this.enabled,
    required this.busy,
    required this.failed,
    required this.toggle,
    required super.child,
  });

  final bool enabled;
  final bool busy;
  final bool failed;
  final ValueChanged<bool> toggle;

  static _PrivacyScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_PrivacyScope>();

  @override
  bool updateShouldNotify(_PrivacyScope oldWidget) =>
      enabled != oldWidget.enabled ||
      busy != oldWidget.busy ||
      failed != oldWidget.failed;
}

class AppLockTile extends StatelessWidget {
  const AppLockTile({this.compact = false, super.key});
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final state = _PrivacyScope.maybeOf(context);
    if (state == null) return const SizedBox.shrink();
    return SwitchListTile(
      secondary: compact
          ? Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(
                color: Leaf.mint,
                borderRadius: BorderRadius.circular(11),
              ),
              child: const Icon(
                Icons.face_retouching_natural_outlined,
                size: 20,
                color: Leaf.green,
              ),
            )
          : null,
      title: const Text('应用锁'),
      subtitle: compact && !state.failed
          ? null
          : Text(state.failed ? '未能更改应用锁，请重试。' : '打开或切回秧秧时需要验证身份。本机所有账号共用。'),
      value: state.enabled,
      onChanged: state.busy
          ? null
          : (value) async {
              if (compact && value) {
                final yes = await showDialog<bool>(
                  context: context,
                  builder: (ctx) => AlertDialog(
                    title: const Text('开启应用锁？'),
                    content: const Text('打开或切回秧秧时需要验证身份。本机所有账号共用。'),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.pop(ctx, false),
                        child: const Text('取消'),
                      ),
                      FilledButton(
                        onPressed: () => Navigator.pop(ctx, true),
                        child: const Text('验证并开启'),
                      ),
                    ],
                  ),
                );
                if (!context.mounted || yes != true) return;
              }
              state.toggle(value);
            },
    );
  }
}
