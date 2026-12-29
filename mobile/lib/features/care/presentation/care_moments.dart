part of '../../diary.dart';

const _careTitles = {'sleep': '睡眠', 'food': '饮食', 'bowel': '排便'};
const _careIcons = {
  'sleep': Icons.bedtime_outlined,
  'food': Icons.restaurant_rounded,
  'bowel': Icons.water_drop_outlined,
};

typedef _CareKey = ({String family, String ref, bool elder});
typedef _CareChild = ({_CareKey key, String label, BasicCareBoard board});

class _CareEntry {
  _CareEntry(this.child, this.row)
    : date = DateTime.parse(row.occurred).toLocal();
  final _CareChild child;
  final BasicCareItem row;
  final DateTime date;
  String get title => '${child.label} · ${_careTitles[row.category]}';
  String get amount {
    if (row.category == 'bowel') return row.note;
    if (row.quantity == 0) return '睡眠中';
    final qty = row.quantity == row.quantity.toInt()
        ? row.quantity.toInt()
        : row.quantity;
    return '$qty ${row.unit}';
  }

  String get description => [
    amount,
    if (row.category == 'food' && row.note.isNotEmpty) row.note,
  ].join(' · ');
}

// Care is fetched for the active account only. Never copy it to the diary
// store, archive, sharing queue or search index.
class _CareTimeline {
  _CareTimeline(this.host);
  final _DiaryState host;
  Map<_CareKey, String>? _scopes;
  Map<_CareKey, _CareChild> _children = {};
  _CareKey? selected;
  Timer? _timer;
  int _generation = 0;
  bool _writing = false, _disabled = false, _ready = false;
  String? _error;
  Route<dynamic>? _dialog;
  _CareEntry? _deleting;
  bool get hasChildren => _children.isNotEmpty;
  _CareKey? _draftChild;
  String? _draftKind;
  var _editor = GlobalKey<_CareEditorState>();
  bool get _creating => host._specialComposer == MomentKind.care;
  bool get saving => _creating && _writing;
  bool get hasDraft => _creating && (_editor.currentState?.hasDraft ?? false);

  void resetDraft() {
    _draftChild = null;
    _draftKind = null;
    _editor = GlobalKey<_CareEditorState>();
  }

  bool get _inScope =>
      host.active &&
      host.owner != null &&
      host.modern &&
      (host.view == DiaryView.history || _creating) &&
      (WidgetsBinding.instance.lifecycleState == null ||
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed);
  bool get _active => _inScope && host.updates.unlocked();
  bool get _visible =>
      _creating ||
      (host.sharing == MomentSharing.all &&
          (host.category == MomentKind.all ||
              host.category == MomentKind.care));

  void refreshIfVisible() {
    if (_visible) {
      unawaited(refresh());
    } else {
      clear();
    }
  }

  String get _empty =>
      _error ??
      (_disabled ? '家长已关闭照护权限。恢复后可以继续查看和记录。' : '暂无可照护的孩子。请先在「家人」确认与孩子的关系。');

  void _dismiss() {
    final route = _dialog;
    _dialog = null;
    _deleting = null;
    if (route != null && route.isActive) route.navigator?.removeRoute(route);
  }

  void dispose() {
    _timer?.cancel();
    _generation++;
  }

  void clear({bool keepFilter = false}) {
    dispose();
    resetDraft();
    _dismiss();
    _children = {};
    _scopes = null;
    _disabled = _ready = _writing = false;
    _error = null;
    if (!keepFilter) selected = null;
  }

  Future<Map<_CareKey, String>> _discover(ApiClient api, String token) async {
    final (homes, relatives) = await (
      api.myFamilies(token),
      api.myElderFamilies(token),
    ).wait;
    return {
      for (final home in homes.items)
        for (final c in home.children)
          if (c.parentNickname.isNotEmpty && c.childRef.isNotEmpty)
            (family: home.familyId, ref: c.childRef, elder: false): home.name,
      for (final home in relatives.items)
        for (final tie in home.ties)
          if (home.familyId.isNotEmpty && tie.relationId.isNotEmpty)
            (family: home.familyId, ref: tie.relationId, elder: true):
                '${home.familyName} · ${tie.invitationTail}',
    };
  }

