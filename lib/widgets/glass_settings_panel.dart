import 'dart:ui' as ui;

import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:material_ui/material_ui.dart';

import '../models/taskbar_models.dart';

class GlassSettingsPanel extends StatelessWidget {
  const GlassSettingsPanel({
    required this.tuning,
    required this.hideNativeTaskbar,
    required this.excludeFromCapture,
    required this.onTuningChanged,
    required this.onToggleHideNativeTaskbar,
    required this.onToggleExcludeFromCapture,
    required this.onRecenter,
    required this.onClosePanel,
    required this.onQuitApp,
    super.key,
  });

  final GlassTuningConfig tuning;
  final bool hideNativeTaskbar;
  final bool excludeFromCapture;
  final ValueChanged<GlassTuningConfig> onTuningChanged;
  final ValueChanged<bool> onToggleHideNativeTaskbar;
  final ValueChanged<bool> onToggleExcludeFromCapture;
  final VoidCallback onRecenter;
  final VoidCallback onClosePanel;
  final VoidCallback onQuitApp;

  @override
  Widget build(BuildContext context) {
    final isDark = tuning.isDarkGlass;
    final fg = isDark ? Colors.white : const Color(0xFF1A1D24);
    final subFg = fg.withValues(alpha: 0.68);
    final impellerActive = ui.ImageFilter.isShaderFilterSupported;

    return GlassContainer(
      useOwnLayer: true,
      quality: GlassQuality.premium,
      shape: const LiquidRoundedSuperellipse(borderRadius: 20),
      settings: tuning.toPopoverSettings(),
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Text(
                'Liquid Glass设置',
                style: TextStyle(
                  color: fg,
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: (impellerActive
                          ? const Color(0xFF34C759)
                          : const Color(0xFFFF9F0A))
                      .withValues(alpha: 0.18),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  impellerActive ? 'Impeller 折射' : '兼容模式',
                  style: TextStyle(
                    color: impellerActive
                        ? const Color(0xFF1F8A3D)
                        : const Color(0xFFB25E00),
                    fontSize: 10.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const Spacer(),
              _MiniTextAction(
                label: '居中',
                color: subFg,
                onTap: onRecenter,
              ),
              const SizedBox(width: 6),
              _MiniTextAction(
                label: '退出',
                color: const Color(0xFFE53935),
                onTap: onQuitApp,
              ),
              const SizedBox(width: 4),
              GestureDetector(
                onTap: onClosePanel,
                child: MouseRegion(
                  cursor: SystemMouseCursors.click,
                  child: Icon(
                    Icons.cancel_rounded,
                    size: 18,
                    color: subFg,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          _SliderRow(
            label: '折射厚度',
            valueLabel: tuning.thickness.toStringAsFixed(0),
            value: tuning.thickness,
            min: 6,
            max: 56,
            fg: fg,
            subFg: subFg,
            onChanged: (v) => onTuningChanged(tuning.copyWith(thickness: v)),
          ),
          _SliderRow(
            label: '折射率',
            valueLabel: tuning.refractiveIndex.toStringAsFixed(2),
            value: tuning.refractiveIndex,
            min: 1.0,
            max: 1.55,
            fg: fg,
            subFg: subFg,
            onChanged: (v) =>
                onTuningChanged(tuning.copyWith(refractiveIndex: v)),
          ),
          _SliderRow(
            label: '边缘色散',
            valueLabel: tuning.chromaticAberration.toStringAsFixed(2),
            value: tuning.chromaticAberration,
            min: 0.0,
            max: 0.6,
            fg: fg,
            subFg: subFg,
            onChanged: (v) =>
                onTuningChanged(tuning.copyWith(chromaticAberration: v)),
          ),
          _SliderRow(
            label: '模糊 / 霜雾',
            valueLabel:
                '${tuning.blur.toStringAsFixed(1)} / ${tuning.frost.toStringAsFixed(0)}',
            value: tuning.blur,
            min: 0.0,
            max: 8.0,
            fg: fg,
            subFg: subFg,
            onChanged: (v) => onTuningChanged(
              tuning.copyWith(blur: v, frost: v * 2.2),
            ),
          ),
          const Spacer(),
          Row(
            children: [
              Expanded(
                child: _SwitchItem(
                  label: '隐藏原任务栏',
                  value: hideNativeTaskbar,
                  fg: fg,
                  onChanged: onToggleHideNativeTaskbar,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _SwitchItem(
                  label: '深色玻璃',
                  value: tuning.isDarkGlass,
                  fg: fg,
                  onChanged: (v) =>
                      onTuningChanged(tuning.copyWith(isDarkGlass: v)),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          _SwitchItem(
            label: '截屏隐藏自身防鬼影 (WDA_EXCLUDEFROMCAPTURE)',
            value: excludeFromCapture,
            fg: fg,
            onChanged: onToggleExcludeFromCapture,
          ),
        ],
      ),
    );
  }
}

class _SliderRow extends StatelessWidget {
  const _SliderRow({
    required this.label,
    required this.valueLabel,
    required this.value,
    required this.min,
    required this.max,
    required this.fg,
    required this.subFg,
    required this.onChanged,
  });

  final String label;
  final String valueLabel;
  final double value;
  final double min;
  final double max;
  final Color fg;
  final Color subFg;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 36,
      child: Row(
        children: [
          SizedBox(
            width: 72,
            child: Text(
              label,
              style: TextStyle(color: fg, fontSize: 11.5),
            ),
          ),
          Expanded(
            child: GlassSlider(
              value: value.clamp(min, max),
              min: min,
              max: max,
              trackHeight: 4.5,
              thumbRadius: 9.5,
              onChanged: onChanged,
            ),
          ),
          SizedBox(
            width: 44,
            child: Text(
              valueLabel,
              textAlign: TextAlign.right,
              style: TextStyle(
                color: subFg,
                fontSize: 11,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SwitchItem extends StatelessWidget {
  const _SwitchItem({
    required this.label,
    required this.value,
    required this.fg,
    required this.onChanged,
  });

  final String label;
  final bool value;
  final Color fg;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: Text(
            label,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: fg, fontSize: 11.5),
          ),
        ),
        const SizedBox(width: 6),
        GlassSwitch(
          value: value,
          width: 42,
          height: 22,
          onChanged: onChanged,
        ),
      ],
    );
  }
}

class _MiniTextAction extends StatelessWidget {
  const _MiniTextAction({
    required this.label,
    required this.color,
    required this.onTap,
  });

  final String label;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
          child: Text(
            label,
            style: TextStyle(
              color: color,
              fontSize: 11.5,
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
      ),
    );
  }
}
