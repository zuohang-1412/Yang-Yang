import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:local_auth/local_auth.dart';

import '../features/identity/data/identity_repository.dart';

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
  Timer? splash;
  bool ready = false,
      locked = true,
      settings = false,
      busy = false,
      failed = false,
      inactive = false;
  bool get hidden => locked || inactive || !ready;
  bool get enabled => flags & 1 != 0;
  @override
  void initState() {
    super.initState();
    splash = Timer(
      const Duration(milliseconds: 500),
      () => setState(() => splash = null),
    );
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
    splash?.cancel();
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
      settings = false;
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
    final contrast = flags & 4 != 0;
    final theme = Theme.of(context);
    final blocked = hidden || settings;
    widget.back.blocked = blocked;
    return MediaQuery(
      data: media.copyWith(
        highContrast: contrast || media.highContrast,
        textScaler: flags & 2 == 0
            ? media.textScaler
            : media.textScaler.clamp(minScaleFactor: 1.35),
      ),
      child: Theme(
        data: contrast
            ? theme.copyWith(
                colorScheme: ColorScheme.fromSeed(
                  seedColor: Colors.black,
                  contrastLevel: 1,
                ),
                scaffoldBackgroundColor: Colors.white,
              )
            : theme,
        child: Stack(
          fit: StackFit.expand,
          children: [
            Padding(
              padding: EdgeInsets.only(
                bottom: splash == null ? 48 + media.padding.bottom : 0,
              ),
              child: ExcludeFocus(
                excluding: blocked,
                child: ExcludeSemantics(
                  excluding: blocked,
                  child: Offstage(
                    offstage: blocked,
                    child: HomeMode(simple: simple, child: widget.child),
                  ),
                ),
              ),
            ),
            if (!blocked && splash == null)
              Positioned(
                right: 4,
                bottom: 0,
                child: SafeArea(
                  child: Material(
                    borderRadius: BorderRadius.circular(24),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          onPressed: cover,
                          icon: const Icon(
                            Icons.visibility_off,
                            semanticLabel: '一键遮挡',
                          ),
                        ),
                        IconButton(
                          onPressed: () {
                            FocusManager.instance.primaryFocus?.unfocus();
                            setState(() => settings = true);
                          },
                          icon: const Icon(
                            Icons.settings,
                            semanticLabel: '应用锁与长辈模式',
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            if (blocked)
              Scaffold(
                body: SafeArea(
                  child: ListView(
                    padding: const EdgeInsets.all(24),
                    children: [
                      if (hidden) ...[
                        const Text('内容已遮挡'),
                        if (ready && !inactive)
                          FilledButton(
                            onPressed: busy ? null : () => apply(),
                            child: Text(enabled ? '验证并查看' : '解除遮挡'),
                          ),
                        if (!ready && failed)
                          TextButton(
                            onPressed: load,
                            child: const Text('重新读取设置'),
                          ),
                      ] else ...[
                        const Text('应用锁与长辈模式'),
                        const Text('设置仅在本机生效。能通过本机系统验证的人均可解锁。'),
                        for (final item in {
                          1: '应用锁',
                          2: '增大字号',
                          4: '高对比度',
                          8: '简明首页',
                        }.entries)
                          SwitchListTile(
                            title: Text(item.value),
                            value: flags & item.key != 0,
                            onChanged: busy ? null : (_) => apply(item.key),
                          ),
                        FilledButton(
                          onPressed: busy
                              ? null
                              : () => setState(() {
                                  settings = false;
                                  failed = false;
                                }),
                          child: const Text('完成'),
                        ),
                      ],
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

  bool get simple => flags & 8 != 0;
}

bool simpleHome(BuildContext context) =>
    context.dependOnInheritedWidgetOfExactType<HomeMode>()?.simple ?? false;

class HomeMode extends InheritedWidget {
  const HomeMode({super.key, required this.simple, required super.child});
  final bool simple;
  @override
  bool updateShouldNotify(HomeMode oldWidget) => simple != oldWidget.simple;
}
