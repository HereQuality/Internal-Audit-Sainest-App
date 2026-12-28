import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:internal_audit_app/models/app_update_status.dart';
import 'package:internal_audit_app/widgets/floating_tab_bar.dart';

const _tabs = [
  FloatingTab(icon: Icons.home_outlined, selectedIcon: Icons.home, label: 'Dashboard'),
  FloatingTab(icon: Icons.assignment_outlined, selectedIcon: Icons.assignment, label: 'Audits'),
  FloatingTab(icon: Icons.fact_check_outlined, selectedIcon: Icons.fact_check, label: 'NC Monitoring'),
  FloatingTab(icon: Icons.assessment_outlined, selectedIcon: Icons.assessment, label: 'Reports'),
];

void main() {
  Future<List<int>> pumpBar(WidgetTester tester, {TargetPlatform platform = TargetPlatform.android, double width = 360, double text = 1}) async {
    tester.view.physicalSize = Size(width, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final picked = <int>[];
    var index = 0;
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(platform: platform),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(text)),
        child: child!,
      ),
      home: StatefulBuilder(
        builder: (context, setState) => Scaffold(
          extendBody: true,
          bottomNavigationBar: FloatingTabBar(
            tabs: _tabs,
            index: index,
            onSelect: (i) => setState(() {
              index = i;
              picked.add(i);
            }),
          ),
        ),
      ),
    ));
    return picked;
  }

  testWidgets('a tap picks the tab and its icon fills', (tester) async {
    final picked = await pumpBar(tester);
    expect(find.byIcon(Icons.home), findsOneWidget);
    await tester.tap(find.text('NC Monitoring'));
    await tester.pumpAndSettle();
    expect(picked, [2]);
    expect(find.byIcon(Icons.fact_check), findsOneWidget);
    expect(find.byIcon(Icons.home), findsNothing);
  });

  testWidgets('dragging along the bar picks the tab the finger lets go on', (tester) async {
    final picked = await pumpBar(tester);
    final from = tester.getCenter(find.text('Dashboard'));
    final to = tester.getCenter(find.text('Reports'));
    await tester.timedDragFrom(from, to - from, const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(picked, [3]);
  });

  testWidgets('frosted on iPhone, solid on Android', (tester) async {
    await pumpBar(tester, platform: TargetPlatform.iOS);
    expect(find.byType(BackdropFilter), findsOneWidget);
    await pumpBar(tester);
    await tester.pumpAndSettle();
    expect(find.byType(BackdropFilter), findsNothing);
  });

  testWidgets('four tabs fit a small phone with a very large system font', (tester) async {
    await pumpBar(tester, width: 320, text: 2);
    expect(tester.takeException(), isNull);
  });

  testWidgets('each tab is a button of its own for a screen reader', (tester) async {
    final handle = tester.ensureSemantics();
    final picked = await pumpBar(tester);
    expect(
      tester.getSemantics(find.bySemanticsLabel('Dashboard')),
      isSemantics(label: 'Dashboard', isButton: true, isSelected: true, hasTapAction: true),
    );
    tester.semantics.tap(find.semantics.byLabel('Audits'));
    await tester.pumpAndSettle();
    expect(picked, [1]);
    handle.dispose();
  });

  group('app update versions', () {
    const answer = {
      'isActive': true,
      'minVersion': '1.3.0',
      'latestVersion': '1.3.0',
      'platforms': {
        'android': {'minVersion': '1.3.2', 'latestVersion': '1.4.0'},
        'ios': {'minVersion': '1.3.0', 'latestVersion': ''},
      },
    };

    test('each platform reads its own, also from the socket message that holds both', () {
      final android = AppUpdateStatus.fromJson(answer, platform: 'android');
      final ios = AppUpdateStatus.fromJson(answer, platform: 'ios');
      expect([android.minVersion, android.latestVersion], ['1.3.2', '1.4.0']);
      expect([ios.minVersion, ios.latestVersion], ['1.3.0', '']);
    });

    test('a server that knows one pair for both still works', () {
      final old = Map<String, dynamic>.of(answer)..remove('platforms');
      expect(AppUpdateStatus.fromJson(old, platform: 'ios').minVersion, '1.3.0');
    });
  });
}
