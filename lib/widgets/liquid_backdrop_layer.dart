import 'package:flutter/widgets.dart';

import '../models/taskbar_models.dart';

/// Renders the live DXGI desktop capture texture aligned 1:1 with the real
/// Wallpaper Engine / desktop pixels behind the taskbar window.
class LiquidBackdropLayer extends StatelessWidget {
  const LiquidBackdropLayer({
    required this.backdrop,
    this.isDarkGlass = false,
    super.key,
  });

  final BackdropInfo backdrop;
  final bool isDarkGlass;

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

    return ClipRect(
      child: Stack(
        fit: StackFit.expand,
        children: [
          Positioned(
            left: -backdrop.marginLeft / dpr,
            bottom: -backdrop.marginBottom / dpr,
            width: backdrop.captureWidth / dpr,
            height: backdrop.captureHeight / dpr,
            child: Texture(
              textureId: backdrop.textureId,
              filterQuality: FilterQuality.medium,
            ),
          ),
        ],
      ),
    );
  }
}