  // Only the relationship list is reused during polling. Every board read
  // checks current membership and permission, including while a dialog is up.
  Future<void> refresh({bool poll = false}) async {
    if (!_inScope || _writing) return;
    _timer?.cancel();
    // Privacy unblocks after the first resumed frame or a later device unlock.
    if (!host.updates.unlocked()) {
      _timer = Timer(const Duration(seconds: 1), refreshIfVisible);
      return;
    }
    final ticket = ++_generation;
    bool valid() => ticket == _generation && _active;
    try {
      final (scopes, boards) = await host.updates.repo
          .authenticatedOwner(host.owner!, (api, token) async {
            final scopes = poll && _scopes != null
                ? _scopes!
                : await _discover(api, token);
            if (!valid()) throw const ApiFailure('sign_in_required');
            final results = await Future.wait(
              scopes.keys.map((key) async {
                try {
                  final b = await api.basicCare(
                    BasicCareScope(
                      familyId: key.family,
                      ref: key.ref,
                      elder: key.elder,
                    ),
                    token,
                  );
                  return MapEntry(key, b);
                } on ApiFailure catch (e) {
                  if (e.code != 'care_unavailable') rethrow;
                  return null;
                }
              }),
            );
            return (scopes, Map.fromEntries(results.nonNulls));
          })
          .timeout(const Duration(seconds: 8));
      if (!valid()) return;
      _scopes = scopes;
      final next = <_CareKey, _CareChild>{};
      for (final MapEntry(key: key, value: b) in boards.entries) {
        if (!b.enabled) continue;
        final same = boards.keys.where(
          (k) => boards[k]!.enabled && boards[k]!.child == b.child,
        );
        var label = b.child;
        if (same.length > 1) {
          label += ' · ${scopes[key]}';
          if (same.where((k) => scopes[k] == scopes[key]).length > 1) {
            label += ' · ${same.toList().indexOf(key) + 1}';
          }
        }
        next[key] = (key: key, label: label, board: b);
      }
      final target = _deleting;
      bool changed(_CareChild c) =>
          next[c.key]?.board.revision != c.board.revision ||
          next[c.key]?.label != c.label;
      if (_dialog != null &&
          (target == null
              ? _children.values.any(changed)
              : changed(target.child) ||
                    !_canEdit(next[target.child.key], target.row))) {
        _dismiss();
      }
      final draft = _children[_draftChild];
      _children = next;
      if (!next.containsKey(selected)) selected = null;
      _disabled = boards.values.any((b) => !b.enabled);
      _ready = true;
      _error = null;
      if (_creating) {
        if (draft != null && changed(draft)) {
          // Never reassign an open form to the last remaining child.
          _finishCreate();
          return;
        }
        if (next.length == 1) _draftChild = next.keys.single;
      }
    } catch (_) {
      if (!valid()) return;
      _dismiss();
      resetDraft();
      _children = {};
      selected = null;
      _scopes = null;
      _error = '未能核对照护权限，请联网后重试。';
    } finally {
      if (valid()) {
        host.redrawUpdates();
        _schedule();
      }
    }
  }

  void _schedule() {
    _timer?.cancel();
    if (_scopes?.isEmpty == true) return;
    _timer = Timer(const Duration(seconds: 5), () {
      if (_dialog != null || _visible) {
        unawaited(refresh(poll: true));
      }
    });
  }

