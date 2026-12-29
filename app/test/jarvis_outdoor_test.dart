import 'package:flutter_test/flutter_test.dart';
import '../tool/jarvis_scenarios.dart';

void main() {
  final suite = OutdoorSuite();
  for (final scenario in suite.cases.entries) {
    test(scenario.key, scenario.value);
  }
  tearDownAll(() => print(suite.metrics));
}
