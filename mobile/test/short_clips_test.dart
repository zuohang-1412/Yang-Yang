import 'package:flutter_test/flutter_test.dart';
import 'package:yangyang/features/short_clips.dart';

void main() {
  test('八种编辑逐步撤销，保留先前片段', () {
    final edits = ClipEdits();
    edits.add(0);

    edits.trim(2, 8);
    edits.add(1);
    edits.fade();
    edits.caption('春天');
    edits.voice('wav');
    edits.denoise();
    edits.speed();
    edits.freeze();
    for (int n = 8; n >= 0; n--) {
      final state = edits.current;
      expect(state.parts.length, n >= 2 ? 2 : 1);
      expect(state.parts.first, (
        index: 0,
        start: n >= 1 ? 2 : 0,
        end: n >= 1 ? 8 : 0,
        speed: 1,
        freeze: false,
      ));
      if (n >= 2) {
        expect(state.parts.last, (
          index: 1,
          start: 0,
          end: 0,
          speed: n >= 7 ? 2 : 1,
          freeze: n >= 8,
        ));
      }
      expect(state.fade, n >= 3);
      expect(state.caption, n >= 4 ? '春天' : '');
      expect(state.voice, n >= 5 ? 'wav' : '');
      expect(state.denoise, n >= 6);
      if (n > 0) edits.undo();
    }
  });
}