  Iterable<_CareEntry> entries(
    DateTime? day,
    String search,
    bool filtered,
  ) sync* {
    if (!_active) return;
    final seen = <(String, String)>{};
    for (final child in _children.values) {
      if (filtered && selected != null && selected != child.key) continue;
      for (final row in child.board.items) {
        final item = _CareEntry(child, row);
        if (day != null && !DateUtils.isSameDay(day, item.date)) continue;
        if (search.isNotEmpty &&
            !'照护 ${item.title} ${item.description} ${row.author}'
                .toLowerCase()
                .contains(search)) {
          continue;
        }
        if (seen.add((row.category, row.id))) yield item;
      }
    }
  }

  Future<T?> _show<T>(Widget child, {_CareEntry? deleting}) async {
    if (!_active || _dialog != null) return null;
    final route = DialogRoute<T>(context: host.context, builder: (_) => child);
    _dialog = route;
    _deleting = deleting;
    final result = await Navigator.of(host.context).push(route);
    if (!identical(_dialog, route) || !_active) return null;
    _dialog = null;
    _deleting = null;
    return result;
  }

  Future<void> _chooseChild({bool forRecord = false}) async {
    if (forRecord) {
      // A new relationship may have been confirmed since the form opened.
      await refresh();
      if (!_creating || !_active || _writing || !hasChildren) return;
    }
    final current = forRecord ? _draftChild : selected;
    final choice = await _show<({_CareKey? key})>(
      SimpleDialog(
        title: const Text('选择孩子'),
        children: [
          if (!forRecord)
            ListTile(
              title: const Text('全部孩子'),
              selected: selected == null,
              onTap: () =>
                  Navigator.pop(host.context, (key: null as _CareKey?)),
            ),
          for (final c in _children.values)
            ListTile(
              title: Text(c.label),
              selected: c.key == current,
              trailing: c.key == current
                  ? const Icon(Icons.check_rounded)
                  : null,
              onTap: () => Navigator.pop(host.context, (key: c.key)),
            ),
        ],
      ),
    );
    if (choice == null) return;
    if (forRecord) {
      if (choice.key != null) await _select(choice.key!, _draftKind);
      return;
    }
    selected = choice.key;
    host.redrawUpdates();
    if (host.scroll.hasClients) host.scroll.jumpTo(0);
  }

  Widget filter(bool locked) => MomentFilterButton(
    tooltip: '按孩子',
    label: _children[selected]?.label ?? '全部孩子',
    highlighted: selected != null,
    onTap: locked || !hasChildren ? null : _chooseChild,
  );

