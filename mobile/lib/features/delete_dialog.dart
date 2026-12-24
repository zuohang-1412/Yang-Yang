import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'identity/data/identity_repository.dart';

// Remove only our own route, even if a different page is now above it.
Future<bool?> sessionConfirmation({
  required BuildContext context,
  required WidgetBuilder builder,
  Listenable? invalid,
}) async {
  final navigator = Navigator.of(context, rootNavigator: true);
  final route = DialogRoute<bool>(context: context, builder: builder);
  void close() {
    if (route.isActive) navigator.removeRoute(route);
  }

  final session = IdentityRepository.sessionRevision;
  session.addListener(close);
  invalid?.addListener(close);
  try {
    return await navigator.push(route);
  } finally {
    session.removeListener(close);
    invalid?.removeListener(close);
  }
}

Future<bool?> confirmRemoval(
  BuildContext context,
  String impact, {
  bool localOnly = false,
  Widget? preview,
  ValueChanged<int>? onDays,
}) => sessionConfirmation(
  context: context,
  builder: (c) => AlertDialog(
    title: Text(localOnly ? '从我这里移除？' : '删除这条记录？'),
    scrollable: true,
    content: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        ?preview,
        Text(impact),
        if (onDays != null)
          DropdownButtonFormField<int>(
            initialValue: 30,
            decoration: const InputDecoration(labelText: '回收站期限'),
            items: [
              for (final d in [30, 7])
                DropdownMenuItem(value: d, child: Text('$d 天')),
            ],
            onChanged: (v) => onDays(v!),
          ),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(c, false),
        child: const Text('取消'),
      ),
      TextButton(
        onPressed: () => Navigator.pop(c, true),
        child: Text(localOnly ? '确认移除' : '确认删除'),
      ),
    ],
  ),
);

String trashTiming(String start, String end) {
  String local(String value) =>
      DateTime.parse(value).toLocal().toString().substring(0, 16);
  return '移入 ${local(start)} · 到期 ${local(end)}';
}

class TrashTile extends StatefulWidget {
  const TrashTile({
    super.key,
    this.preview,
    required this.end,
    required this.title,
    required this.subtitle,
    required this.restore,
    required this.onAction,
    required this.expired,
    this.clock = DateTime.now,
  });
  final Widget? preview;
  final DateTime end;
  final String title, subtitle, restore;
  final ValueChanged<String?>? onAction;
  final VoidCallback expired;
  final DateTime Function() clock;
  @override
  State<TrashTile> createState() => _TrashTileState();
}

class _TrashTileState extends State<TrashTile> with WidgetsBindingObserver {
  Timer? timer;
  final invalid = ValueNotifier(false);
  bool hidden = false;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    schedule();
  }

  @override
  void didUpdateWidget(TrashTile old) {
    super.didUpdateWidget(old);
    if (old.end != widget.end) schedule();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) setState(schedule);
  }

  void schedule() {
    timer?.cancel();
    final delay = widget.end.difference(widget.clock());
    hidden = delay <= Duration.zero;
    if (hidden) {
      invalid.value = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && hidden) widget.expired();
      });
    } else {
      timer = Timer(delay, () => setState(schedule));
    }
  }

  @override
  void dispose() {
    timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    invalid.dispose();
    super.dispose();
  }

  static const reasons = {
    'permanent': '永久删除',
    'legal': '依法删除',
    'withdraw': '撤回同意',
  };
  Future<void> confirm(String reason) async {
    final action = widget.onAction;
    final end = widget.end;
    invalid.value = false;
    final ok = await sessionConfirmation(
      invalid: invalid,
      context: context,
      builder: (c) => AlertDialog(
        title: Text('${reasons[reason]}？'),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (widget.preview != null) widget.preview!,
            Text(widget.title),
            const Text('立即清除这条原件和无其他引用的应用内副本，无法恢复。不会删除系统相册或他人已另存的副本。'),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('确认永久清除'),
          ),
        ],
      ),
    );
    if (mounted &&
        end == widget.end &&
        widget.onAction != null &&
        ok == true &&
        widget.clock().isBefore(widget.end)) {
      action?.call(reason);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (hidden || !widget.clock().isBefore(widget.end)) {
      return const SizedBox.shrink();
    }
    return ListTile(
      title: Text(widget.title),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (widget.preview != null) widget.preview!,
          Text(widget.subtitle),
          Wrap(
            children: [
              TextButton(
                onPressed: widget.onAction == null
                    ? null
                    : () => widget.onAction?.call(null),
                child: Text(widget.restore),
              ),
              for (final e in reasons.entries)
                TextButton(
                  onPressed: widget.onAction == null
                      ? null
                      : () => confirm(e.key),
                  child: Text(e.value),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
