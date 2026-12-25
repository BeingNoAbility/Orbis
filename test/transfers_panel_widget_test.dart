import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/transfer_provider.dart';
import 'package:orbis/core/theme/app_theme.dart';
import 'package:orbis/features/transfers/transfers_panel.dart';
import 'package:orbis/src/rust/models.dart';

import 'fakes/fake_core_repository.dart';

import 'package:orbis/core/security/secret_store.dart';

TransferTask _task({
  required String id,
  required String name,
  int total = 4096,
  int transferred = 1024,
  TransferStatus status = TransferStatus.running,
  String? error,
}) {
  return TransferTask(
    id: id,
    serverId: 'srv-openlist',
    direction: TransferDirection.download,
    remotePath: '/Movies/$name',
    localPath: '/tmp/orbis/$name',
    fileName: name,
    totalBytes: total,
    transferredBytes: transferred,
    status: status,
    errorMessage: error,
    etag: null,
    createdAt: 1714650000000,
    updatedAt: 1714650000000,
  );
}

void main() {
  late FakeCoreRepository repository;

  setUp(() {
    repository = FakeCoreRepository();
  });

  tearDown(() async {
    await repository.dispose();
  });

  Future<ProviderContainer> pumpPanel(
    WidgetTester tester, {
    required List<TransferTask> seed,
  }) async {
    final container = ProviderContainer(
      overrides: [
        coreRepositoryProvider.overrideWithValue(repository),
        secretStoreProvider.overrideWithValue(MemorySecretStore()),
        transferProgressStreamProvider.overrideWith(
          (ref) => const Stream<TransferProgressEvent>.empty(),
        ),
      ],
    );
    addTearDown(container.dispose);
    // Pre-populate the queue through the fake, then let the notifier read it.
    for (final task in seed) {
      await repository.enqueueDownload(
        serverId: task.serverId,
        remotePath: task.remotePath,
        localPath: task.localPath,
      );
    }
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const Scaffold(
            body: SizedBox(height: 600, child: TransfersPanel()),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return container;
  }

  testWidgets('renders queued tasks with progress and status badges', (
    tester,
  ) async {
    await pumpPanel(
      tester,
      seed: [_task(id: 't1', name: 'demo.mkv')],
    );

    expect(find.text('Transfers'), findsOneWidget);
    expect(find.text('demo.mkv'), findsOneWidget);
    expect(find.text('Pending'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(find.text('0%'), findsOneWidget);
    expect(find.byTooltip('Cancel'), findsOneWidget);
  });

  testWidgets('an empty queue shows the placeholder', (tester) async {
    await pumpPanel(tester, seed: const <TransferTask>[]);
    expect(find.text('No transfers yet'), findsOneWidget);
  });

  testWidgets(
    'tapping cancel invokes the repository and marks the row cancelled',
    (tester) async {
      final container = await pumpPanel(
        tester,
        seed: [_task(id: 't1', name: 'demo.mkv')],
      );

      expect(
        container.read(transferListProvider).value!.single.status,
        TransferStatus.pending,
      );

      await tester.tap(find.byTooltip('Cancel'));
      await tester.pumpAndSettle();

      final tasks = container.read(transferListProvider).value!;
      expect(tasks.single.status, TransferStatus.cancelled);
      expect(find.text('Cancelled'), findsOneWidget);
      // Cancelled rows no longer offer a cancel button.
      expect(find.byTooltip('Cancel'), findsNothing);
    },
  );

  testWidgets('progress events merge into the queue in real time', (
    tester,
  ) async {
    final controller = StreamController<TransferProgressEvent>.broadcast();
    addTearDown(controller.close);

    final container = ProviderContainer(
      overrides: [
        coreRepositoryProvider.overrideWithValue(repository),
        secretStoreProvider.overrideWithValue(MemorySecretStore()),
        transferProgressStreamProvider.overrideWith((ref) => controller.stream),
      ],
    );
    addTearDown(container.dispose);
    await repository.enqueueDownload(
      serverId: 'srv-openlist',
      remotePath: '/Movies/demo.mkv',
      localPath: '/tmp/orbis/demo.mkv',
    );

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const Scaffold(
            body: SizedBox(height: 600, child: TransfersPanel()),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Pending'), findsOneWidget);

    controller.add(
      const TransferProgressEvent(
        taskId: 'task-1',
        transferredBytes: 2048,
        totalBytes: 4096,
        speedBytesPerSec: 1024,
        status: TransferStatus.running,
        errorMessage: null,
      ),
    );
    await tester.pumpAndSettle();

    final task = container.read(transferListProvider).value!.single;
    expect(task.transferredBytes, 2048);
    expect(task.status, TransferStatus.running);
    expect(find.text('Running'), findsOneWidget);
    expect(find.text('50%'), findsOneWidget);
  });

  testWidgets('a failed task surfaces its error message', (tester) async {
    // No stream override here: the fake's own broadcast stream is the source,
    // so `repository.emitProgress` reaches the queue exactly like the Rust engine.
    final container = ProviderContainer(
      overrides: [
        coreRepositoryProvider.overrideWithValue(repository),
        secretStoreProvider.overrideWithValue(MemorySecretStore()),
      ],
    );
    addTearDown(container.dispose);
    await repository.enqueueDownload(
      serverId: 'srv-openlist',
      remotePath: '/Movies/broken.mkv',
      localPath: '/tmp/orbis/broken.mkv',
    );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const Scaffold(
            body: SizedBox(height: 600, child: TransfersPanel()),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    repository.emitProgress(
      const TransferProgressEvent(
        taskId: 'task-1',
        transferredBytes: 0,
        totalBytes: 4096,
        speedBytesPerSec: 0,
        status: TransferStatus.failed,
        errorMessage: '[ERROR] network error: connection reset',
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Failed'), findsOneWidget);
    expect(find.textContaining('connection reset'), findsOneWidget);
  });

  test('status labels and colours are exhaustive', () {
    final scheme = AppTheme.light().colorScheme;
    for (final status in TransferStatus.values) {
      expect(transferStatusLabel(status), isNotEmpty);
      expect(transferStatusColor(status, scheme), isA<Color>());
    }
  });
}
