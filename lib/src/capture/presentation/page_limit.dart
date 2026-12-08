import 'package:flutter/material.dart';

import '../../core/doc_scan_icons.dart';
import '../../core/doc_scan_strings.dart';
import '../../core/doc_scan_theme.dart';
import '../../core/presentation/scan_widgets.dart';
import '../../core/scan_metrics.dart';

/// The page limit on the camera (design «Full App - Document Scan», `scanAtMax`),
/// shown only when the host sets `DocScanConfig.maxPages`.

/// «3 من 15» above the shutter: a translucent pill that turns [DocScanTheme.warning]
/// once the scan is full.
class PageLimitTag extends StatelessWidget {
  const PageLimitTag({super.key, required this.count, required this.max, required this.strings});

  final int count;
  final int max;
  final DocScanStrings strings;

  @override
  Widget build(BuildContext context) {
    final DocScanTheme t = DocScanTheme.of(context);
    final bool full = count >= max;
    return AnimatedContainer(
      // Design: the pill's color eases over 200 ms.
      duration: const Duration(milliseconds: 200),
      height: 26,
      padding: ScanMetrics.limitTag,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: full ? t.warning : t.onCameraSurface.withValues(alpha: 0.18),
        borderRadius: ScanMetrics.radius(26),
      ),
      child: Text(
        strings.pageOfMax(count, max),
        maxLines: 1,
        style: t.bodyStyle
            .sized(12, 18)
            .copyWith(
              color: t.onCameraSurface,
              fontWeight: FontWeight.w700,
              fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
            ),
      ),
    );
  }
}

/// «توقفت الكاميرا» in place of the picture while the scan is full.
class CameraOffPanel extends StatelessWidget {
  const CameraOffPanel({super.key, required this.max, required this.strings});

  final int max;
  final DocScanStrings strings;

  @override
  Widget build(BuildContext context) {
    final DocScanTheme t = DocScanTheme.of(context);
    final String? glyph = t.icons.cameraOff;
    return Semantics(
      liveRegion: true,
      child: ColoredBox(
        color: t.cameraSurface,
        child: Center(
          child: Padding(
            padding: ScanMetrics.limitPanel,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                if (glyph != null) ...<Widget>[
                  Container(
                    width: 56,
                    height: 56,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(color: t.onCameraSurface.withValues(alpha: 0.08), shape: BoxShape.circle),
                    child: DocScanIcon(glyph, size: 28, color: t.onCameraSurface),
                  ),
                  const SizedBox(height: 12),
                ],
                Text(
                  strings.cameraOffTitle,
                  textAlign: TextAlign.center,
                  style: t.bodyStyle.sized(16, 24).copyWith(color: t.onCameraSurface, fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 12),
                Text(
                  strings.cameraOffBody(max),
                  textAlign: TextAlign.center,
                  style: t.bodyStyle.sized(13, 20).copyWith(color: t.onCameraSurface.withValues(alpha: 0.7)),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// «لا يمكنك تصوير المزيد»: the card the camera shows once the scan holds
/// [max] pages. Its one action, «مراجعة الصفحات», calls [onReview]; the system
/// back closes the card and leaves the camera on [CameraOffPanel].
Future<void> showPageLimitCard(
  BuildContext context, {
  required int max,
  required DocScanStrings strings,
  required VoidCallback onReview,
}) async {
  final DocScanTheme t = DocScanTheme.of(context);
  final bool? review = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    barrierColor: t.cameraSurface.withValues(alpha: 0.72),
    builder: (BuildContext dialog) =>
        _PageLimitCard(max: max, strings: strings, onReview: () => Navigator.of(dialog).pop(true)),
  );
  if (review ?? false) onReview();
}

class _PageLimitCard extends StatelessWidget {
  const _PageLimitCard({required this.max, required this.strings, required this.onReview});

  final int max;
  final DocScanStrings strings;
  final VoidCallback onReview;

  @override
  Widget build(BuildContext context) {
    final DocScanTheme t = DocScanTheme.of(context);
    final String? glyph = t.icons.warning;
    return Center(
      child: Padding(
        padding: ScanMetrics.limitCardMargin,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 320),
          // The dialog route already names itself for screen readers.
          child: Material(
            color: t.surface,
            borderRadius: ScanMetrics.radius(20),
            shadowColor: t.primary.withValues(alpha: 0.18),
            elevation: 12,
            child: Padding(
              padding: ScanMetrics.limitCard,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  if (glyph != null) ...<Widget>[
                    Container(
                      width: 56,
                      height: 56,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(color: t.warningSurface, shape: BoxShape.circle),
                      child: DocScanIcon(glyph, size: 28, color: t.warning),
                    ),
                    const SizedBox(height: 12),
                  ],
                  Text(
                    strings.limitTitle,
                    textAlign: TextAlign.center,
                    style: t.bodyStyle.sized(17, 26).copyWith(color: t.onSurface, fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    strings.limitBody(max),
                    textAlign: TextAlign.center,
                    style: t.bodyStyle.sized(14, 22).copyWith(color: t.onSurfaceMuted),
                  ),
                  const SizedBox(height: 20),
                  ScanPrimaryButton(label: strings.reviewPages, onPressed: onReview),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
