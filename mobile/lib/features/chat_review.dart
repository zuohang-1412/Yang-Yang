part of 'chat_service.dart';

// Opaque identity, even when two replies have identical text. Keep the
// original projection across quotes without retaining the intervening chain.
class ChatReply {
  ChatReply._(this.text, this._conversation, this._epoch, this._origin);
  final String text;
  final Object _conversation;
  final int _epoch;
  final ChatReview? _origin;
}

enum ChatSource {
  schedule('日程'),
  todo('待办'),
  preference('本次偏好'),
  book('家庭账本'),
  quote('引用的回复');

  const ChatSource(this.label);
  final String label;
}

// Only content is sent. Scope is for local disambiguation. The digest also
// invalidates a preview when an edit leaves the aggregate unchanged.
class ChatReview {
  ChatReview._(
    this._connection,
    this._generation,
    this._epoch,
    this._model,
    this._input,
    this._source,
    this._quote,
    this._data,
  );
  final ChatConnection _connection;
  final int _generation, _epoch;
  final String _model, _input;
  final ChatSource _source;
  final ChatReply? _quote;
  final _Projection _data;
  bool _used = false;
  String get scope => _data.scope;
  String get content => '${_data.value}\n\n本次问题：\n$_input';
}

typedef _Projection = ({String scope, String value, String digest});

extension ReviewSources on ChatConnection {
  Future<List<_Projection>> _project(
    ChatSource source,
    ChatReply? quote,
  ) async {
    if (_home != null &&
        (source == ChatSource.book || source == ChatSource.todo)) {
      throw const ChatIssue('此汇总无法按当前家庭核实，请回到本人范围单独核对。');
    }
    _Projection item(String scope, String value, Object rows) => (
      scope: scope,
      value: value,
      digest: sha256.convert(utf8.encode(jsonEncode([_home, rows]))).toString(),
    );
    switch (source) {
      case ChatSource.preference:
        // A one-turn response instruction, never a read of the local memory store.
        return [
          for (final p in ['简短回答', '分步骤回答']) item('本次偏好 · $p', '回答偏好：$p', p),
        ];
      case ChatSource.quote:
        if (quote == null ||
            quote._conversation != _conversation ||
            quote._epoch != _slot.epoch ||
            quote.text.isEmpty ||
            quote.text.length > 8000 ||
            sensitiveChat(quote.text)) {
          throw const ChatIssue('无法引用这条回复。');
        }
        final original = quote._origin;
        if (original != null &&
            !(await _project(
              original._source,
              null,
            )).contains(original._data)) {
          throw const ChatIssue('原回复的资料权限已变化。');
        }
        return [item('引用的回复', '引用之前的回复：\n${quote.text}', quote.text)];
      case ChatSource.schedule:
        // An ID match alone does not distinguish identical labels in the picker.
        final labels = _homes.values.map((value) => value.trim()).toList();
        if (labels.contains('') ||
            labels.contains('本人') ||
            labels.toSet().length != labels.length) {
          throw const ChatIssue('家庭名称无法区分，未附加日程。');
        }
        final calendars = await repo.authenticated(
          (a, t) => a.readCalendar(const CalendarSearch(query: ''), t),
        );
        return [
          for (final h in calendars.items)
            if (_members.containsKey(h.selfRef) &&
                (_home == null || _members[h.selfRef] == _home) &&
                h.events.any((e) => e.owner == h.selfRef))
              item(
                '${_homes[_members[h.selfRef]]} · 本人创建的日程',
                '本人日程数：${h.events.where((e) => e.owner == h.selfRef).length}',
                h.toJson(),
              ),
        ];
      case ChatSource.todo:
        final board = await repo.authenticated((a, t) => a.todoBoard(t));
        final rows = board.items
            .where((r) => r.incoming && r.accepted)
            .toList();
        return [
          if (rows.isNotEmpty)
            item('本人已接受的全部待办', '已接受待办数：${rows.length}', board.toJson()),
        ];
      case ChatSource.book:
        final books = await repo.authenticated((a, t) => a.expenseBooks(t));
        return [
          for (final b in books.books)
            if (b.active && b.entries.isNotEmpty)
              item(
                '与${b.peer}的共同账本 · 全部记录',
                '家庭账本净支出合计：${money(totalNet(b))} 元',
                b.toJson(),
              ),
        ];
    }
  }

  Future<List<ChatReview>> preview(
    String model,
    String input,
    ChatSource source, {
    ChatReply? quote,
  }) async {
    _check(_generation);
    cancel();
    final current = _generation;
    final epoch = _epoch;
    if (input.trim().isEmpty || input.length > 1000 || sensitiveChat(input)) {
      throw const ChatIssue('请先填写不含敏感资料的问题。');
    }
    await _eligible(current);
    await _scope(current);
    final data = await _project(source, quote);
    await _scope(current);
    if (data.map((p) => p.scope).toSet().length != data.length) {
      throw const ChatIssue('有同名来源，无法区分范围，未发送。');
    }
    return [
      for (final p in data)
        ChatReview._(this, current, epoch, model, input, source, quote, p),
    ];
  }
}
