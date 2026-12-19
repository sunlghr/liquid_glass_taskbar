import 'dart:async';

import 'package:flutter/services.dart';

class DynamicColorPlugin {
  static const channel = OptionalMethodChannel(
    'io.material.plugins/dynamic_color',
  );

  static Future<Color?> getAccentColor() async => null;
}
