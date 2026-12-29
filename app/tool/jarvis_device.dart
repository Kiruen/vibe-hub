import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vibe_hub/main.dart' as app;
import 'jarvis_scenarios.dart';

Future<void> main() async {
  app.main();
  await WidgetsBinding.instance.endOfFrame;
  final prefs = await SharedPreferences.getInstance();
  const key = 'jarvis.bench.${String.fromEnvironment("BENCH_RUN", defaultValue: "local")}';
  if (prefs.containsKey(key)) return;
  final suite = OutdoorSuite();
  var failures = 0;
  for (final entry in suite.cases.entries) {
    try {
      await entry.value();
    } catch (error) {
      failures++;
      debugPrint('JARVIS_BENCH failure ${entry.key}: $error');
    }
  }
  final report = 'JARVIS_BENCH failures=$failures ${suite.metrics}';
  debugPrint(report);
  await prefs.setString(key, report);
}
