import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_viewer/web/web_url_import_tracker.dart';

const _running = UrlImportStatus<int>(
  state: UrlImportState.running,
  total: 12,
  completed: 5,
);
const _unknown = UrlImportStatus<int>(state: UrlImportState.unknown);
const _done = UrlImportStatus<int>(state: UrlImportState.completed, result: 7);

class _Rejected implements Exception {}

void main() {
  late List<Object> replies;
  late int checks;
  late List<String> shown;

  UrlImportTracker<int> tracker() => UrlImportTracker<int>(
    fetchStatus: () async {
      final reply = replies[checks < replies.length ? checks : replies.length - 1];
      checks++;
      if (reply is UrlImportStatus<int>) return reply;
      throw reply;
    },
    isHostAnswer: (error) => error is _Rejected,
    onProgress: (status) => shown.add(status.progressText),
    interval: const Duration(milliseconds: 1),
    unreachableLimit: 5,
  );

  setUp(() {
    replies = [_running];
    checks = 0;
    shown = [];
  });

  test('a lost response is not a failure while the host keeps working', () async {
    replies = [_running, _running, TimeoutException('x'), _running, _done];
    final outcome = await tracker().run(
      submission: Future.error(TimeoutException('10 minutes')),
    );
    expect((outcome as UrlImportFinished<int>).result, 7);
    expect(shown.first, 'ファイル 12件中5件');
  });

  test('the import response ends polling', () async {
    final submission = Completer<int>();
    final run = tracker().run(submission: submission.future);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    submission.complete(3);
    expect((await run as UrlImportFinished<int>).result, 3);
    final before = checks;
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(checks, before);
  });

  test('a rejection by the host is a failure without further checks', () async {
    final outcome = await tracker().run(submission: Future.error(_Rejected()));
    expect((outcome as UrlImportFailed<int>).error, isA<_Rejected>());
    expect(checks, 0);
  });

  test('a request that never reached the host reports the original error', () async {
    replies = [_unknown];
    final error = TimeoutException('offline');
    final outcome = await tracker().run(submission: Future.error(error));
    expect((outcome as UrlImportFailed<int>).error, same(error));
  });

  test('a host that restarted or stays away ends the wait', () async {
    replies = [_running, _unknown];
    final restarted = await tracker().run();
    expect((restarted as UrlImportUnverified<int>).hostForgotIt, isTrue);
    expect(checks, 4);

    checks = 0;
    replies = [TimeoutException('offline')];
    final offline = await tracker().run();
    expect((offline as UrlImportUnverified<int>).hostForgotIt, isFalse);
    expect(checks, 5);
  });

  test('a failure recorded by the host is shown after reopening', () async {
    replies = [
      const UrlImportStatus<int>(state: UrlImportState.failed, error: '理由'),
    ];
    expect((await tracker().run() as UrlImportFailed<int>).error, '理由');
  });

  test('stopping ends the wait at once, even with the request open', () async {
    final watched = tracker();
    final run = watched.run(submission: Completer<int>().future);
    await Future<void>.delayed(const Duration(milliseconds: 10));
    watched.stop();
    expect(await run, isNull);
    final before = checks;
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(checks, before);
  });

  test('counts are shown only when they are known and count files', () {
    expect(_unknown.progressText, '取り込み中');
    expect(
      const UrlImportStatus<int>(
        state: UrlImportState.running,
        label: 'ホスト応答待ち',
      ).progressText,
      'ホスト応答待ち',
    );
    const batch = UrlImportStatus<int>(
      state: UrlImportState.running,
      label: 'URL batch 2/3',
      total: 3,
      completed: 1,
      countsFiles: false,
      batch: 2,
      batchCount: 3,
    );
    expect(batch.progressText, '取り込み中（2/3組目）');
    expect(batch.fraction, isNull);
  });

  test('the saved record holds no address and is only used for its host', () {
    final record = PendingUrlImport.create('https://host.example/', isHitomi: true);
    final raw = record.encode();
    expect(raw, isNot(contains('host.example')));
    final restored = PendingUrlImport.decode(raw, 'https://host.example')!;
    expect((restored.requestId, restored.isHitomi), (record.requestId, true));
    expect(PendingUrlImport.decode(raw, 'https://other.example'), isNull);
    expect(PendingUrlImport.decode('{broken', 'https://host.example'), isNull);
    expect(PendingUrlImport.decode(null, 'https://host.example'), isNull);
  });
}
