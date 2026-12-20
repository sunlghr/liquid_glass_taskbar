import 'package:material_ui/material_ui.dart';

/// Vector system glyphs rendered in the taskbar's Start and Search slots.
class WindowsLogoGlyph extends StatelessWidget {
  const WindowsLogoGlyph({this.size = 20, super.key});

  final double size;

  @override
  Widget build(BuildContext context) {
    final cell = (size - 2.2) / 2;
    return SizedBox(
      width: size,
      height: size,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              _pane(cell, const Color(0xFF2CB1FF), topLeft: true),
              _pane(cell, const Color(0xFF1A9BFF), topRight: true),
            ],
          ),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              _pane(cell, const Color(0xFF0E88F0), bottomLeft: true),
              _pane(cell, const Color(0xFF0072DC), bottomRight: true),
            ],
          ),
        ],
      ),
    );
  }

  Widget _pane(
    double size,
    Color color, {
    bool topLeft = false,
    bool topRight = false,
    bool bottomLeft = false,
    bool bottomRight = false,
  }) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.only(
          topLeft: Radius.circular(topLeft ? 2.5 : 0.8),
          topRight: Radius.circular(topRight ? 2.5 : 0.8),
          bottomLeft: Radius.circular(bottomLeft ? 2.5 : 0.8),
          bottomRight: Radius.circular(bottomRight ? 2.5 : 0.8),
        ),
      ),
    );
  }
}

class SearchRingGlyph extends StatelessWidget {
  const SearchRingGlyph({this.size = 20, super.key});

  final double size;

  @override
  Widget build(BuildContext context) {
    return ShaderMask(
      shaderCallback: (bounds) => const LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [Color(0xFF3FD0FF), Color(0xFF287EFF)],
      ).createShader(bounds),
      child: Icon(
        Icons.search_rounded,
        size: size + 2,
        color: Colors.white,
      ),
    );
  }
}
