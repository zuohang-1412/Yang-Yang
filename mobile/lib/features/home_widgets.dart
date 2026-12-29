Map<String, int> widgetSummary(DateTime now, int today, int? days) {
  final midnight = DateTime(now.year, now.month, now.day + 1);
  final limit = now.add(const Duration(minutes: 15));
  return {
    'today': today,
    'days': ?days,
    'expires':
        (midnight.isBefore(limit) ? midnight : limit).millisecondsSinceEpoch,
  };
}

class WidgetOffline implements Exception {
  const WidgetOffline();
}

class WidgetGate {
  WidgetGate(this.publish);
  final void Function(Map<String, int>) publish;
  int _revision = 0;

  void clear() {
    _revision++;
    publish({});
  }

  Future<bool> refresh(
    Future<Map<String, int>> Function() read,
    bool Function() allowed,
  ) async {
    final revision = ++_revision;
    bool authorized() {
      if (revision != _revision) return false;
      final valid = allowed();
      if (revision != _revision) return false;
      if (!valid) clear();
      return valid;
    }

    if (!authorized()) return false;
    try {
      final summary = await read();
      if (!authorized()) return false;
      publish(summary);
      return true;
    } on WidgetOffline {
      if (authorized()) publish({'expires': 1});
      return false;
    } catch (_) {
      if (revision == _revision) clear();
      return false;
    }
  }
}
