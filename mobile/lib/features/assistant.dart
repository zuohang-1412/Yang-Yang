import "parent_assistance.dart";

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../app/design.dart';
import 'identity/data/identity_repository.dart';
import 'assistant_draft.dart';
import 'chat_service.dart';
import 'chat_settings.dart';
import 'chat_usage.dart';
import 'local_draft.dart';
import 'calendar.dart' show localMinute;
import 'diary_store.dart';
import 'reminders.dart'
    show
        scheduleTodoReminder,
        todoNotificationWarning,
        todoPermissionIssue,
        openNotificationSettings;
import 'task_week.dart';

part 'assistant_daily.dart';

class AssistantButton extends StatelessWidget {
  const AssistantButton({this.onSaved, this.localOnly = false, super.key});
  final VoidCallback? onSaved;
  final bool localOnly;

  @override
  Widget build(BuildContext context) => FilledButton.tonalIcon(
    style: FilledButton.styleFrom(
      backgroundColor: Colors.white,
      foregroundColor: Leaf.green,
      shape: const StadiumBorder(),
      minimumSize: const Size(0, 46),
      padding: const EdgeInsets.fromLTRB(10, 7, 17, 7),
    ),
    icon: Image.asset('assets/bud.png', width: 30, excludeFromSemantics: true),
    label: const Text(
      '我的助手',
      style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
    ),
    onPressed: () {
      final revision = IdentityRepository.sessionRevision.value;
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => _DailyAssistant(revision, onSaved, localOnly),
        ),
      );
    },
  );
}
