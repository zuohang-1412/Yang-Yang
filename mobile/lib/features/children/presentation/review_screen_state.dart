import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../api/transport.dart';

/// 两个复核入口共用的前台核验。离开时清空名单，回来只重查，不重放操作。
abstract class ReviewScreenState<W extends ConsumerStatefulWidget, T>
    extends ConsumerState<W>
    with WidgetsBindingObserver {
  T? details;
  bool busy = false;
  String? message;
  DialogRoute<bool>? _dialog;
  bool _foreground = true;
  int _generation = 0;

  Future<T> readLatest();
  void onLatest(T latest) {}
  String get readError;
  String get submitError;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(refresh());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final active = state == AppLifecycleState.resumed;
    if (_foreground == active) return;
    _foreground = active;
    if (active) {
      unawaited(refresh());
      return;
    }

    _generation++;
    // 只关闭本页打开的确认框，避免误退其他路由。
    final dialog = _dialog;
    if (dialog != null && dialog.isActive) {
      dialog.navigator?.removeRoute(dialog);
    }
    setState(() {
      details = null;
      message = null;
    });
  }

  Future<bool> confirm(WidgetBuilder builder) async {
    if (busy || !_foreground || _dialog != null || details == null) {
      return false;
    }
    final generation = _generation;
    final route = DialogRoute<bool>(context: context, builder: builder);
    _dialog = route;
    try {
      final accepted = await Navigator.of(
        context,
        rootNavigator: true,
      ).push(route);
      return mounted && generation == _generation && accepted == true;
    } finally {
      _dialog = null;
    }
  }

  Future<void> refresh({Future<String?> Function()? submit}) async {
    if (busy || !_foreground) return;
    final generation = _generation;
    setState(() {
      busy = true;
      details = null;
      message = null;
    });
    try {
      final result = submit == null ? null : await submit();
      if (!mounted || generation != _generation) return;
      final latest = await readLatest();
      if (!mounted || generation != _generation) return;
      onLatest(latest);
      details = latest;
      message = result;
    } on ApiFailure catch (error) {
      if (!mounted || generation != _generation) return;
      if (error.code == 'sign_in_required') {
        context.go('/');
        return;
      }
      message = submit == null ? readError : submitError;
    } on PlatformException {
      if (generation == _generation) message = '请解锁设备后刷新。';
    } finally {
      if (mounted) {
        setState(() => busy = false);
        // 上次读写尚未完成就回到前台时，等待它结束，再核对当前账号与权限。
        if (_foreground && generation != _generation) unawaited(refresh());
      }
    }
  }
}