  Iterable<Widget> indicators() sync* {
    if (_writing || (!_ready && _error == null)) {
      yield const LinearProgressIndicator();
    }
    if (!hasChildren && (_ready || _error != null)) {
      yield Surface(
        padding: 18,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(_empty),
            TextButton(onPressed: () => refresh(), child: const Text('重新核对')),
          ],
        ),
      );
    }
  }

  void _finishCreate() {
    host._resetComposer();
    host._show(DiaryView.history);
  }

  Future<void> _select(_CareKey child, String? kind) async {
    if (!_creating ||
        !_active ||
        _writing ||
        (child == _draftChild && kind == _draftKind)) {
      return;
    }
    final editor = _editor;
    if (hasDraft && !await confirmDiscardRecord(host.context)) return;
    if (!host.mounted ||
        !_active ||
        !_creating ||
        editor != _editor ||
        _writing ||
        !_children.containsKey(child)) {
      return;
    }
    FocusScope.of(host.context).unfocus();
    _draftChild = child;
    _draftKind = kind;
    _editor = GlobalKey<_CareEditorState>();
    host.redrawUpdates();
  }

  Iterable<Widget> composer() sync* {
    yield* indicators();
    if (!hasChildren) return;
    final child = _children[_draftChild];
    final kind = _draftKind;
    yield Semantics(
      button: true,
      child: InkWell(
        key: const ValueKey('care-child'),
        onTap: _writing ? null : () => _chooseChild(forRecord: true),
        child: InputDecorator(
          decoration: const InputDecoration(
            labelText: '照护孩子',
            suffixIcon: Icon(Icons.arrow_drop_down),
          ),
          child: Text(child?.label ?? '请选择孩子', overflow: TextOverflow.ellipsis),
        ),
      ),
    );
    yield const SizedBox(height: 16);
    yield Text('照护类型', style: Leaf.caption);
    yield Wrap(
      spacing: 8,
      children: [
        for (final entry in _careTitles.entries)
          ChoiceChip(
            label: Text(entry.value),
            selected: kind == entry.key,
            onSelected: _writing || child == null
                ? null
                : (_) => _select(child.key, entry.key),
          ),
      ],
    );
    if (child != null && kind != null) {
      yield const SizedBox(height: 16);
      yield _CareEditor(
        key: _editor,
        kind: kind,
        row: null,
        saving: _writing,
        onSubmit: (data) => _write(child, kind, data: data),
      );
    }
  }

  Widget card(_CareEntry item, bool locked) => RecordLink(
    key: ValueKey(('care', item.child.key, item.row.category, item.row.id)),
    identity: (
      host.owner,
      item.child.board.revision,
      item.child.label,
      item.row.mine,
    ),
    row: (open) => Card(
      margin: const EdgeInsets.only(bottom: 10),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: Leaf.line),
      ),
      clipBehavior: Clip.antiAlias,
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 3),
        leading: Container(
          width: 34,
          height: 34,
          decoration: BoxDecoration(
            color: MomentKind.care.tint,
            borderRadius: BorderRadius.circular(11),
          ),
          child: Icon(
            _careIcons[item.row.category],
            size: 19,
            color: MomentKind.care.tone,
            semanticLabel: '照护',
          ),
        ),
        title: Text(
          '${item.title} · ${item.description}',
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: Leaf.title.copyWith(fontSize: 16),
        ),
        subtitle: Text(
          '${_timeOf(item.date)}　记录人 · ${item.row.author}',
          style: Leaf.caption,
        ),
        trailing: const Icon(
          Icons.chevron_right_rounded,
          size: 18,
          color: Leaf.soft,
        ),
        onTap: locked || _writing ? null : open,
      ),
    ),
    detail: (_) => _detailPage(item, locked || _writing),
  );

  Widget _detailPage(_CareEntry item, bool locked) {
    final row = item.row;
    final sleep = row.category == 'sleep';
    return RecordPage(
      kind: MomentKind.care,
      title: item.title,
      date: sleep
          ? [
              '入睡　${minuteLabel(item.date)}',
              if (row.quantity > 0)
                '醒来　${minuteLabel(item.date.add(Duration(minutes: row.quantity.toInt())))}',
            ].join('\n')
          : minuteLabel(item.date),
      shared: true,
      visibility: '孩子的家长和已开启照护的长辈可见',
      subject: '记录人 · ${row.author}',
      actions: row.mine
          ? Row(
              children: [
                RecordLink.edit(
                  identity: row.version,
                  locked: locked,
                  page: () => _editPage(item),
                ),
                recordAction(
                  '删除记录',
                  () => _delete(item),
                  danger: true,
                  locked: locked,
                ),
              ],
            )
          : null,
      children: [
        Text(item.amount, style: Leaf.title),
        if (row.category == 'food' && row.note.isNotEmpty) ...[
          const SizedBox(height: 12),
          Text(row.note),
        ],
      ],
    );
  }

  Widget _editPage(_CareEntry item) {
    final key = GlobalKey<_CareEditorState>();
    return RecordEditPage<_CareValues>(
      kind: MomentKind.care,
      hint: '${item.title} · 孩子的家长和已开启照护的长辈可见',
      hasDraft: () => key.currentState?.hasDraft ?? false,
      fields: (save) => _CareEditor(
        key: key,
        row: item.row,
        kind: item.row.category,
        onSubmit: save,
      ),
      onSave: (values) =>
          _write(item.child, item.row.category, row: item.row, data: values),
    );
  }

  bool _canEdit(_CareChild? child, BasicCareItem row) =>
      child != null &&
      child.board.items.any(
        (r) =>
            r.mine &&
            r.id == row.id &&
            r.category == row.category &&
            r.version == row.version,
      );

  Future<void> _delete(_CareEntry item) async {
    final ok = await _show<bool>(
      AlertDialog(
        title: Text('删除这条${_careTitles[item.row.category]}记录？'),
        content: Text('删除后，其他家人也将看不到你为${item.child.label}填写的这条记录。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(host.context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(host.context, true),
            child: const Text('确认删除'),
          ),
        ],
      ),
      deleting: item,
    );
    if (ok == true) {
      await _write(item.child, item.row.category, row: item.row, remove: true);
    }
  }

  Future<String?> _write(
    _CareChild c,
    String kind, {
    BasicCareItem? row,
    _CareValues? data,
    bool remove = false,
  }) async {
    final key = c.key;
    const changed = '权限或记录已变化，请刷新后核对。';
    bool allowed() =>
        _active &&
        _children[key]?.board.revision == c.board.revision &&
        (row == null || _canEdit(_children[key], row));
    if (!allowed() || _writing) return changed;
    final body = BasicCareChange(
      familyId: key.family,
      ref: key.ref,
      elder: key.elder,
      category: kind,
      action: remove
          ? 'delete'
          : row == null
          ? 'add'
          : 'edit',
      occurred: data?.occurred.toUtc().toIso8601String() ?? '',
      note: data?.note ?? '',
      quantity: data?.quantity ?? 0,
      unit: data?.unit ?? '',
      requestId: const Uuid().v4(),
      recordId: row?.id ?? '',
      version: row?.version ?? '',
      revision: c.board.revision,
    );
    _timer?.cancel();
    final ticket = ++_generation;
    _writing = true;
    host.redrawUpdates();
    try {
      final b = await host.updates.repo.authenticatedOwner(host.owner!, (
        api,
        t,
      ) {
        if (!allowed() || ticket != _generation) {
          throw const ApiFailure('sign_in_required');
        }
        return api.changeBasicCare(body, t);
      });
      if (!allowed() || ticket != _generation) return changed;
      if (!b.enabled || b.revision != c.board.revision) {
        throw const ApiFailure('care_changed');
      }
      _children[key] = (key: key, label: c.label, board: b);
      if (!remove) {
        final ids = c.board.items.map((r) => r.id).toSet();
        final saved = b.items
            .where(
              (r) =>
                  r.mine &&
                  r.category == kind &&
                  (row == null ? !ids.contains(r.id) : row.id == r.id),
            )
            .firstOrNull;
        if (row == null) {
          host.chooseCategory(MomentKind.care);
          selected = key;
          host.search = '';
        }
        if (saved != null && (host.day != null || row == null)) {
          host.day = DateUtils.dateOnly(
            DateTime.parse(saved.occurred).toLocal(),
          );
        }
      }
      return null;
    } catch (e) {
      if (!host.mounted || !_active || ticket != _generation) return changed;
      final text = switch (e is ApiFailure ? e.code : '') {
        'care_disabled' || 'care_unavailable' => '这个孩子的照护权限已关闭。',
        'care_time' => '请选择已经发生的时间，睡眠的醒来时间不能晚于现在。',
        'care_changed' || 'not_author' => changed,
        _ => '未能确认操作结果，请联网刷新后核对。',
      };
      if (row != null && !remove && e is ApiFailure && e.code == 'care_time') {
        return text;
      }
      _children.remove(key);
      if (selected == key) selected = null;
      ScaffoldMessenger.of(host.context)
          .showSnackBar(SnackBar(content: Text(text)));
      _error = text;
      return text;
    } finally {
      if (_active && ticket == _generation) {
        _writing = false;
        if (_creating) {
          _finishCreate();
        } else {
          host.redrawUpdates();
          if (_error != null) {
            unawaited(refresh());
          } else {
            _schedule();
          }
        }
      }
    }
  }
}

