import 'package:duanju_app/drama_skip_range.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('DramaSkipRange', () {
    test('serializes, deserializes and clamps out-of-range values', () {
      const range = DramaSkipRange(introSeconds: 90, outroSeconds: 120);
      expect(range.isEmpty, isFalse);
      expect(range.enabled, isTrue);
      expect(range.intro, const Duration(seconds: 90));
      expect(range.outro, const Duration(seconds: 120));
      expect(DramaSkipRange.fromJson(range.toJson()), range);

      expect(
        const DramaSkipRange(
          introSeconds: -10,
          outroSeconds: 5000,
        ).normalized(),
        const DramaSkipRange(
          introSeconds: 0,
          outroSeconds: dramaSkipMaxSeconds,
        ),
      );
      expect(
        DramaSkipRange.none.copyWith(introSeconds: -5, outroSeconds: 9999),
        const DramaSkipRange(
          introSeconds: 0,
          outroSeconds: dramaSkipMaxSeconds,
        ),
      );
    });

    test('falls back to zero for invalid JSON types and non-finite numbers', () {
      expect(
        DramaSkipRange.fromJson({
          'intro': 'bad',
          'outro': double.nan,
        }),
        DramaSkipRange.none,
      );
      expect(
        DramaSkipRange.fromJson({
          'intro': double.infinity,
          'outro': -12.4,
        }),
        DramaSkipRange.none,
      );
      expect(
        DramaSkipRange.fromJson({'intro': 89.6, 'outro': 15.2}),
        const DramaSkipRange(introSeconds: 90, outroSeconds: 15),
      );
    });
  });

  group('effectiveIntroSeconds', () {
    test('handles zero, normal, unknown duration and short episode bounds', () {
      expect(effectiveIntroSeconds(introSeconds: 0, durationSeconds: 600), 0);
      expect(effectiveIntroSeconds(introSeconds: -5, durationSeconds: 600), 0);
      expect(effectiveIntroSeconds(introSeconds: 90, durationSeconds: 600), 90);
      expect(effectiveIntroSeconds(introSeconds: 90, durationSeconds: 0), 90);
      expect(
        effectiveIntroSeconds(introSeconds: 95, durationSeconds: 100),
        0,
      );
      expect(
        effectiveIntroSeconds(introSeconds: 120, durationSeconds: 100),
        0,
      );
      expect(
        effectiveIntroSeconds(introSeconds: 94, durationSeconds: 100),
        94,
      );
    });
  });

  group('outroTriggerSeconds', () {
    test('handles normal, unknown duration, overlap and min content guard', () {
      expect(
        outroTriggerSeconds(
          introSeconds: 0,
          outroSeconds: 0,
          durationSeconds: 600,
        ),
        isNull,
      );
      expect(
        outroTriggerSeconds(
          introSeconds: 30,
          outroSeconds: 60,
          durationSeconds: 0,
        ),
        isNull,
      );
      expect(
        outroTriggerSeconds(
          introSeconds: 90,
          outroSeconds: 120,
          durationSeconds: 600,
        ),
        480,
      );
      expect(
        outroTriggerSeconds(
          introSeconds: 90,
          outroSeconds: 500,
          durationSeconds: 600,
        ),
        isNull,
      );
      expect(
        outroTriggerSeconds(
          introSeconds: 90,
          outroSeconds: 499,
          durationSeconds: 600,
        ),
        101,
      );
      expect(
        outroTriggerSeconds(
          introSeconds: 90,
          outroSeconds: 20,
          durationSeconds: 80,
        ),
        60,
      );
      expect(
        outroTriggerSeconds(
          introSeconds: 0,
          outroSeconds: 95,
          durationSeconds: 100,
        ),
        isNull,
      );
    });
  });

  group('formatSkipClock', () {
    test('formats zero, minutes and hours', () {
      expect(formatSkipClock(-5), '00:00');
      expect(formatSkipClock(0), '00:00');
      expect(formatSkipClock(90), '01:30');
      expect(formatSkipClock(3661), '1:01:01');
    });
  });
}
