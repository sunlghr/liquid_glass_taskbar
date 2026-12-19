import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import '../models/taskbar_models.dart';

class AppTabItem extends StatefulWidget {
  const AppTabItem({
    required this.item,
    required this.isDarkGlass,
    required this.onTap,
    required this.onMiddleClick,
    super.key,
  });

  final AppWindowItem item;
  final bool isDarkGlass;
  final VoidCallback onTap;
  final VoidCallback onMiddleClick;

  @override
  State<AppTabItem> createState() => _AppTabItemState();
}

class _AppTabItemState extends State<AppTabItem> {
  bool _hovered = false;
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final active = widget.item.isActive;
    final pillColor = active
        ? (widget.isDarkGlass
            ? Colors.white.withValues(alpha: 0.22)
            : Colors.white.withValues(alpha: 0.42))
        : _hovered
            ? (widget.isDarkGlass
                ? Colors.white.withValues(alpha: 0.13)
                : Colors.white.withValues(alpha: 0.28))
            : Colors.transparent;

    final borderColor = active
        ? Colors.white.withValues(alpha: widget.isDarkGlass ? 0.24 : 0.55)
        : _hovered
            ? Colors.white.withValues(alpha: widget.isDarkGlass ? 0.14 : 0.30)
            : Colors.transparent;

    final indicatorColor = active
        ? const Color(0xFF0A84FF)
        : (widget.isDarkGlass
            ? Colors.white.withValues(alpha: 0.65)
            : Colors.white.withValues(alpha: 0.85));

    return Tooltip(
      message: widget.item.title,
      waitDuration: const Duration(milliseconds: 450),
      child: MouseRegion(
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() {
          _hovered = false;
          _pressed = false;
        }),
        cursor: SystemMouseCursors.click,
        child: Listener(
          onPointerDown: (event) {
            if (event.buttons == kMiddleMouseButton) {
              widget.onMiddleClick();
              return;
            }
            if (event.buttons == kPrimaryMouseButton) {
              setState(() => _pressed = true);
            }
          },
          onPointerUp: (_) {
            if (_pressed) {
              setState(() => _pressed = false);
            }
          },
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.onTap,
            child: AnimatedScale(
              scale: _pressed ? 0.90 : (_hovered ? 1.07 : 1.0),
              duration: const Duration(milliseconds: 140),
              curve: Curves.easeOutCubic,
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 160),
                curve: Curves.easeOutCubic,
                width: 44,
                height: 44,
                margin: const EdgeInsets.symmetric(horizontal: 2),
                decoration: BoxDecoration(
                  color: pillColor,
                  borderRadius: BorderRadius.circular(13),
                  border: Border.all(color: borderColor, width: 0.8),
                ),
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(bottom: 3),
                      child: _buildIcon(),
                    ),
                    Positioned(
                      bottom: 3,
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 180),
                        curve: Curves.easeOutCubic,
                        width: active ? 18 : (_hovered ? 14 : 10),
                        height: active ? 3.2 : 2.6,
                        decoration: BoxDecoration(
                          color: indicatorColor,
                          borderRadius: BorderRadius.circular(999),
                          boxShadow: active
                              ? [
                                  BoxShadow(
                                    color: const Color(0xFF0A84FF)
                                        .withValues(alpha: 0.45),
                                    blurRadius: 6,
                                  ),
                                ]
                              : null,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildIcon() {
    if (widget.item.iconPng.isNotEmpty) {
      return Image.memory(
        widget.item.iconPng,
        width: 24,
        height: 24,
        fit: BoxFit.contain,
        filterQuality: FilterQuality.high,
        gaplessPlayback: true,
        errorBuilder: (_, _, _) => _fallbackGlyph(),
      );
    }
    return _fallbackGlyph();
  }

  Widget _fallbackGlyph() {
    return Icon(
      Icons.apps_rounded,
      size: 22,
      color: widget.isDarkGlass
          ? Colors.white.withValues(alpha: 0.88)
          : const Color(0xFF1F2329),
    );
  }
}

class SystemActionTile extends StatefulWidget {
  const SystemActionTile({
    required this.tooltip,
    required this.isDarkGlass,
    required this.onTap,
    required this.child,
    super.key,
  });

  final String tooltip;
  final bool isDarkGlass;
  final VoidCallback onTap;
  final Widget child;

  @override
  State<SystemActionTile> createState() => _SystemActionTileState();
}

class _SystemActionTileState extends State<SystemActionTile> {
  bool _hovered = false;
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: widget.tooltip,
      waitDuration: const Duration(milliseconds: 450),
      child: MouseRegion(
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() {
          _hovered = false;
          _pressed = false;
        }),
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: (_) => setState(() => _pressed = true),
          onTapUp: (_) => setState(() => _pressed = false),
          onTapCancel: () => setState(() => _pressed = false),
          onTap: widget.onTap,
          child: AnimatedScale(
            scale: _pressed ? 0.90 : (_hovered ? 1.07 : 1.0),
            duration: const Duration(milliseconds: 140),
            curve: Curves.easeOutCubic,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 160),
              width: 42,
              height: 42,
              margin: const EdgeInsets.symmetric(horizontal: 2),
              decoration: BoxDecoration(
                color: _hovered
                    ? (widget.isDarkGlass
                        ? Colors.white.withValues(alpha: 0.13)
                        : Colors.white.withValues(alpha: 0.30))
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(13),
              ),
              alignment: Alignment.center,
              child: widget.child,
            ),
          ),
        ),
      ),
    );
  }
}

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