typedef _CareValues = ({
  String note,
  int quantity,
  String unit,
  DateTime occurred,
});

class _CareEditor extends StatefulWidget {
  const _CareEditor({
    super.key,
    required this.onSubmit,
    this.saving = false,
    required this.kind,
    required this.row,
  });
  final String kind;
  final ValueChanged<_CareValues> onSubmit;
  final bool saving;
  final BasicCareItem? row;
  @override
  State<_CareEditor> createState() => _CareEditorState();
}

class _CareEditorState extends State<_CareEditor> {
  late final qty = TextEditingController(
    text: widget.row?.quantity.toInt().toString() ?? '',
  );
  late final note = TextEditingController(text: widget.row?.note ?? '');
  late String unit =
      widget.row?.unit ??
      (widget.kind == 'sleep'
          ? '分钟'
          : widget.kind == 'food'
          ? '毫升'
          : '');
  bool _validate = false, _timeChanged = false;
  bool get hasDraft {
    final row = widget.row;
    if (row == null) {
      return _timeChanged || qty.text.isNotEmpty || note.text.isNotEmpty;
    }
    final occurred = _sleep ? _sleepStart : _at;
    return qty.text != row.quantity.toInt().toString() ||
        note.text != row.note ||
        unit != row.unit ||
        occurred == null ||
        !occurred.isAtSameMomentAs(DateTime.parse(row.occurred));
  }

