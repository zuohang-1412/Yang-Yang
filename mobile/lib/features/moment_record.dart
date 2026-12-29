import 'package:material_ui/material_ui.dart';

import '../app/design.dart';
import 'moment.dart';

IconData _privacyIcon(bool shared) =>
    shared ? Icons.people_outline_rounded : Icons.lock_outline_rounded;

/// A timeline row has one destination. An optional leading control (e.g.
/// check off a task) has its own hit target without moving the title.
class MomentRow extends StatelessWidget {
  const MomentRow({
    super.key,
    required this.kind,
    required this.title,
    required this.onTap,
    required this.shared,
    this.meta,
    this.value,
    this.leading,
    this.done = false,
    this.reminder = false,
    this.tileKey,
  });

  final MomentKind kind;
  final String title;
  final VoidCallback? onTap;
  final bool shared, done, reminder;
  final Widget? leading;
  final Key? tileKey;
  final String? meta, value;

  @override
  Widget build(BuildContext context) => Card(
    margin: const EdgeInsets.only(bottom: 10),
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(16),
      side: const BorderSide(color: Leaf.line),
    ),
    clipBehavior: Clip.antiAlias,
    child: InkWell(
      key: tileKey,
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 62),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(9, 6, 10, 6),
          child: Row(
            children: [
              SizedBox.square(
                dimension: 44,
                child: Center(
                  child:
                      leading ??
                      Container(
                        width: 34,
                        height: 34,
                        decoration: BoxDecoration(
                          color: kind.tint,
                          borderRadius: BorderRadius.circular(11),
                        ),
                        child: Icon(
                          kind.icon,
                          color: kind.tone,
                          size: 19,
                          semanticLabel: kind.label,
                        ),
                      ),
                ),
              ),
              const SizedBox(width: 5),
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Leaf.title.copyWith(
                    fontSize: 17,
                    color: done ? Leaf.soft : Leaf.ink,
                    decoration: done ? TextDecoration.lineThrough : null,
                  ),
                ),
              ),
              if (reminder)
                const Icon(
                  Icons.notifications_active_outlined,
                  color: Leaf.green,
                  size: 15,
                  semanticLabel: '已开启到时提醒',
                ),
              if (value != null || (meta?.isNotEmpty ?? false))
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: MediaQuery.sizeOf(context).width * .36,
                  ),
                  child: Padding(
                    padding: const EdgeInsets.only(left: 6),
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (value != null)
                            Text(
                              value!,
                              style: Leaf.title.copyWith(
                                fontSize: 15,
                                color: kind.tone,
                              ),
                            ),
                          if (value != null && meta != null)
                            const SizedBox(width: 8),
                          if (meta != null)
                            Text(
                              meta!,
                              style: Leaf.caption.copyWith(fontSize: 13),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              const SizedBox(width: 10),
              Icon(
                _privacyIcon(shared),
                color: shared ? Leaf.green : Leaf.soft,
                size: 17,
                semanticLabel: shared ? '已分享' : '仅自己可见',
              ),
              const SizedBox(width: 4),
              Icon(
                Icons.chevron_right_rounded,
                color: Leaf.soft,
                size: 21,
                semanticLabel: '查看${kind.label}详情',
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

Widget recordAction(
  String label,
  VoidCallback? onTap, {
  Key? key,
  bool danger = false,
  bool locked = false,
}) => Expanded(
  child: TextButton(
    key: key,
    onPressed: locked ? null : onTap,
    style: TextButton.styleFrom(
      minimumSize: const Size(0, 46),
      padding: const EdgeInsets.symmetric(horizontal: 3),
      foregroundColor: danger ? Leaf.clay : Leaf.green,
    ),
    child: FittedBox(fit: BoxFit.scaleDown, child: Text(label, maxLines: 1)),
  ),
);

Future<bool> confirmDiscardRecord(
  BuildContext context, {
  ValueChanged<Route<dynamic>>? onShown,
}) async =>
    await showDialog<bool>(
      context: context,
      builder: (ctx) {
        onShown?.call(ModalRoute.of(ctx)!);
        return AlertDialog(
          title: const Text('放弃未保存的修改？'),
          content: const Text('离开后，本次未保存的输入会丢失。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('继续编辑'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('放弃修改'),
            ),
          ],
        );
      },
    ) ??
    false;

class RecordEditPage<T> extends StatefulWidget {
  const RecordEditPage({
    super.key,
    required this.kind,
    required this.hint,
    required this.hasDraft,
    required this.fields,
    required this.onSave,
  });

  final MomentKind kind;
  final String hint;
  final bool Function() hasDraft;
  final Widget Function(Future<void> Function(T) save) fields;

  /// A non-null message keeps the form available for correction.
  final Future<String?> Function(T) onSave;

  @override
  State<RecordEditPage<T>> createState() => _RecordEditPageState<T>();
}

class _RecordEditPageState<T> extends State<RecordEditPage<T>> {
  bool saving = false, leaving = false;
  String? error;

  Route<dynamic>? _discardDialog;

  @override
  void dispose() {
    // The source record can disappear while confirmation is still on top.
    final dialog = _discardDialog;
    if (dialog != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (dialog.isActive) dialog.navigator?.removeRoute(dialog);
      });
    }
    super.dispose();
  }

  Future<void> back() async {
    if (saving || leaving) return;
    leaving = true;
    final discard =
        !widget.hasDraft() ||
        await confirmDiscardRecord(
          context,
          onShown: (route) => _discardDialog = route,
        );
    _discardDialog = null;
    if (mounted && discard && ModalRoute.of(context)?.isCurrent == true) {
      Navigator.pop(context);
    }
    leaving = false;
  }

  Future<void> save(T value) async {
    if (saving || leaving) return;
    setState(() {
      saving = true;
      error = null;
    });
    try {
      final issue = await widget.onSave(value);
      if (!mounted) return;
      if (issue == null && ModalRoute.of(context)?.isCurrent == true) {
        Navigator.pop(context);
      } else {
        error = issue;
      }
    } catch (_) {
      error = '未能确认修改，请返回详情核对。';
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: false,
    onPopInvokedWithResult: (popped, _) {
      if (!popped) back();
    },
    child: Scaffold(
      appBar: AppBar(
        leading: IconButton(
          tooltip: '返回',
          onPressed: saving ? null : back,
          icon: const Icon(Icons.arrow_back_ios_new_rounded),
        ),
        centerTitle: false,
        titleSpacing: 0,
        title: Text('编辑记录', style: Leaf.title.copyWith(fontSize: 28)),
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(18, 6, 18, 24),
          children: [
            Text(widget.hint, style: Leaf.caption),
            const SizedBox(height: 16),
            Text(widget.kind.label, style: Leaf.title.copyWith(fontSize: 18)),
            const SizedBox(height: 8),
            AbsorbPointer(absorbing: saving, child: widget.fields(save)),
            if (saving) const LinearProgressIndicator(),
            if (error != null)
              Text(error!, style: const TextStyle(color: Leaf.clay)),
          ],
        ),
      ),
    ),
  );
}

