import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:orbis/core/l10n/error_formatter.dart';
import 'package:orbis/core/l10n/l10n_provider.dart';
import 'package:orbis/core/providers/core_providers.dart';
import 'package:orbis/core/providers/server_provider.dart';
import 'package:orbis/features/preview/http_reader.dart';
import 'package:orbis/features/preview/player/media_player_controller.dart';
import 'package:orbis/features/preview/player/media_player_gestures.dart';
import 'package:orbis/features/preview/player/player_stage_overlays.dart';
import 'package:orbis/features/preview/player_backend.dart';
import 'package:orbis/features/preview/text_preview_page.dart';
import 'package:orbis/src/rust/error.dart';
import 'package:orbis/src/rust/models.dart';

import 'fakes/fake_core_repository.dart';

class _PassthroughHttpOverrides extends HttpOverrides {}

class _ThrowingTextPreviewClient implements TextPreviewHttpClient {
  const _ThrowingTextPreviewClient(this.error);

  final Exception error;

  @override
  Future<List<int>> getBytes(Uri uri, {required int maxBytes}) async {
    throw error;
  }
}

void main() {
  final en = l10nForLocale(const Locale('en'));
  final zh = l10nForLocale(const Locale('zh'));

  group('ProxyHttpException & error_formatter contract', () {
    test('ProxyHttpException.toString never includes loopback URI', () {
      const ex = ProxyHttpException(
        statusCode: 403,
        errorCode: 'permission_denied',
      );
      final text = ex.toString();
      expect(text, contains('403'));
      expect(text, contains('permission_denied'));
      expect(text, isNot(contains('127.0.0.1')));
      expect(text, isNot(contains('/stream/')));
    });

    test('maps ProxyHttpException statuses & error codes in EN and ZH', () {
      expect(
        formatCoreError(
          const ProxyHttpException(
            statusCode: 403,
            errorCode: 'permission_denied',
          ),
          en,
          isLocal: true,
        ),
        en.fileReadPermissionDenied,
      );
      expect(
        formatCoreError(
          const ProxyHttpException(
            statusCode: 403,
            errorCode: 'permission_denied',
          ),
          zh,
          isLocal: true,
        ),
        zh.fileReadPermissionDenied,
      );
      expect(
        formatCoreError(
          const ProxyHttpException(statusCode: 423, errorCode: 'file_locked'),
          en,
          isLocal: true,
        ),
        en.fileLockedOrInUse,
      );
      expect(
        formatCoreError(
          const ProxyHttpException(statusCode: 423, errorCode: 'file_locked'),
          zh,
          isLocal: true,
        ),
        zh.fileLockedOrInUse,
      );
      expect(
        formatCoreError(
          const ProxyHttpException(statusCode: 404, errorCode: 'not_found'),
          en,
        ),
        en.itemNotFoundItMay,
      );
      expect(
        formatCoreError(
          const ProxyHttpException(
            statusCode: 404,
            errorCode: 'session_expired',
          ),
          en,
        ),
        en.operationFailedPleaseRetry,
      );
      expect(
        formatCoreError(const ProxyHttpException(statusCode: 401), en),
        en.authenticationFailedOrSessionExpired,
      );
      expect(
        formatCoreError(const ProxyHttpException(statusCode: 413), en),
        en.uploadRejectedFileExceedsServer,
      );
      expect(
        formatCoreError(const ProxyHttpException(statusCode: 429), en),
        en.rateLimitedByServerHttp,
      );
      expect(
        formatCoreError(
          const ProxyHttpException(statusCode: 500),
          en,
          serverType: ServerType.webDav,
        ),
        en.webdavServerReturnedHttp500,
      );
    });

    test('CoreFfiError local 403 and FFI 423 file_locked copy', () {
      expect(
        formatCoreError(
          const CoreFfiError(
            code: CoreErrorCode.permissionDenied,
            message: 'access denied',
          ),
          en,
          isLocal: true,
        ),
        en.fileReadPermissionDenied,
      );
      expect(
        formatCoreError(
          const CoreFfiError(
            code: CoreErrorCode.permissionDenied,
            message: 'access denied',
          ),
          en,
          isLocal: false,
        ),
        en.permissionDeniedThisAccountDoes,
      );
      expect(
        formatCoreError(
          const CoreFfiError(
            code: CoreErrorCode.upstream,
            message: 'file_locked',
            status: 423,
          ),
          en,
          isLocal: true,
        ),
        en.fileLockedOrInUse,
      );
      expect(
        formatCoreError(
          const CoreFfiError(
            code: CoreErrorCode.upstream,
            message: 'file_locked',
            status: 423,
          ),
          zh,
        ),
        zh.fileLockedOrInUse,
      );
    });

    test('redacts NetworkImageLoadException, HttpException & PdfException', () {
      const secretUrl =
          'http://127.0.0.1:55718/stream/SECRET_TOKEN_999/sess_abc?decode_text=1';
      final imgErr = NetworkImageLoadException(
        statusCode: 403,
        uri: Uri.parse(secretUrl),
      );
      final formattedImg = formatCoreError(imgErr, en, isLocal: true);
      expect(formattedImg, en.fileReadPermissionDenied);
      expect(formattedImg, isNot(contains('127.0.0.1')));
      expect(formattedImg, isNot(contains('SECRET_TOKEN_999')));

      final httpErr = HttpException(
        'HTTP 404 while reading $secretUrl',
        uri: Uri.parse(secretUrl),
      );
      final formattedHttp = formatCoreError(httpErr, en);
      expect(formattedHttp, en.itemNotFoundItMay);
      expect(formattedHttp, isNot(contains('127.0.0.1')));
      expect(formattedHttp, isNot(contains('SECRET_TOKEN_999')));

      const pdf403 = 'PdfException: Failed to download PDF file: 403 Forbidden';
      expect(formatCoreError(pdf403, en), en.fileReadPermissionDenied);

      const pdf423 = 'PdfException: Failed to download PDF file: 423 Locked';
      expect(formatCoreError(pdf423, en), en.fileLockedOrInUse);

      const unknownWithUrl =
          'Unexpected failure reading $secretUrl, uri = $secretUrl';
      final sanitized = formatCoreError(unknownWithUrl, en);
      expect(sanitized, isNot(contains('127.0.0.1')));
      expect(sanitized, isNot(contains('55718')));
      expect(sanitized, isNot(contains('SECRET_TOKEN_999')));
      expect(sanitized, isNot(contains('sess_abc')));
    });

    test(
      'sanitizeLoopbackProxyUrls & formatRuntimePlayerError strip tokens',
      () {
        expect(
          sanitizeLoopbackProxyUrls(
            'Failed to open http://127.0.0.1:55718/stream/TOK_A/SESS_B',
          ),
          'Failed to open',
        );
        expect(
          sanitizeLoopbackProxyUrls(
            'Error on http://localhost:41234/stream/TOK_C/SESS_D, uri = http://[::1]:41234/stream/TOK_C/SESS_D',
          ),
          'Error on',
        );
        expect(
          formatRuntimePlayerError(
            'Media3 (ERROR_CODE_IO_BAD_HTTP_STATUS): Response code: 403',
            en,
            isLocal: true,
          ),
          en.fileReadPermissionDenied,
        );
        expect(
          formatRuntimePlayerError(
            'Media3 (ERROR_CODE_IO_BAD_HTTP_STATUS): Response code: 423',
            zh,
            isLocal: true,
          ),
          zh.fileLockedOrInUse,
        );
        final mpvSanitized = formatRuntimePlayerError(
          'Failed to open http://127.0.0.1:55718/stream/SECRET_MPV/sess_9',
          en,
        );
        expect(mpvSanitized, isNotNull);
        expect(mpvSanitized!, isNot(contains('127.0.0.1')));
        expect(mpvSanitized, isNot(contains('SECRET_MPV')));
      },
    );

    test('IoHttpReader parses X-Orbis-Error-Code and throws ProxyHttpException', () async {
      await HttpOverrides.runWithHttpOverrides(() async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        server.listen((req) async {
          if (req.uri.path.contains('locked')) {
            req.response.statusCode = 423;
            req.response.headers.set('x-orbis-error-code', 'file_locked');
          } else {
            req.response.statusCode = 403;
            req.response.headers.set('x-orbis-error-code', 'permission_denied');
          }
          await req.response.close();
        });

        final deniedUri = Uri.parse(
          'http://127.0.0.1:${server.port}/stream/SECRET_HDR/denied?decode_text=1',
        );
        await expectLater(
          () => IoHttpReader.read(deniedUri, maxBytes: 1024),
          throwsA(
            isA<ProxyHttpException>()
                .having((e) => e.statusCode, 'statusCode', 403)
                .having((e) => e.errorCode, 'errorCode', 'permission_denied')
                .having(
                  (e) => e.toString(),
                  'toString',
                  isNot(contains('SECRET_HDR')),
                ),
          ),
        );

        final lockedUri = Uri.parse(
          'http://127.0.0.1:${server.port}/stream/SECRET_HDR/locked?decode_text=1',
        );
        await expectLater(
          () => IoHttpReader.read(lockedUri, maxBytes: 1024),
          throwsA(
            isA<ProxyHttpException>()
                .having((e) => e.statusCode, 'statusCode', 423)
                .having((e) => e.errorCode, 'errorCode', 'file_locked'),
          ),
        );
      }, _PassthroughHttpOverrides());
    });
  });

  group('Previewer UI redaction widget tests', () {
    testWidgets(
      'TextPreviewPage renders localized 403 & 423 errors without leaking proxy URL',
      (tester) async {
        final prevClient = HttpClientFactory.instance();
        addTearDown(() => HttpClientFactory.override(prevClient));
        HttpClientFactory.override(
          const _ThrowingTextPreviewClient(
            ProxyHttpException(statusCode: 423, errorCode: 'file_locked'),
          ),
        );

        final repo = FakeCoreRepository();
        final container = ProviderContainer(
          overrides: [coreRepositoryProvider.overrideWithValue(repo)],
        );
        addTearDown(repo.dispose);
        addTearDown(container.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: const MaterialApp(
              home: TextPreviewPage(
                serverId: kLocalServerId,
                remotePath: '/C:/DumpStack.log',
                displayName: 'DumpStack.log',
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text(en.fileLockedOrInUse), findsOneWidget);
        expect(find.textContaining('127.0.0.1'), findsNothing);
        expect(find.textContaining('HTTP 404'), findsNothing);
      },
    );

    testWidgets(
      'PlayerErrorStage redacts loopback proxy token URLs from runtime backend errors',
      (tester) async {
        final repo = FakeCoreRepository();
        final container = ProviderContainer(
          overrides: [coreRepositoryProvider.overrideWithValue(repo)],
        );
        addTearDown(repo.dispose);
        addTearDown(container.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              home: Consumer(
                builder: (context, ref, _) {
                  final controller = MediaPlayerController(
                    ref: ref,
                    isMounted: () => true,
                    remotePath: '/C:/secret.mkv',
                    displayName: 'secret.mkv',
                    serverId: kLocalServerId,
                  )..serverId = kLocalServerId;
                  addTearDown(controller.dispose);
                  final gestures = MediaPlayerGestureController(
                    controller: controller,
                    ref: ref,
                  );
                  return Scaffold(
                    body: PlayerErrorStage(
                      controller: controller,
                      gestures: gestures,
                      stageStatus: const PlayerStageSnapshot(
                        isError: true,
                        errorCategory: PlaybackErrorCategory.networkOrIo,
                        errorMessage: 'Failed to open http://127.0.0.1:55718/stream/SECRET_TOKEN_XYZ/session_42',
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.textContaining('127.0.0.1'), findsNothing);
        expect(find.textContaining('SECRET_TOKEN_XYZ'), findsNothing);
        expect(find.textContaining('session_42'), findsNothing);
        expect(find.text('Failed to open'), findsOneWidget);
      },
    );
  });
}
