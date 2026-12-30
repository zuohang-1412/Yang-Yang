part of 'ledger.dart';

/// Private annotations on a single original expense, never extra cash rows.
class SaleHistory {
  final events = <Posting>[];
  final batches = <String>[];
  int returnedCents = 0;
  bool accepted = false, sentBack = false;
  String get current => batches.last;
  bool get allocationValid => !sentBack && returnedCents == 0;

  String describe(Posting e) {
    final [action, batch, note] = e.fields;
    if (action == '换新') {
      final old = batches[batches.indexOf(batch) - 1];
      return '换新 · $old → $batch · 旧件问题：$note';
    }
    return '$action · $batch${note.isEmpty ? "" : " · $note"}';
  }

  void _append(Posting order, Posting e) {
    Never invalid() => throw StateError('请核对原单、批次、问题及剩余可退金额');
    if (e.date < (events.lastOrNull?.date ?? order.date) ||
        e.date > 99991231 ||
        dayNumber(ledgerDate(e.date)) != e.date) {
      throw StateError('日期不能早于实付或上一条售后记录');
    }
    if (e.fields.length != 3 ||
        e.book != order.book ||
        e.account != order.account ||
        !e.private ||
        e.fields.any(
          (s) =>
              s.length > 160 ||
              s.trim() != s ||
              s.contains(RegExp(r'[\x00-\x1f]')),
        )) {
      invalid();
    }
    final [action, batch, note] = e.fields;
    final cash = action == '价保' || action == '退款';
    if (batch.isEmpty ||
        batch.length > 48 ||
        (cash
            ? e.cents <= 0 || e.cents > order.cents - returnedCents
            : e.cents != 0)) {
      invalid();
    }
    if (events.isEmpty) {
      if (action != '发货') invalid();
      batches.add(batch);
    } else if (action == '追评' || action == '复购') {
      if (!batches.contains(batch) || note.isEmpty) invalid();
    } else {
      if (action != '换新' && batch != current) invalid();
      if (sentBack && action != '退款') invalid();
      switch (action) {
        case '验收':
          if (accepted) invalid();
          accepted = true;
        case '换新':
          if (!accepted || note.isEmpty || batches.contains(batch)) invalid();
          batches.add(batch);
          accepted = false;
        case '退货':
          if (note.isEmpty) invalid();
          sentBack = true;
        case '价保':
        case '退款':
          returnedCents += e.cents;
        default:
          invalid();
      }
    }
    events.add(e);
  }
}