class RecordPage extends StatelessWidget {
  const RecordPage({
    super.key,
    required this.kind,
    required this.title,
    this.date,
    this.shared = false,
    this.visibility = '仅自己可见',
    this.subject,
    this.hasDraft = false,
    this.actions,
    required this.children,
  });
  final MomentKind kind;
  final String title, visibility;
  final String? date, subject;
  final bool shared, hasDraft;
  final Widget? actions;
  final List<Widget> children;
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text('${kind.label}详情')),
    body: SafeArea(
      child: ListView(
        padding: const EdgeInsets.fromLTRB(22, 16, 22, 32),
        children: [
          Text(title, style: Leaf.title.copyWith(fontSize: 24)),
          const SizedBox(height: 10),
          if (date != null) Text(date!, style: Leaf.caption),
          const SizedBox(height: 4),
          Row(
            children: [
              Icon(
                _privacyIcon(shared),
                color: shared ? Leaf.green : Leaf.soft,
                size: 16,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  visibility,
                  style: Leaf.caption.copyWith(
                    color: shared ? Leaf.green : Leaf.soft,
                  ),
                ),
              ),
            ],
          ),
          if (subject != null && subject != '自己' && subject!.isNotEmpty)
            Text(subject!, style: Leaf.caption),
          if (hasDraft) const Text('有私密草稿待核对', style: Leaf.caption),
          if (children.isNotEmpty) const Divider(height: 36),
          ...children,
        ],
      ),
    ),
    bottomNavigationBar: actions == null
        ? null
        : ColoredBox(
            color: Colors.white,
            child: SafeArea(
              top: false,
              minimum: const EdgeInsets.fromLTRB(10, 4, 10, 8),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [const Divider(height: 14), actions!],
              ),
            ),
          ),
  );
}

