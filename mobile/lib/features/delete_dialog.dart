import 'package:material_ui/material_ui.dart';

Future<bool?> confirmRemoval(
  BuildContext context,
  String impact, {
  bool localOnly = false,
}) => showDialog<bool>(
  context: context,
  builder: (c) => AlertDialog(
    title: Text(localOnly ? '从我这里移除？' : '删除这条记录？'),
    content: Text(impact),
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
