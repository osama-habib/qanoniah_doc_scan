import 'dart:async';
import 'dart:io';

import 'package:dartz/dartz.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:qanoniah_doc_scan/qanoniah_doc_scan.dart';
import 'package:qanoniah_doc_scan/src/capture/data/camera_source.dart';
import 'package:qanoniah_doc_scan/src/capture/data/edge_detector.dart';
import 'package:qanoniah_doc_scan/src/core/doc_scan.dart';
import 'package:qanoniah_doc_scan/src/core/failures.dart';
import 'package:qanoniah_doc_scan/src/core/presentation/scan_widgets.dart';
import 'package:qanoniah_doc_scan/src/core/session/scan_session.dart';
import 'package:qanoniah_doc_scan/src/core/session/scan_session_repo.dart';
import 'package:qanoniah_doc_scan/src/recognition/data/text_recognizer.dart';

import '../fakes/fake_edge_detector.dart';
import '../helpers/test_host.dart';

/// A camera whose stills are real JPEGs, so the real PDF builder can read them.
class JpegCamera implements CameraSource {
  JpegCamera(this.dir);
  final Directory dir;
  int shots = 0;

  @override
  Future<Either<CameraFailure, Unit>> initialize() async => const Right<CameraFailure, Unit>(unit);
  @override
  Widget preview() => const SizedBox.expand();
  @override
  Stream<CameraFrame> get frames => const Stream<CameraFrame>.empty();
  @override
  Future<Either<CameraFailure, File>> takePicture() async {
    final File f = File('${dir.path}/shot${shots++}.jpg')
      ..writeAsBytesSync(img.encodeJpg(img.Image(width: 120, height: 160)));
    return Right<CameraFailure, File>(f);
  }

  @override
  Future<void> setFlash(ScanFlash flash) async {}
  @override
  bool get hasFlash => true;
  @override
  Future<void> pause() async {}
  @override
  Future<void> resume() async {}
  @override
  Future<void> dispose() async {}
}

class WordsRecognizer implements TextRecognizer {
  @override
  Future<Either<RecognitionFailure, RawRecognition>> recognize(File image, RecognitionLanguage language) async =>
      Right<RecognitionFailure, RawRecognition>(
        RawRecognition(
          blocksAreParagraphs: false,
          blocks: <List<Word>>[
            <Word>[Word(text: 'حكم', box: const Rect.fromLTWH(10, 10, 40, 20), confidence: 0.95)],
          ],
        ),
      );
}

