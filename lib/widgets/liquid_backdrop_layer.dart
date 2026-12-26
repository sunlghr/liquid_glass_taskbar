import 'package:flutter/widgets.dart';

import '../models/taskbar_models.dart';

/// Renders the live DWM desktop capture texture aligned 1:1 with the real
/// Wallpaper Engine / desktop pixels behind the taskbar window.
///
/// When [topClampY] is greater than 0 (for example during floating -> docked
/// transitions and while docked), pixels strictly above [topClampY] are filled
/// by vertically edge-extending the 1 logical-pixel row at [topClampY] (exact
/// `TileMode.clamp` semantics). This guarantees zero black blur halo along the
/// glass top bevel while preventing frost blur or hairline outward taps from
/// pulling premature maximizing-window pixels above the work-area edge into the
/// docked taskbar.
class LiquidBackdropLayer extends StatelessWidget {
  const LiquidBackdropLayer({
    required this.backdrop,
    this.isDarkGlass = false,
    this.topClampY = 0.0,
    super.key,
  });

  final BackdropInfo backdrop;
  final bool isDarkGlass;
  final double topClampY;

  @override
  Widget build(BuildContext context) {
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final hasValidTexture = backdrop.textureId >= 0 &&
        backdrop.captureWidth > 0 &&
        backdrop.captureHeight > 0;

    if (!hasValidTexture) {
      return DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.centerLeft,
            end: Alignment.centerRight,
            colors: isDarkGlass
                ? const [Color(0xFF1D2230), Color(0xFF282E3E), Color(0xFF1A1E28)]
                : const [Color(0xFFEBD9C5), Color(0xFFD6B99B), Color(0xFFF0E1D0)],
          ),
        ),
        child: const SizedBox.expand(),
      );
    }

    final texLeft = -backdrop.marginLeft / dpr;
    final texBottom = -backdrop.marginBottom / dpr;
    final texWidth = backdrop.captureWidth / dpr;
    final texHeight = backdrop.captureHeight / dpr;

    Widget buildAlignedTexture() => Stack(
          fit: StackFit.expand,
          children: [
            Positioned(
              left: texLeft,
              bottom: texBottom,
              width: texWidth,
              height: texHeight,
              child: Texture(
                textureId: backdrop.textureId,
                filterQuality: FilterQuality.medium,
              ),
            ),
          ],
        );

    final clampY = topClampY.isFinite ? topClampY : 0.0;
    if (clampY <= 0.5) {
      return ClipRect(child: buildAlignedTexture());
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final zoneH = constraints.maxHeight;
        final zoneW = constraints.maxWidth;
        final safeClampY = clampY.clamp(0.0, (zoneH - 2.0).clamp(0.0, zoneH));
        if (safeClampY <= 0.5 || zoneW <= 1.0 || zoneH <= 2.0) {
          return ClipRect(child: buildAlignedTexture());
        }

        // Convert the zone-top coordinate [safeClampY] into texture-local
        // vertical offset so the 1px strip samples the exact row at safeClampY.
        final rowBottomFromZoneBottom = zoneH - safeClampY - 1.0;
        final sliceTexBottom = texBottom - rowBottomFromZoneBottom;

        return ClipRect(
          child: Stack(
            fit: StackFit.expand,
            children: [
              // 1:1 live desktop pixels from safeClampY down to monitor bottom.
              Positioned(
                left: 0,
                right: 0,
                top: safeClampY,
                bottom: 0,
                child: ClipRect(child: buildAlignedTexture()),
              ),
              // Vertical edge-extension of the row at safeClampY upward to top
              // of the morph zone (keeps alpha == 1.0 with zero window bleed).
              Positioned(
                left: 0,
                right: 0,
                top: 0,
                height: safeClampY + 0.5,
                child: ClipRect(
                  child: FittedBox(
                    fit: BoxFit.fill,
                    child: SizedBox(
                      width: zoneW,
                      height: 1.0,
                      child: ClipRect(
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            Positioned(
                              left: texLeft,
                              bottom: sliceTexBottom,
                              width: texWidth,
                              height: texHeight,
                              child: Texture(
                                textureId: backdrop.textureId,
                                filterQuality: FilterQuality.low,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
