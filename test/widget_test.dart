import 'package:flutter_test/flutter_test.dart';
import 'package:tracker_voice/main.dart';

void main() {
  testWidgets('App launches', (WidgetTester tester) async {
    await tester.pumpWidget(const TrackerVoiceApp());
    expect(find.text('Tracker Voice'), findsWidgets);
  });
}
