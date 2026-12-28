import 'dart:async';

import '../../appointment_alert.dart';
import '../../task_week.dart' show pickRecordTime;
import '../../reminders.dart' show alerts;

import 'package:material_ui/material_ui.dart';

import '../../../api/client.g.dart';
import '../../../app/design.dart';
import '../../../api/transport.dart';
import '../../identity/data/identity_repository.dart';

class AppointmentPage extends StatefulWidget {
  const AppointmentPage(this.family, this.partner, this.repo, {super.key});
  final String family;
  final Profile partner;
  final IdentityRepository repo;
  @override
  State<AppointmentPage> createState() => _AppointmentState();
}

class _AppointmentState extends State<AppointmentPage>
    with WidgetsBindingObserver {
  final session = IdentityRepository.sessionRevision.value;
  AppointmentBoard? board;
  String? relation;
  bool conflict = false;
  Timer? timer;
  int epoch = 0;

  String kind = 'meet';
  DateTime due = DateTime.now().add(const Duration(minutes: 10));
  bool allowed = false;
  bool foreground = true, busy = false;
  bool get active =>
      mounted &&
      foreground &&
      session == IdentityRepository.sessionRevision.value;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    IdentityRepository.sessionRevision.addListener(clear);
    load();
  }

  @override
  void dispose() {
    timer?.cancel();

    IdentityRepository.sessionRevision.removeListener(clear);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void clear() {
    conflict = false;
    epoch++;
    timer?.cancel();

    setState(() {
      board = null;
      busy = false;
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    foreground = state == AppLifecycleState.resumed;
    if (foreground) {
      load();
    } else {
      clear();
    }
  }

  Future<void> load({String action = "read", bool automatic = false}) async {
    if (!active || busy) return;
    timer?.cancel();
    final previous = board;

    final ticket = ++epoch;
    bool valid() => active && ticket == epoch;
    setState(() {
      busy = true;
      if (!automatic) board = null;
    });
    try {
      final result = await widget.repo
          .authenticated((api, token) async {
            if (!valid()) throw StateError('会话变化');
            final home = (await api.localFamilies(token)).items
                .singleWhere((h) => h.familyId == widget.family);
            final scope = PhotoScope(
              family: home.familyId,
              member: home.member,
            );
            final pair = await api.readWedding(
              HouseholdSelection(familyId: widget.family),
              token,
            );
            if (!valid() ||
                pair.partnerId != widget.partner.yangyangId ||
                (relation != null && relation != pair.relation)) {
              throw StateError('关系变化');
            }

            final owner = (await api.myProfile(token)).yangyangId;
            AppointmentEdit request(
              String operation,
              int revision,
              int seconds,
            ) => AppointmentEdit(
              family: scope.family,
              member: scope.member,
              relation: pair.relation,
              action: operation,
              revision: revision,
              due: seconds,
              kind: kind,
            );
            if (!valid()) throw StateError('会话变化');
            if (action != 'read') {
              await api.coupleAppointment(
                request(
                  action,
                  previous!.revision,
                  due.millisecondsSinceEpoch ~/ 1000,
                ),
                token,
              );
            }
            final verified = await api.coupleAppointment(
              request('read', 0, 0),
              token,
            );
            if (!valid() || verified.relation != pair.relation) {
              throw StateError('关系变化');
            }
            await AppointmentAlert.remember(
              owner,
              widget.repo,
              request('read', verified.revision, verified.due),
              verified,
            );
            allowed = await appointmentAllowed(
              owner,
              verified.due > 0 ? appointmentTime(verified.due) : due,
            );
            return verified;
          })
          .timeout(const Duration(seconds: 4));
      if (!valid()) return;
      relation = result.relation;
      setState(() {
        conflict = false;
        board = result;
        busy = false;
      });
      timer = Timer(const Duration(seconds: 5), () => load(automatic: true));
    } catch (error) {
      if (valid()) {
        clear();
        if (error is StateError ||
            error is ApiFailure &&
                {
                  'partner_unavailable',
                  'partnership_unavailable',
                  'family_unavailable',
                }.contains(error.code)) {
          final alert = AppointmentAlert.current;
          if (alert != null && alert.edit.family == widget.family) {
            await alert.forget();
          }
        }
        conflict = error is ApiFailure && error.code == 'appointment_changed';
      }
    }
  }

  Future<void> pick() async {
    final now = DateTime.now();
    final day = await showDatePicker(
      context: context,
      firstDate: DateUtils.dateOnly(now),
      lastDate: now.add(const Duration(days: 30)),
      initialDate: due.isBefore(now) ? now : due,
    );
    if (day == null || !active || !mounted) return;
    final time = await pickRecordTime(context, TimeOfDay.fromDateTime(due));
    if (time == null || !active || !mounted) return;
    final value = DateTime(
      day.year,
      day.month,
      day.day,
      time.hour,
      time.minute,
    );
    if (value.hour != time.hour ||
        value.minute != time.minute ||
        !value.isAfter(DateTime.now()) ||
        value.difference(DateTime.now()) > const Duration(days: 30)) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('请选择未来 30 天内有效的本地时间')));
      return;
    }
    setState(() => due = value);
    await load(automatic: true);
  }

  String label(DateTime t) =>
      '${t.year}年${t.month}月${t.day}日 ${t.toString().substring(11, 16)} · ${t.timeZoneName}';

  @override
  Widget build(BuildContext context) {
    final b = board;
    Widget choice(String action, String text) => OutlinedButton(
      onPressed: busy ? null : () => load(action: action),
      child: Text(text),
    );
    return Scaffold(
      appBar: AppBar(title: const Text('相约提醒')),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Text('和${widget.partner.nickname}的约定', style: Leaf.title),
          const SizedBox(height: 12),
          const Text('同一时间保留一条。未接受或对方关闭时，只提醒发起人。按各自当地时间显示。'),
          const SizedBox(height: 16),
          if (b == null)
            Text(
              busy
                  ? '正在核对伴侣权限'
                  : conflict
                  ? '时间或选择已变化，请刷新后重试。'
                  : '暂时无法核对，请联网并确认伴侣关系。',
            )
          else ...[
            Surface(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (b.due == 0) ...[
                    if (b.mode == 'expired') const Text('上一条提醒已过期'),
                    if (b.mode == 'withdrawn') const Text('上一条提醒已撤回'),
                    Wrap(
                      spacing: 12,
                      children: [
                        for (final entry in {
                          'wake': '叫醒',
                          'meet': '见面',
                        }.entries)
                          ChoiceChip(
                            label: Text(entry.value),
                            selected: kind == entry.key,
                            onSelected: busy
                                ? null
                                : (_) => setState(() => kind = entry.key),
                          ),
                      ],
                    ),
                    OutlinedButton(
                      onPressed: busy ? null : pick,
                      child: Text(label(due)),
                    ),
                    FilledButton(
                      onPressed: busy || !due.isAfter(DateTime.now())
                          ? null
                          : () => load(action: 'send'),
                      child: const Text('发给伴侣'),
                    ),
                  ] else ...[
                    Text(
                      '${b.mine ? '我' : '伴侣'}发起 · ${b.kind == 'wake' ? '叫醒' : '见面'}',
                      style: Leaf.title,
                    ),
                    Text(label(appointmentTime(b.due))),
                    Text(
                      const {
                            'pending': '等待接受',
                            'ring': '已同意响铃',
                            'mute': '已同意静音提醒',
                            'close': '接收方已关闭',
                          }[b.mode] ??
                          '',
                    ),
                    if (appointmentTime(b.due).isAfter(DateTime.now())) ...[
                      if (b.mine)
                        choice('withdraw', '撤回提醒')
                      else if (b.mode != 'close') ...[
                        if (b.mode != 'ring') choice('ring', '同意响铃'),
                        if (b.mode != 'mute')
                          choice(
                            'mute',
                            b.mode == 'pending' ? '接受并静音' : '改为静音',
                          ),
                        choice('close', '关闭这条提醒'),
                      ],
                    ] else
                      const Text('已到约定时间'),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 16),
            Text(
              allowed ? '本机到期提醒已开启' : '如需通知，请允许系统通知，并在「提醒与免打扰」开启到期提醒，避开静默时段。',
            ),
            TextButton(
              onPressed: () async {
                await alerts.invokeMethod<bool>('request');
                if (active) await load();
              },
              child: const Text('检查系统通知权限'),
            ),
          ],
          const Text(
            '到点需保持秧秧在前台并联网，1 分钟内核对一次提醒资格。静音只显示通知，响铃遵循系统设置。后台、断网或免打扰时可能收不到，请另设重要闹钟。',
          ),
          TextButton(
            onPressed: busy ? null : () => load(),
            child: const Text('刷新约定'),
          ),
        ],
      ),
    );
  }
}
