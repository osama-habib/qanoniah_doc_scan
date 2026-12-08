import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qanoniah_doc_scan/qanoniah_doc_scan.dart';
import 'package:qanoniah_doc_scan/src/capture/data/edge_detector.dart';
import 'package:qanoniah_doc_scan/src/capture/manager/capture_cubit.dart';
import 'package:qanoniah_doc_scan/src/capture/presentation/camera_sheet.dart';
import 'package:qanoniah_doc_scan/src/capture/presentation/page_limit.dart';
import 'package:qanoniah_doc_scan/src/core/session/scan_session.dart';
import 'package:qanoniah_doc_scan/src/core/session/scan_session_repo.dart';
import 'package:qanoniah_doc_scan/src/recognition/data/recognition_repo.dart';

import '../fakes/fake_camera_source.dart';
import '../fakes/fake_edge_detector.dart';
import '../fakes/fake_text_recognizer.dart';
import '../helpers/test_host.dart';

/// The page limit on the camera (design «Full App - Document Scan», `scanAtMax`):
/// «N من M» above the shutter, «توقفت الكاميرا» and «لا يمكنك تصوير المزيد» once full.
void main() {
  late Directory tmp;
  late ScanSessionRepo sessions;
  late RecognitionRepo recognition;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('limit');
    sessions = ScanSessionRepo(tempRoot: () async => tmp);
    await sessions.start(maxPages: 2);
    recognition = RecognitionRepo(recognizer: FakeTextRecognizer(), sessions: sessions, enabled: false);
  });

  tearDown(() async {
    recognition.dispose();
    await tmp.delete(recursive: true);
  });

  Future<CaptureCubit> pump(
    WidgetTester t, {
    int? maxPages = 2,
    VoidCallback? onReview,
    Size size = const Size(402, 874),
  }) async {
    // The limit is the session's, as in the flow.
    if (maxPages != 2) await t.runAsync(() => sessions.start(maxPages: maxPages));
    final CaptureCubit cubit = CaptureCubit(
      camera: FakeCameraSource(outDir: tmp),
      edges: FakeEdgeDetector(const FrameAnalysis(quad: null, sharpness: 0, luminance: 0)),
      permissions: FakePermissionRepo(),
      preparer: FakePagePreparer(),
      sessions: sessions,
      recognition: recognition,
      onEvent: (DocScanEvent _) {},
      idleAfter: const Duration(hours: 1),
    );
    await t.runAsync(cubit.start);
    cubit.setMode(CaptureMode.manual);
    await t.binding.setSurfaceSize(size);
    await t.pumpWidget(
      testApp(
        Scaffold(
          body: BlocProvider<CaptureCubit>.value(
            value: cubit,
            child: CameraSheet(
              strings: DocScanStrings.ar(),
              preview: () => const SizedBox.expand(key: Key('live')),
              onCancel: () {},
              onReview: onReview ?? () {},
            ),
          ),
        ),
      ),
    );
    await t.pump();
    return cubit;
  }

  /// A manual shot saved through the corner step.
  Future<void> shoot(WidgetTester t, CaptureCubit cubit) async {
    await t.runAsync(() async {
      await cubit.capture();
      await cubit.keepAdjusted(cubit.state.adjustQuad ?? Quad.fullFrame);
    });
    await t.pump(const Duration(milliseconds: 600));
  }

  /// The camera's live animations never settle: pump past the 200 to 600 ms ones.
  Future<void> settle(WidgetTester t) async {
    for (int i = 0; i < 5; i++) {
      await t.pump(const Duration(milliseconds: 200));
    }
  }

  Color tagColor(WidgetTester t) {
    final AnimatedContainer c = t.widget<AnimatedContainer>(
      find.descendant(of: find.byType(PageLimitTag), matching: find.byType(AnimatedContainer)),
    );
    return (c.decoration! as BoxDecoration).color!;
  }

  Future<void> close(WidgetTester t, CaptureCubit cubit) async {
    await t.pumpWidget(const SizedBox());
    await t.runAsync(cubit.close);
  }

  testWidgets('[UT] the counter counts pages and turns amber when the scan is full', (WidgetTester t) async {
    final CaptureCubit cubit = await pump(t);
    expect(find.text('0 من 2'), findsOneWidget);
    expect(tagColor(t), testTheme.onCameraSurface.withValues(alpha: 0.18));

    await shoot(t, cubit);
    expect(find.text('1 من 2'), findsOneWidget);
    expect(find.text('توقفت الكاميرا'), findsNothing, reason: 'room left: the picture stays');

    await shoot(t, cubit);
    await settle(t);
    expect(find.text('2 من 2'), findsOneWidget);
    expect(tagColor(t), testTheme.warning);
    await close(t, cubit);
  });

  testWidgets('[UT] a full scan stops the picture, says why and offers review', (WidgetTester t) async {
    int reviews = 0;
    final CaptureCubit cubit = await pump(t, onReview: () => reviews++);
    await shoot(t, cubit);
    await shoot(t, cubit);
    await settle(t);

    expect(find.text('لا يمكنك تصوير المزيد'), findsOneWidget, reason: 'the card opens once full');
    expect(find.textContaining('صفحتان في المسح الواحد. راجع الصفحات'), findsOneWidget);
    expect(find.text('توقفت الكاميرا'), findsOneWidget, reason: 'the panel stands in for the picture');
    final Offstage live = t.widget<Offstage>(
      find.ancestor(of: find.byKey(const Key('live'), skipOffstage: false), matching: find.byType(Offstage)).first,
    );
    expect(live.offstage, isTrue, reason: 'the picture stops painting');

    await t.tap(find.text('مراجعة الصفحات'));
    await settle(t);
    expect(reviews, 1);
    expect(find.text('لا يمكنك تصوير المزيد'), findsNothing);
    await close(t, cubit);
  });

  testWidgets('[UT] the card opens once: not again after back from a reopened page', (WidgetTester t) async {
    // Wide: the corner step's bar overflows 402 under the test font.
    final CaptureCubit cubit = await pump(t, size: const Size(700, 874));
    await shoot(t, cubit);
    await shoot(t, cubit);
    await settle(t);
    Navigator.of(t.element(find.text('لا يمكنك تصوير المزيد'))).pop();
    await settle(t);

    cubit.reopenLast();
    await t.pump();
    cubit.closeEdit();
    await settle(t);
    expect(find.text('لا يمكنك تصوير المزيد'), findsNothing);
    expect(find.text('توقفت الكاميرا'), findsOneWidget);
    await close(t, cubit);
  });

  testWidgets('[UT] without a host limit there is no counter, panel or card', (WidgetTester t) async {
    final CaptureCubit cubit = await pump(t, maxPages: null);
    expect(find.byType(PageLimitTag), findsNothing);
    await close(t, cubit);
  });
}
