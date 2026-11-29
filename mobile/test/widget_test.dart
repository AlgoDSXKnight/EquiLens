import 'package:flutter_test/flutter_test.dart';
import 'package:equilens_mobile/main.dart';
import 'package:provider/provider.dart';

void main() {
  testWidgets('EquiLens app starts', (WidgetTester tester) async {
    final state = EquiLensState(firebaseReady: false);

    await tester.pumpWidget(
      ChangeNotifierProvider<EquiLensState>.value(
        value: state,
        child: const EquiLensApp(),
      ),
    );

    await tester.pump();

    expect(find.byType(EquiLensApp), findsOneWidget);
  });
}