  bool get _sleep => widget.kind == 'sleep';
  // For sleep, the end anchors manual duration entry. Picking both endpoints
  // instead uses the elapsed minutes, including intervals across midnight.
  late DateTime _at;
  DateTime? _start;

  @override
  void initState() {
    super.initState();
    final row = widget.row;
    final now = DateTime.now();
    _at = row == null
        ? DateTime(now.year, now.month, now.day, now.hour, now.minute)
        : DateTime.parse(row.occurred).toLocal();
    if (_sleep && row != null) {
      _start = _at;
      _at = _at.add(Duration(minutes: _quantity));
    }
  }

  DateTime? get _sleepStart =>
      _start ??
      (_quantity > 0 && _quantity <= 1440
          ? _at.subtract(Duration(minutes: _quantity))
          : null);

  ModalRoute<dynamic>? _picker;

  Widget _trackPicker(BuildContext context, Widget? child) {
    final route = ModalRoute.of(context);
    if (route != null && route.isCurrent) _picker = route;
    return child!;
  }

  Future<void> _pickTime(String title, {bool start = false}) async {
    FocusScope.of(context).unfocus();
    final now = DateTime.now();
    final initial = start ? _sleepStart ?? _at : _at;
    final day = await showDatePicker(
      builder: _trackPicker,
      context: context,
      initialDate: initial.isAfter(now) ? now : initial,
      firstDate: DateTime(1),
      lastDate: now,
      helpText: title.replaceFirst('时间', '日期'),
      confirmText: '确定',
      cancelText: '取消',
    );
    _picker = null;
    if (day == null || !mounted) return;
    final time = await pickRecordTime(
      context,
      TimeOfDay.fromDateTime(initial),
      helpText: title,
      builder: _trackPicker,
    );
    _picker = null;
    if (time == null || !mounted) return;
    final value = DateTime(
      day.year,
      day.month,
      day.day,
      time.hour,
      time.minute,
    );
    setState(() {
      _timeChanged = true;
      // Ignore hidden seconds on older records when editing either endpoint.
      if (start) {
        _start = value;
        _at = _at.copyWith(second: 0, millisecond: 0, microsecond: 0);
      } else {
        _at = value;
        _start = _start?.copyWith(second: 0, millisecond: 0, microsecond: 0);
      }
      if (_start != null) {
        final minutes = _at.difference(_start!).inMinutes;
        qty.text = minutes > 0 ? minutes.toString() : '';
      }
    });
  }

