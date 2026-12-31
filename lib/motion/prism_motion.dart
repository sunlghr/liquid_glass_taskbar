import 'package:flutter/widgets.dart';
import 'package:prism_ui/fade_through.dart'
    show FadeThroughTransition, PageTransitionSwitcher;
import 'package:prism_ui/metrics.dart' show commonDuration;
import 'package:prism_ui/motion.dart' as prism_motion;
import 'package:prism_ui/navigation_dock.dart' show ElasticHover, ElasticPress;
import 'package:prism_ui/theme_data.dart' show Easing;

/// App-wide motion layer backed by `prism_ui`.
///
/// Keeping every curve, spring and transition behind this small facade lets
/// the liquid-glass surfaces share one iOS-style motion language while the
/// window geometry itself stays free of bouncy overshoot where smoothness is
/// critical (popup shells and taskbar docking).
///
/// Only the specific prism_ui animation libraries are imported (instead of the
/// umbrella `prism_ui.dart`) so unrelated widget libraries are not pulled in.
abstract final class PrismMotion {
  /// Shared iOS-like curves from prism_ui's `Easing`.
  static const Curve standard = Easing.standard;
  static const Curve decelerate = Easing.standardDecelerate;
  static const Curve accelerate = Easing.standardAccelerate;
  static const Curve emphasizedDecelerate = Easing.emphasizedDecelerate;

  /// Shared durations derived from prism_ui's common motion cadence.
  static const Duration common = commonDuration;
  static const Duration fast = Duration(milliseconds: 180);
  static const Duration exit = Duration(milliseconds: 210);

  /// prism_ui droplet spring: soft, quick settle with a hint of overshoot.
  static final SpringDescription dropletSpring = prism_motion.dropletSpring;

  /// Mirrors prism_ui's dock press spring so pressed glass feels identical.
  static final SpringDescription pressSpring =
      SpringDescription.withDampingRatio(mass: 1, stiffness: 311, ratio: 0.593);

  /// Wraps a spring as a bounded [Curve] that finishes at exactly 1.0.
  static Curve springCurve(SpringDescription spring, Duration duration) {
    return prism_motion.SpringCurve(
      spring,
      seconds: duration.inMicroseconds / Duration.microsecondsPerSecond,
    );
  }

  /// Icon bloom used by taskbar tabs when windows open.
  static final Curve tabBloomCurve = springCurve(
    SpringDescription.withDampingRatio(mass: 1, stiffness: 180, ratio: 0.62),
    const Duration(milliseconds: 270),
  );

  /// Playful-yet-calm pop used for hover lift / drag pop-in.
  static final Curve hoverCurve = springCurve(
    SpringDescription.withDampingRatio(mass: 1, stiffness: 240, ratio: 0.72),
    const Duration(milliseconds: 160),
  );

  static final Curve popCurve = springCurve(
    SpringDescription.withDampingRatio(mass: 1, stiffness: 280, ratio: 0.64),
    const Duration(milliseconds: 230),
  );

  // --- prism_ui popup.dart AnchoredPopupRoute / PopupMenuCard popup physics ---

  /// One spring opens the popup platter from its anchor pill to the full card.
  static final SpringDescription popupOpenSpring =
      SpringDescription.withDampingRatio(mass: 1, stiffness: 400, ratio: 0.754);

  /// A later, second spring squares off the capsule corners of the platter.
  static final SpringDescription popupCornerSpring =
      SpringDescription.withDampingRatio(mass: 1, stiffness: 324, ratio: 0.75);

  static const Duration popupOpenDuration = Duration(milliseconds: 450);
  static const Duration popupCloseDuration = Duration(milliseconds: 260);
  static const Curve popupCloseCurve = Cubic(0.28, 0.0, 0.16, 1.0);
  static const double popupCornerDelaySeconds = 0.07;
  static const double popupCornerReachPerWidth = 0.48;
  static const double popupContentBlur = 4.0;
  static const double popupContentBlurBump = 1.9;

  /// prism_ui PopupMenu card radius: AppCorner.md (16) + cardInset (8) = 24,
  /// rendered as a continuous rounded superellipse.
  static const double popupCardRadius = 24.0;

  /// prism_ui popup platter at progress 0: a small glass dot measuring 0.41 x
  /// the anchor control's shortest side, centered on the control.
  static const double popupPlatterInControl = 0.41;

  /// prism_ui's shrink dismissal (no source-control snapshot): the card
  /// scales toward the anchor to 0.8 while fading out over 200 ms.
  static const double popupDismissScale = 0.8;

  /// prism_ui's `riseAndFall`: the quick iOS droplet swell that briefly bumps
  /// the opening content blur after the popup starts moving.
  static double popupBlurBump(double seconds) =>
      prism_motion.riseAndFall(seconds, 0.069, 2.1);
}

/// Prism UI's elastic press + iPadOS hover lift in one wrapper.
///
/// `ElasticPress` only paints a transform (layout/hit-testing stay intact) and
/// uses a raw [Listener], so it composes with our existing GestureDetectors,
/// hover bubbles and drag handlers.
class PrismElastic extends StatelessWidget {
  const PrismElastic({
    super.key,
    required this.child,
    this.enabled = true,
    this.maxGrowth = 5.0,
    this.hoverLift = true,
  });

  final Widget child;
  final bool enabled;
  final double maxGrowth;
  final bool hoverLift;

  @override
  Widget build(BuildContext context) {
    Widget content = child;
    if (hoverLift) {
      content = ElasticHover(child: content);
    }
    return ElasticPress(enabled: enabled, maxGrowth: maxGrowth, child: content);
  }
}

/// Prism UI fade-through page switch (fade out + zoom/fade in) with an
/// expanding stack so full-panel pages keep their layout size during the swap.
class PrismFadeThroughSwitcher extends StatelessWidget {
  const PrismFadeThroughSwitcher({
    super.key,
    required this.child,
    this.duration = PrismMotion.common,
    this.expand = true,
    this.alignment = Alignment.center,
  });

  final Widget child;
  final Duration duration;
  final bool expand;
  final AlignmentGeometry alignment;

  @override
  Widget build(BuildContext context) {
    return PageTransitionSwitcher(
      duration: duration,
      transitionBuilder:
          (
            Widget child,
            Animation<double> primaryAnimation,
            Animation<double> secondaryAnimation,
          ) {
            return FadeThroughTransition(
              animation: primaryAnimation,
              secondaryAnimation: secondaryAnimation,
              child: child,
            );
          },
      layoutBuilder: (List<Widget> entries) {
        return Stack(
          fit: expand ? StackFit.expand : StackFit.loose,
          alignment: alignment,
          children: entries,
        );
      },
      child: child,
    );
  }
}
