import 'package:duanju_app/page_animation.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

void main() {
  test(
    'slide is the default for new installs and unknown preferences',
    () async {
      expect((await openStore()).pageAnimation, PageAnimation.fadeSlide);
      final store = await openStore({'pageAnimation': 'unknown'});
      expect(store.pageAnimation, PageAnimation.fadeSlide);
      await store.setPageAnimation(PageAnimation.nonlinear);
      expect(store.preferences.getString('pageAnimation'), 'nonlinear');
      expect(store.pageAnimation, PageAnimation.nonlinear);
    },
  );
}
