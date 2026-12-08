import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:qanoniah_doc_scan/qanoniah_doc_scan.dart';
import 'package:qanoniah_doc_scan/src/core/session/scan_session.dart';
import 'package:qanoniah_doc_scan/src/core/session/scan_session_repo.dart';
import 'package:qanoniah_doc_scan/src/recognition/data/recognition_repo.dart';
import 'package:qanoniah_doc_scan/src/review/manager/review_cubit.dart';
import 'package:qanoniah_doc_scan/src/review/presentation/review_screen.dart';

import '../fakes/fake_text_recognizer.dart';
import '../helpers/test_host.dart';

/// ClickUp z8y71x9gv3: a page lifts after the platform's long press (0.4 s on
/// Android, 0.5 s on iOS), and a finger that moves first is a scroll.
void main() {
  late Directory tmp;
  late ScanSessionRepo sessions;
  late RecognitionRepo recognition;
  final DocScanStrings strings = DocScanStrings.ar();

  /// A session of three pages, with the host's page limit [maxPages].
  Future<void> fill({int? maxPages}) async {
    await sessions.start(maxPages: maxPages);
    for (final String id in <String>['a', 'b', 'c']) {
      final List<int> jpeg = img.encodeJpg(img.Image(width: 300, height: 400));
      sessions.addPage(
        CapturedPage(
          id: id,
          rawFile: sessions.newFile('jpg')..writeAsBytesSync(jpeg),
          corners: Quad.fullFrame,
          filters: const <PageFilter>{PageFilter.original},
          preparedFile: sessions.newFile('jpg')..writeAsBytesSync(jpeg),
          ocrInputFile: sessions.newFile('png')..writeAsBytesSync(jpeg),
          recognition: const RecognitionState.pending(),
        ),
      );
    }
  }

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('review_reorder');
    sessions = ScanSessionRepo(tempRoot: () async => tmp);
    await fill();
    recognition = RecognitionRepo(recognizer: FakeTextRecognizer(), sessions: sessions, enabled: false);
  });

  tearDown(() async {
    debugDefaultTargetPlatformOverride = null;
    recognition.dispose();
    await tmp.delete(recursive: true);
  });

  Future<void> pump(WidgetTester t) async {
    final ReviewCubit cubit = ReviewCubit(
      sessions: sessions,
      preparer: FakePagePreparer(),
      recognition: recognition,
      onEvent: (DocScanEvent _) {},
      announce: false,
    );
    await t.binding.setSurfaceSize(const Size(402, 874));
    await t.pumpWidget(
      testApp(
        Scaffold(
          body: BlocProvider<ReviewCubit>.value(
            value: cubit,
            child: ReviewScreen(
              strings: strings,
              onBack: () {},
              onCancel: () {},
              onAddPage: () {},
              onRetakeLast: (String _) {},
              onOpenFilters: (int _) {},
              onAttachImages: () {},
              onEmpty: () {},
            ),
          ),
        ),
      ),
    );
    await t.pump();
  }

  /// The page left in place while its copy is dragged is drawn at 30%.
  bool lifted(WidgetTester t) => t.widgetList<Opacity>(find.byType(Opacity)).any((Opacity o) => o.opacity == 0.3);

  Offset firstPage(WidgetTester t) => t.getCenter(find.byType(LongPressDraggable<int>).first);

  for (final (TargetPlatform platform, int ms) in <(TargetPlatform, int)>[
    (TargetPlatform.android, 400),
    (TargetPlatform.iOS, 500),
  ]) {
    testWidgets('[UT] ${platform.name}: a page lifts after $ms ms, not before', (WidgetTester t) async {
      debugDefaultTargetPlatformOverride = platform;
      await pump(t);
      final TestGesture g = await t.startGesture(firstPage(t));
      await t.pump(Duration(milliseconds: ms - 50));
      expect(lifted(t), isFalse, reason: 'still a press ${ms - 50} ms in');
      await t.pump(const Duration(milliseconds: 60));
      expect(lifted(t), isTrue, reason: 'lifted once $ms ms passed');
      await g.up();
      await t.pumpAndSettle();
      debugDefaultTargetPlatformOverride = null;
    });
  }

  testWidgets('[UT] a finger that moves 12 px before the delay scrolls, the page stays', (WidgetTester t) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    await pump(t);
    final TestGesture g = await t.startGesture(firstPage(t));
    await t.pump(const Duration(milliseconds: 100));
    await g.moveBy(const Offset(0, 12));
    await t.pump(const Duration(milliseconds: 600));
    expect(lifted(t), isFalse, reason: 'moving past 10 px first is a scroll');
    await g.up();
    await t.pumpAndSettle();
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('[UT] a full scan shows no «إضافة صفحة»; room left shows it (design scanBelowMax)', (
    WidgetTester t,
  ) async {
    await t.runAsync(() => fill(maxPages: 3));
    await pump(t);
    expect(find.text('إضافة صفحة'), findsNothing, reason: '3 of 3 pages');
    await t.runAsync(() => fill(maxPages: 4));
    await pump(t);
    expect(find.text('إضافة صفحة'), findsOneWidget, reason: '3 of 4 pages');
    await t.runAsync(fill);
    await pump(t);
    expect(find.text('إضافة صفحة'), findsOneWidget, reason: 'no limit from the host');
  });

  testWidgets('[UT] review\'s button reads «معاينة ملف PDF» (design)', (WidgetTester t) async {
    await pump(t);
    expect(find.text('معاينة ملف PDF'), findsOneWidget);
  });
}