/// Keep the pushed page in sync with its source row. Revoking a share,
/// removing a row or leaving the app dismisses its reader.
class RecordLink extends StatefulWidget {
  const RecordLink({
    super.key,
    required this.row,
    required this.detail,
    this.identity,
    this.onClosed,
  }) : _editing = false;

  RecordLink.edit({
    super.key,
    required Widget Function() page,
    required bool locked,
    this.identity,
    this.onClosed,
  }) : _editing = true,
       row = ((open) => recordAction('修改记录', open, locked: locked)),
       detail = ((_) => page());

  final bool _editing;
  final Widget Function(VoidCallback open) row;
  final WidgetBuilder detail;
  final Object? identity;
  final VoidCallback? onClosed;
  @override
  State<RecordLink> createState() => _RecordLinkState();
}

class _RecordLinkState extends State<RecordLink> with WidgetsBindingObserver {
  Route<void>? reader;
  ValueNotifier<RecordLink>? displayed;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  void _close() {
    final route = reader;
    reader = null;
    displayed = null;
    if (route == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (route.isActive) route.navigator?.removeRoute(route);
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) _close();
  }

  @override
  void didUpdateWidget(RecordLink oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.identity != oldWidget.identity) {
      _close();
    } else if (displayed != null) {
      // The pushed route lives outside this list. Reflect share changes and
      // busy controls there once the timeline has finished rebuilding.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) displayed?.value = widget;
      });
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _close();
    super.dispose();
  }

  Future<void> _read() async {
    if (reader != null) return;
    // Editors own a snapshot. Refreshing the reader must not replace a draft
    // or change the revision against which it will be saved.
    final editor = widget._editing ? widget.detail(context) : null;
    final closed = widget._editing ? widget.onClosed : null;
    final data = ValueNotifier(widget);
    final route = MaterialPageRoute<void>(
      builder: (context) =>
          editor ??
          ValueListenableBuilder(
            valueListenable: data,
            builder: (context, record, _) => record.detail(context),
          ),
    );
    reader = route;
    if (editor == null) displayed = data;
    await Navigator.of(context).push(route);
    closed?.call();
    if (identical(reader, route)) {
      reader = null;
      displayed = null;
      if (mounted && editor == null) widget.onClosed?.call();
    }
    await route.completed;
    data.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.row(_read);
}

/// While an item selected from the overview is reconciled with its source,
/// never show a previously loaded record as a fallback.
class RecordStatus extends StatelessWidget {
  const RecordStatus(this.kind, {super.key, this.message});
  final MomentKind kind;
  final String? message;
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text('${kind.label}详情')),
    body: Center(
      child: message == null
          ? const CircularProgressIndicator()
          : Text(message!),
    ),
  );
}