  Widget _timeField(String label, DateTime? value, {bool start = false}) =>
      ListTile(
        contentPadding: EdgeInsets.zero,
        enabled: !widget.saving,
        leading: const Icon(Icons.event_outlined),
        title: Text(label),
        subtitle: Text(value == null ? '选择日期和时间' : minuteLabel(value)),
        trailing: const Icon(Icons.chevron_right_rounded),
        onTap: () => _pickTime(label, start: start),
      );
  @override
  void dispose() {
    // Revocation, sign-out or backgrounding can dispose the form under a picker.
    final route = _picker;
    if (route != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (route.isActive) route.navigator?.removeRoute(route);
      });
    }
    qty.dispose();
    note.dispose();
    super.dispose();
  }

  int get _quantity => int.tryParse(qty.text.trim()) ?? 0;

  String? get _timeError {
    if (_at.isAfter(DateTime.now())) {
      return _sleep ? '醒来时间不能晚于现在' : '发生时间不能晚于现在';
    }
    if (_start != null) {
      if (!_at.isAfter(_start!)) return '醒来时间应晚于入睡时间';
      if (_quantity > 1440) return '单次睡眠不能超过 24 小时';
    }
    return null;
  }

  String? get _error {
    if (widget.kind == 'bowel') {
      return note.text.trim().isEmpty ? '请填写排便情况' : null;
    }
    final limit = unit == '分钟' ? 1440 : 10000;
    return _quantity <= 0 || _quantity > limit ? '请输入 1 至 $limit 的整数' : null;
  }

  void save() {
    if (_timeError != null || _error != null) {
      setState(() => _validate = true);
      return;
    }
    final values = (
      quantity: _quantity,
      note: note.text.trim(),
      unit: unit,
      occurred: _sleep ? _sleepStart! : _at,
    );
    widget.onSubmit(values);
  }

  @override
  Widget build(BuildContext context) {
    final error = _timeError ?? (_validate ? _error : null);
    final fields = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (_sleep) ...[
          _timeField('入睡时间', _sleepStart, start: true),
          _timeField('醒来时间', _at),
          const Text('选好起止时间后自动计算时长。直接填分钟数，会从醒来时间倒推入睡时间。', style: Leaf.caption),
        ] else
          _timeField('发生时间', _at),
        if (widget.kind == 'food')
          Wrap(
            spacing: 6,
            children: [
              for (final u in ['毫升', '克', '分钟'])
                ChoiceChip(
                  label: Text(u),
                  selected: unit == u,
                  onSelected: widget.saving
                      ? null
                      : (_) => setState(() => unit = u),
                ),
            ],
          ),
        if (widget.kind != 'bowel') ...[
          const SizedBox(height: 12),
          TextField(
            enabled: !widget.saving,
            controller: qty,
            onChanged: _sleep || _validate
                ? (_) => setState(() => _start = null)
                : null,
            keyboardType: TextInputType.number,
            decoration: InputDecoration(
              labelText: widget.kind == 'sleep' ? '睡了多久（分钟）' : '数量（$unit）',
            ),
          ),
        ],
        if (widget.kind != 'sleep') ...[
          if (widget.kind == 'food') const SizedBox(height: 16),
          TextField(
            enabled: !widget.saving,
            controller: note,
            onChanged: _validate && widget.kind == 'bowel'
                ? (_) => setState(() {})
                : null,
            maxLength: 200,
            decoration: InputDecoration(
              labelText: widget.kind == 'bowel' ? '排便情况' : '食物或备注（选填）',
            ),
          ),
        ],
        if (error != null)
          Text(
            error,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
      ],
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        fields,
        const SizedBox(height: 20),
        FilledButton(
          onPressed: widget.saving ? null : save,
          child: Text(widget.row == null ? '保存' : '保存修改'),
        ),
      ],
    );
  }
}