void main() {
  late Directory tmp;
  late Directory shots;
  final List<DocScanEvent> events = <DocScanEvent>[];
  // Events that reached the host during a build: a host calling setState there crashes.
  final List<String> midBuild = <String>[];

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('flow');
    shots = await Directory('${tmp.path}/shots').create();
    events.clear();
    midBuild.clear();
    DocScan.debugDeps = () => ScanFlowDeps(
      sessions: ScanSessionRepo(tempRoot: () async => tmp),
      recognizer: WordsRecognizer(),
      newCamera: () => JpegCamera(shots),
      newEdgeDetector: () => FakeEdgeDetector(const FrameAnalysis(quad: null, sharpness: 0, luminance: 0)),
      permissions: FakePermissionRepo(),
      preparer: FakePagePreparer(),
    );
  });

  tearDown(() async {
    expect(midBuild, isEmpty, reason: 'onEvent was called during a build');
    DocScan.debugDeps = null;
    await tmp.delete(recursive: true);
  });

  DocScanConfig config({bool recognizeText = true, int? maxFileBytes}) => DocScanConfig(
    recognizeText: recognizeText,
    maxFileBytes: maxFileBytes ?? 5 * 1024 * 1024,
    pdfFont: File('example/assets/fonts/NotoSansArabic-Regular.ttf').readAsBytesSync(),
    pdfFontFallback: File('example/assets/fonts/NotoSans-Regular.ttf').readAsBytesSync(),
    onEvent: (DocScanEvent e) {
      if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.persistentCallbacks) midBuild.add(e.name);
      events.add(e);
    },
  );

  Future<void> settle(WidgetTester t, Finder f, {int tries = 100}) async {
    for (int i = 0; i < tries && f.evaluate().isEmpty; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await t.pump(const Duration(milliseconds: 50));
    }
    expect(f, findsWidgets);
  }

  /// Until the scan's route has gone. The app's own «scan» button stays on
  /// screen under the sheet, so it no longer tells the scan closed.
  Future<void> closed(WidgetTester t) async {
    // Gone from screen, and its files deleted (the next scan may start).
    for (int i = 0; i < 100 && (find.byType(DocScanFlow).evaluate().isNotEmpty || DocScan.running); i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await t.pump(const Duration(milliseconds: 50));
    }
    expect(find.byType(DocScanFlow), findsNothing);
  }

  List<String> sessionDirs() => tmp
      .listSync(recursive: true)
      .whereType<Directory>()
      .where((Directory d) => d.parent.path.endsWith('qanoniah_doc_scan') && !d.path.endsWith('/out'))
      .map((Directory d) => d.path)
      .toList();

  Widget host(void Function(Future<DocScanResult?>) onResult, {bool recognizeText = true, int? maxFileBytes}) =>
      testApp(
        Builder(
          builder: (BuildContext context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () =>
                    onResult(DocScan.start(context, config(recognizeText: recognizeText, maxFileBytes: maxFileBytes))),
                child: const Text('scan'),
              ),
            ),
          ),
        ),
      );

  /// Lets a sheet or card finish sliding in or out (camera animations never
  /// settle, so no pumpAndSettle).
  Future<void> frames(WidgetTester t) async {
    for (int i = 0; i < 12; i++) {
      await t.pump(const Duration(milliseconds: 50));
    }
  }

  /// The scan's result, pumping meanwhile: a cancelled scan's files are
  /// deleted after its sheet has gone, before the result arrives.
  Future<DocScanResult?> outcome(WidgetTester t, Future<DocScanResult?> result) async {
    bool done = false;
    DocScanResult? value;
    unawaited(
      result.then((DocScanResult? r) {
        value = r;
        done = true;
      }),
    );
    for (int i = 0; i < 200 && !done; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await t.pump(const Duration(milliseconds: 20));
    }
    expect(done, isTrue, reason: 'the scan returned');
    return value;
  }

  /// Pulls the sheet down from [from] (a header) and discards the scan.
  Future<void> discard(WidgetTester t, {required Finder from}) async {
    await t.dragFrom(t.getCenter(from), const Offset(0, 300));
    await settle(t, find.text('تجاهل المسح؟'));
    await frames(t);
    await t.tap(find.text('تجاهل المسح'));
    await closed(t);
  }

  /// Shutter, then «حفظ الصفحة» on the corner step.
  Future<void> capturePage(WidgetTester t) async {
    await t.tap(find.bySemanticsLabel('التقاط'));
    await settle(t, find.text('حفظ الصفحة'));
    await t.tap(find.text('حفظ الصفحة'));
    await settle(t, find.text('حفظ (1)'));
  }

  testWidgets('capture, review, build, preview, attach returns one PDF and cleans up', (WidgetTester t) async {
    late Future<DocScanResult?> result;
    await t.pumpWidget(host((Future<DocScanResult?> f) => result = f));
    await t.tap(find.text('scan'));
    await settle(t, find.bySemanticsLabel('التقاط'));
    await capturePage(t);
    await t.tap(find.text('حفظ (1)'));
    // The camera hands over to «توضيح الصفحات»; «التالي» goes to review.
    await settle(t, find.text('توضيح الصفحات'));
    expect(find.text('صفحة 1 / 1'), findsOneWidget);
    await t.tap(find.text('التالي'));
    await settle(t, find.bySemanticsLabel('إنشاء مستند قابل للتعديل'));
    expect(find.bySemanticsLabel('معاينة ملف PDF'), findsOneWidget);
    await t.tap(find.bySemanticsLabel('إنشاء مستند قابل للتعديل'));
    await settle(t, find.bySemanticsLabel('إرفاق كملف PDF'), tries: 200);
    expect(find.text('حكم'), findsWidgets);
    await t.pump(const Duration(milliseconds: 300));
    await t.tap(find.text('إرفاق كملف PDF').last);
    DocScanResult? r;
    for (int i = 0; i < 100 && r == null; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await t.pump();
      unawaited(result.then((DocScanResult? v) => r = v));
    }
    expect(r, isNotNull);
    expect(r!.pageCount, 1);
    expect(r!.form, DocScanPdfForm.image);
    expect(r!.fileName, 'مستند-ممسوح-01.pdf');
    expect(r!.pageTexts.single, 'حكم');
    expect(r!.pdf.existsSync(), isTrue);
    expect(sessionDirs(), isEmpty);
    expect(
      events.map((DocScanEvent e) => e.name),
      containsAllInOrder(<String>[
        'scan_started',
        'scan_page_captured',
        'scan_review_opened',
        'scan_build_started',
        'scan_build_completed',
        'scan_preview_opened',
        'scan_attached',
      ]),
    );
  });

  testWidgets('cancel returns null and leaves no files; a second start throws', (WidgetTester t) async {
    late Future<DocScanResult?> result;
    late BuildContext ctx;
    await t.pumpWidget(host((Future<DocScanResult?> f) => result = f));
    ctx = t.element(find.text('scan'));
    await t.tap(find.text('scan'));
    await settle(t, find.bySemanticsLabel('التقاط'));
    expect(() => DocScan.start(ctx, config()), throwsStateError);
    await t.tap(find.text('إلغاء'));
    await closed(t);
    final DocScanResult? r = await outcome(t, result);
    expect(r, isNull);
    expect(sessionDirs(), isEmpty);
    expect(events.last.name, 'scan_cancelled');
  });

  testWidgets('[UT] closing with pages asks «تجاهل المسح؟»: keep goes on, discard closes with nothing (pk2)', (
    WidgetTester t,
  ) async {
    late Future<DocScanResult?> result;
    await t.pumpWidget(host((Future<DocScanResult?> f) => result = f));
    await t.tap(find.text('scan'));
    await settle(t, find.bySemanticsLabel('التقاط'));
    await capturePage(t);
    // Once a page is stored the header has «رجوع»; the pull-down closes.
    await t.dragFrom(t.getCenter(find.text('مسح مستند')), const Offset(0, 300));
    await settle(t, find.text('تجاهل المسح؟'));
    await frames(t);
    // «متابعة المسح»: nothing is lost, the camera stays.
    await t.tap(find.text('متابعة المسح'));
    await frames(t);
    expect(find.text('تجاهل المسح؟'), findsNothing);
    expect(find.bySemanticsLabel('التقاط'), findsOneWidget);
    expect(sessionDirs(), hasLength(1));
    expect(events.map((DocScanEvent e) => e.name), isNot(contains('scan_cancelled')));
    // «تجاهل المسح»: the scan closes, nothing attached, no files left.
    await t.dragFrom(t.getCenter(find.text('مسح مستند')), const Offset(0, 300));
    await settle(t, find.text('تجاهل المسح؟'));
    await frames(t);
    await t.tap(find.text('تجاهل المسح'));
    await closed(t);
    expect(await outcome(t, result), isNull);
    expect(sessionDirs(), isEmpty);
    expect(events.last.name, 'scan_cancelled');
  });

  testWidgets('[IT] «إضافة صفحة» on «توضيح الصفحات» opens the camera with «إلغاء»: no back loop', (
    WidgetTester t,
  ) async {
    await t.pumpWidget(host((Future<DocScanResult?> _) {}));
    await t.tap(find.text('scan'));
    await settle(t, find.bySemanticsLabel('التقاط'));
    await capturePage(t);
    await t.tap(find.text('حفظ (1)'));
    await settle(t, find.text('توضيح الصفحات'));
    await frames(t);
    // Its header button, «إضافة صفحة», opens the camera again.
    await t.tap(find.bySemanticsLabel('إضافة صفحة'));
    await settle(t, find.bySemanticsLabel('التقاط'));
    await frames(t);
    expect(find.text('إلغاء'), findsOneWidget, reason: 'the camera it came from, not a visit from review');
    expect(find.bySemanticsLabel('رجوع'), findsNothing);
    expect(find.text('حفظ (1)'), findsOneWidget, reason: 'the page is kept');
    await discard(t, from: find.text('مسح مستند'));
  });

  testWidgets('[IT] «رجوع» after «حفظ الصفحة» reopens that page: save replaces it, retake drops it', (
    WidgetTester t,
  ) async {
    await t.pumpWidget(host((Future<DocScanResult?> _) {}));
    await t.tap(find.text('scan'));
    await settle(t, find.bySemanticsLabel('التقاط'));
    await capturePage(t);
    await frames(t);
    // A page is stored: «رجوع» where «إلغاء» was.
    expect(find.text('إلغاء'), findsNothing);
    await t.tap(find.bySemanticsLabel('رجوع'));
    await settle(t, find.text('حفظ الصفحة'));
    await frames(t);
    expect(find.text('إعادة الالتقاط'), findsOneWidget, reason: 'the corner step again');
    // «رجوع» on it: back to the camera, the page as it was.
    await t.tap(find.bySemanticsLabel('رجوع'));
    await settle(t, find.text('حفظ (1)'));
    await frames(t);
    expect(find.text('حفظ الصفحة'), findsNothing);
    // Reopened and saved: the same page, not a second one.
    await t.tap(find.bySemanticsLabel('رجوع'));
    await settle(t, find.text('حفظ الصفحة'));
    await t.tap(find.text('حفظ الصفحة'));
    await settle(t, find.text('حفظ (1)'));
    // The page is prepared again on disk before «رجوع» can reopen it.
    for (int i = 0; i < 10; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await t.pump(const Duration(milliseconds: 50));
    }
    expect(find.text('حفظ (2)'), findsNothing);
    expect(events.where((DocScanEvent e) => e.name == 'scan_page_captured'), hasLength(1));
    // Reopened and retaken: the page goes, the camera is back at its start.
    await t.tap(find.bySemanticsLabel('رجوع'));
    await settle(t, find.text('إعادة الالتقاط'));
    await t.tap(find.text('إعادة الالتقاط'));
    await settle(t, find.text('إلغاء'));
    await frames(t);
    expect(find.text('حفظ (1)'), findsNothing, reason: 'no page left');
    expect(find.bySemanticsLabel('رجوع'), findsNothing);
    await t.tap(find.text('إلغاء'));
    await closed(t);
    expect(sessionDirs(), isEmpty);
  });

  testWidgets('[UT] pulling the sheet down from any step closes the scan (pk2)', (WidgetTester t) async {
    late Future<DocScanResult?> result;
    await t.pumpWidget(host((Future<DocScanResult?> f) => result = f, recognizeText: false));
    await t.tap(find.text('scan'));
    await settle(t, find.bySemanticsLabel('التقاط'));
    await capturePage(t);
    await t.tap(find.text('حفظ (1)'));
    await settle(t, find.text('التالي'));
    await t.tap(find.text('التالي'));
    await settle(t, find.text('مراجعة الصفحات'));
    // Review: a pull from the header, past the threshold.
    await t.dragFrom(t.getCenter(find.text('مراجعة الصفحات')), const Offset(0, 300));
    await settle(t, find.text('تجاهل المسح؟'));
    await frames(t);
    await t.tap(find.text('تجاهل المسح'));
    await closed(t);
    expect(await outcome(t, result), isNull);
    expect(sessionDirs(), isEmpty);
  });

  testWidgets('[IT] one sheet over the app: the app stays painted under it and a pull shows it', (
    WidgetTester t,
  ) async {
    await t.pumpWidget(host((Future<DocScanResult?> _) {}));
    await t.tap(find.text('scan'));
    await settle(t, find.bySemanticsLabel('التقاط'));
    // The screen the scan was opened from is still there under the sheet.
    expect(find.text('scan'), findsOneWidget, reason: 'the route is not opaque');
    final double rest = t.getTopLeft(find.text('مسح مستند')).dy;
    final TestGesture g = await t.startGesture(t.getCenter(find.text('مسح مستند')));
    await g.moveBy(const Offset(0, 20));
    await g.moveBy(const Offset(0, 80));
    await t.pump();
    expect(t.getTopLeft(find.text('مسح مستند')).dy, greaterThan(rest + 60), reason: 'the sheet follows the finger');
    await g.up();
    await frames(t);
    expect(t.getTopLeft(find.text('مسح مستند')).dy, closeTo(rest, 1), reason: 'a short pull springs back');
    await t.tap(find.text('إلغاء'));
    await closed(t);
  });

  testWidgets('[IT] every scan header has the design\'s size and a title in the middle of the screen (pk7)', (
    WidgetTester t,
  ) async {
    late Future<DocScanResult?> result;
    await t.pumpWidget(host((Future<DocScanResult?> f) => result = f, recognizeText: false));
    final double middle = t.getSize(find.byType(MaterialApp)).width / 2;
    final List<double> heights = <double>[];

    void checkHeader(String screen, {required Finder title, Finder? button, bool line = false}) {
      // The header holding this title (a step change cross-fades two).
      final Rect header = t.getRect(find.ancestor(of: title, matching: find.byType(ScanHeader)).first);
      // The 1px line under review and preview sits below the 12.
      final double content = header.height - (line ? 1 : 0);
      heights.add(content);
      // 22 above + a 36 row + 12 below; the flash's 44 row gives its 8 back.
      expect(content, 70, reason: '$screen: header height');
      expect(t.getCenter(title).dx, closeTo(middle, 0.5), reason: '$screen: title in the middle');
      if (button != null) {
        final Rect b = t.getRect(button);
        expect(b.size, const Size(36, 36), reason: '$screen: round button 36 x 36');
        expect(b.top - header.top, 22, reason: '$screen: 22 above the button');
        expect(header.bottom - (line ? 1 : 0) - b.bottom, 12, reason: '$screen: 12 below the button');
      }
    }

    await t.tap(find.text('scan'));
    await settle(t, find.bySemanticsLabel('التقاط'));
    checkHeader('camera', title: find.text('مسح مستند'));

    await capturePage(t);
    await t.tap(find.text('حفظ (1)'));
    await settle(t, find.text('التالي'));
    await t.tap(find.text('التالي'));
    await settle(t, find.bySemanticsLabel('معاينة ملف PDF'));
    await frames(t);
    checkHeader('review', title: find.text('مراجعة الصفحات'), button: find.bySemanticsLabel('رجوع'), line: true);

    await t.tap(find.bySemanticsLabel('معاينة ملف PDF'));
    await settle(t, find.bySemanticsLabel('إرفاق كملف PDF'), tries: 200);
    await t.pump(const Duration(milliseconds: 300));
    // The file name with its icon.
    await frames(t);
    final Finder slot = find.descendant(
      of: find.ancestor(of: find.bySemanticsLabel('كل الصفحات'), matching: find.byType(ScanHeader)),
      matching: find.byWidgetPredicate((Widget w) => w is Semantics && (w.properties.header ?? false)),
    );
    checkHeader('preview', title: slot, button: find.bySemanticsLabel('كل الصفحات'), line: true);
    expect(heights.toSet().length, 1, reason: 'the same height on every screen');

    await t.tap(find.text('إرفاق كملف PDF').last);
    for (int i = 0; i < 100; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await t.pump();
      if (find.byType(DocScanFlow).evaluate().isEmpty) break;
    }
    await outcome(t, result);
  });

  testWidgets('[IT] dragging a corner down on the corner step moves the corner, never the sheet (uv0)', (
    WidgetTester t,
  ) async {
    await t.pumpWidget(host((Future<DocScanResult?> _) {}));
    await t.tap(find.text('scan'));
    await settle(t, find.bySemanticsLabel('التقاط'));
    await t.tap(find.bySemanticsLabel('التقاط'));
    await settle(t, find.text('حفظ الصفحة'));
    // The photo loads before its handles show.
    await settle(t, find.byType(AnimatedScale));
    await frames(t);
    // The top-left corner's dot, at the photo's top, where the sheet's pull
    // zone is: the sheet used to take a downward drag from there.
    final Finder dot = find.byType(AnimatedScale).first;
    final Offset was = t.getCenter(dot);
    final double title = t.getTopLeft(find.text('مسح مستند')).dy;
    final TestGesture g = await t.startGesture(was);
    for (int i = 0; i < 8; i++) {
      await g.moveBy(const Offset(0, 20));
      await t.pump();
    }
    expect(t.getCenter(dot).dy, greaterThan(was.dy + 100), reason: 'the corner followed the finger down');
    expect(t.getTopLeft(find.text('مسح مستند')).dy, title, reason: 'the sheet stayed');
    await g.up();
    await frames(t);
    expect(find.text('تجاهل المسح؟'), findsNothing);
    expect(find.text('حفظ الصفحة'), findsOneWidget, reason: 'still on the corner step');
    // No page kept yet: «إلغاء» closes at once.
    await t.tap(find.text('إلغاء'));
    await closed(t);
  });

  testWidgets('[IT] the camera opened from review has a back, not «إلغاء»; it returns with every page', (
    WidgetTester t,
  ) async {
    await t.pumpWidget(host((Future<DocScanResult?> _) {}));
    await t.tap(find.text('scan'));
    await settle(t, find.bySemanticsLabel('التقاط'));
    // First visit: «إلغاء», no back.
    expect(find.text('إلغاء'), findsOneWidget);
    expect(find.bySemanticsLabel('رجوع'), findsNothing);
    await capturePage(t);
    await t.tap(find.text('حفظ (1)'));
    await settle(t, find.text('التالي'));
    await t.tap(find.text('التالي'));
    await settle(t, find.text('إضافة صفحة'));
    await t.tap(find.text('إضافة صفحة'));
    await settle(t, find.bySemanticsLabel('التقاط'));
    await frames(t);
    // From review: a back where «إلغاء» was.
    expect(find.text('إلغاء'), findsNothing);
    await t.tap(find.bySemanticsLabel('رجوع'));
    await settle(t, find.text('مراجعة الصفحات'));
    await frames(t);
    expect(find.text('صفحة 1'), findsOneWidget, reason: 'the page is kept');
    expect(find.text('تجاهل المسح؟'), findsNothing, reason: 'back is not a close');
    await discard(t, from: find.text('مراجعة الصفحات'));
  });

  testWidgets('[UT] «حفظ (N)» is as wide as its label, clear of the shutter', (WidgetTester t) async {
    await t.pumpWidget(host((Future<DocScanResult?> _) {}));
    await t.tap(find.text('scan'));
    await settle(t, find.bySemanticsLabel('التقاط'));
    await capturePage(t);
    await frames(t);
    final Rect pill = t.getRect(find.ancestor(of: find.text('حفظ (1)'), matching: find.byType(Material)).first);
    final Rect label = t.getRect(find.text('حفظ (1)'));
    final Rect shutter = t.getRect(find.bySemanticsLabel('التقاط'));
    expect(pill.width, closeTo(label.width + 2 * 16, 1), reason: 'its label and 16 either side, no more');
    // Right to left: the pill sits at the bar's left edge (24 in), the shutter
    // in the middle, with room between (the test font's square glyphs make the
    // label far wider than on a phone).
    expect(pill.left, closeTo(24, 1), reason: 'at the edge, not stretched toward the shutter');
    expect(shutter.left - pill.right, greaterThan(0), reason: 'not up against the shutter');
    await discard(t, from: find.text('مسح مستند'));
  });

  testWidgets('[UT] no «تدوير» on the corner step or on «توضيح الصفحات»', (WidgetTester t) async {
    await t.pumpWidget(host((Future<DocScanResult?> _) {}));
    await t.tap(find.text('scan'));
    await settle(t, find.bySemanticsLabel('التقاط'));
    await t.tap(find.bySemanticsLabel('التقاط'));
    await settle(t, find.text('حفظ الصفحة'));
    expect(find.bySemanticsLabel('تدوير'), findsNothing);
    await t.tap(find.text('حفظ الصفحة'));
    await settle(t, find.text('حفظ (1)'));
    await t.tap(find.text('حفظ (1)'));
    await settle(t, find.text('توضيح الصفحات'));
    await frames(t);
    expect(find.bySemanticsLabel('تدوير'), findsNothing);
    await discard(t, from: find.text('توضيح الصفحات'));
  });

  testWidgets('[UT] a short pull springs back and keeps the scan', (WidgetTester t) async {
    await t.pumpWidget(host((Future<DocScanResult?> _) {}));
    await t.tap(find.text('scan'));
    await settle(t, find.bySemanticsLabel('التقاط'));
    await t.dragFrom(t.getCenter(find.text('مسح مستند')), const Offset(0, 40));
    await frames(t);
    expect(find.bySemanticsLabel('التقاط'), findsOneWidget);
    expect(find.text('تجاهل المسح؟'), findsNothing);
    // Close the empty scan for the next test.
    await t.tap(find.text('إلغاء'));
    await closed(t);
  });

  testWidgets('without text recognition review offers only the photo PDF, and nothing is read', (WidgetTester t) async {
    late Future<DocScanResult?> result;
    await t.pumpWidget(host((Future<DocScanResult?> f) => result = f, recognizeText: false));
    await t.tap(find.text('scan'));
    await settle(t, find.bySemanticsLabel('التقاط'));
    await capturePage(t);
    await t.tap(find.text('حفظ (1)'));
    await settle(t, find.text('التالي'));
    await t.tap(find.text('التالي'));
    await settle(t, find.bySemanticsLabel('معاينة ملف PDF'));
    expect(find.bySemanticsLabel('إنشاء مستند قابل للتعديل'), findsNothing);
    await t.tap(find.bySemanticsLabel('معاينة ملف PDF'));
    await settle(t, find.bySemanticsLabel('إرفاق كملف PDF'), tries: 200);
    expect(find.text('حكم'), findsNothing);
    await t.pump(const Duration(milliseconds: 300));
    await t.tap(find.text('إرفاق كملف PDF').last);
    DocScanResult? r;
    for (int i = 0; i < 100 && r == null; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await t.pump();
      unawaited(result.then((DocScanResult? v) => r = v));
    }
    expect(r!.form, DocScanPdfForm.image);
    expect(r!.pageTexts.single, isEmpty);
  });

  testWidgets('[IT] a file over the size limit offers «مراجعة الصفحات»: back to review with every page (owner)', (
    WidgetTester t,
  ) async {
    await t.pumpWidget(host((Future<DocScanResult?> _) {}, recognizeText: false, maxFileBytes: 1));
    await t.tap(find.text('scan'));
    await settle(t, find.bySemanticsLabel('التقاط'));
    await capturePage(t);
    await t.tap(find.text('حفظ (1)'));
    await settle(t, find.text('التالي'));
    await t.tap(find.text('التالي'));
    await settle(t, find.bySemanticsLabel('معاينة ملف PDF'));
    await t.tap(find.bySemanticsLabel('معاينة ملف PDF'));
    await settle(t, find.textContaining('احذف بعض الصفحات'), tries: 200);
    expect(find.bySemanticsLabel('إعادة المحاولة'), findsNothing, reason: 'the same pages would fail again');
    expect(find.bySemanticsLabel('إلغاء'), findsOneWidget);

    await t.tap(find.bySemanticsLabel('مراجعة الصفحات'));
    await settle(t, find.text('اسحب الصفحة لتغيير ترتيبها في الملف.'));
    expect(find.text('اسحب الصفحة لتغيير ترتيبها في الملف.'), findsOneWidget, reason: 'review again');
    await t.pump(const Duration(milliseconds: 600)); // the step cross-fade
    expect(find.textContaining('احذف بعض الصفحات'), findsNothing, reason: 'the build screen is gone');
    expect(find.text('صفحة 1'), findsOneWidget, reason: 'the page is kept');
    await discard(t, from: find.text('مراجعة الصفحات'));
  });

  testWidgets('[IT] review offers «معاينة ملف PDF», not «إرفاق»: attaching comes only after the preview (pk6)', (
    WidgetTester t,
  ) async {
    await t.pumpWidget(host((Future<DocScanResult?> _) {}));
    await t.tap(find.text('scan'));
    await settle(t, find.bySemanticsLabel('التقاط'));
    await capturePage(t);
    await t.tap(find.text('حفظ (1)'));
    await settle(t, find.text('التالي'));
    await t.tap(find.text('التالي'));
    await settle(t, find.bySemanticsLabel('معاينة ملف PDF'));
    expect(find.text('إرفاق كملف PDF'), findsNothing, reason: 'review never attaches');
    await t.tap(find.bySemanticsLabel('معاينة ملف PDF'));
    await settle(t, find.bySemanticsLabel('إرفاق كملف PDF'), tries: 200);
    expect(find.text('إرفاق كملف PDF'), findsWidgets, reason: 'the preview attaches');
    // Photo pages: no text tip, no word selection.
    expect(find.text('يمكنك تحديد أي نص لحجبه أو تعديله قبل الإرسال.'), findsNothing);
  });
}
