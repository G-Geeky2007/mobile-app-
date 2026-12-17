import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:price_pulse/main.dart';
import 'package:price_pulse/services/api_service.dart';

void main() {
  testWidgets('Guest login navigates to dashboard and opens detail chart',
      (WidgetTester tester) async {
    final mockClient = MockClient((_) async {
      return http.Response('{"detail": "offline"}', 503);
    });

    await tester.pumpWidget(
      PricePulseApp(
        apiService: ApiService(baseUrl: BASE_URL, client: mockClient),
      ),
    );

    expect(find.text('PricePulse AI'), findsOneWidget);
    expect(find.text('Continue as Guest'), findsOneWidget);

    await tester.tap(find.text('Continue as Guest'));
    await tester.pumpAndSettle();

    expect(find.text('PricePulse'), findsOneWidget);
    expect(find.text('Track Product'), findsOneWidget);
    expect(
      find.textContaining('Sony WH-1000XM5'),
      findsOneWidget,
    );

    await tester.tap(find.textContaining('Sony WH-1000XM5'));
    await tester.pumpAndSettle();

    expect(find.text('10-Day Price History'), findsOneWidget);
    expect(find.text('Get AI Deal Verdict'), findsOneWidget);
  });
}
