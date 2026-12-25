import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/core/security/secret_store.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/browser/shells/desktop_shell.dart';

import 'fakes/fake_core_repository.dart';

void main() {
  testWidgets(
    'DesktopShell supports instant local filter, right-click pin to Quick Access, and Copy Stream Link',
    (tester) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      String? copiedText;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copiedText =
                (call.arguments as Map<dynamic, dynamic>)['text'] as String?;
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );

      final repo = FakeCoreRepository();
      final container = ProviderContainer(
        overrides: [
          coreRepositoryProvider.overrideWithValue(repo),
          secretStoreProvider.overrideWithValue(MemorySecretStore()),
        ],
      );
      addTearDown(container.dispose);
      container.read(activeServerIdProvider.notifier).select('srv-openlist');

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: AppTheme.light(),
            home: DesktopShell(onOpenEntry: (_) {}),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1. Instant local filter narrows directory entries without pressing Enter.
      expect(find.text('Movies'), findsOneWidget);
      expect(find.text('readme.txt'), findsOneWidget);
      await tester.enterText(find.byType(TextField).first, 'read');
      await tester.pumpAndSettle();
      expect(find.text('readme.txt'), findsOneWidget);
      expect(find.text('Movies'), findsNothing);

      // Clear local filter.
      await tester.tap(find.byIcon(Icons.close));
      await tester.pumpAndSettle();
      expect(find.text('Movies'), findsOneWidget);

      // 2. Right-click Movies folder -> Add to Favorites (also pins to Quick Access).
      final moviesPos = tester.getCenter(find.text('Movies'));
      await tester.tapAt(moviesPos, buttons: kSecondaryMouseButton);
      await tester.pumpAndSettle();
      expect(find.text('Add to Favorites'), findsOneWidget);
      await tester.tap(find.text('Add to Favorites'));
      await tester.pumpAndSettle();
      expect(find.text('Quick Access'), findsOneWidget);

      // 3. Right-click readme.txt -> Copy Stream Link.
      final filePos = tester.getCenter(find.text('readme.txt'));
      await tester.tapAt(filePos, buttons: kSecondaryMouseButton);
      await tester.pumpAndSettle();
      expect(find.text('Copy Stream Link'), findsOneWidget);
      await tester.tap(find.text('Copy Stream Link'));
      await tester.pumpAndSettle();
      expect(copiedText, contains('/readme.txt'));
    },
  );
}
