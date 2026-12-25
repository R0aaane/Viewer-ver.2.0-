import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';

enum UrlImportState { running, completed, failed, unknown }

/// One answer from the host about an import. [T] is the final result type.
class UrlImportStatus<T> {
  final UrlImportState state;
  final String label;
  final int total;
  final int completed;

  /// Whether [total] and [completed] count files. Between batches the host
  /// counts batches instead.
  final bool countsFiles;
  final int batch;
  final int batchCount;
  final String? error;
  final T? result;

  const UrlImportStatus({
    required this.state,
    this.label = '',
    this.total = 0,
    this.completed = 0,
    this.countsFiles = true,
    this.batch = 0,
    this.batchCount = 0,
    this.error,
    this.result,
  });

  double? get fraction =>
      countsFiles && total > 0 ? (completed / total).clamp(0.0, 1.0) : null;

  String get progressText {
    final position = batchCount > 1 ? '（$batch/$batchCount組目）' : '';
    if (fraction != null) return 'ファイル $total件中$completed件$position';
    if (position.isNotEmpty) return '取り込み中$position';
    return label.isEmpty ? '取り込み中' : label;
  }
}

sealed class UrlImportOutcome<T> {
  const UrlImportOutcome();
}

class UrlImportFinished<T> extends UrlImportOutcome<T> {
  final T result;
  const UrlImportFinished(this.result);
}

class UrlImportFailed<T> extends UrlImportOutcome<T> {
  final Object error;
  const UrlImportFailed(this.error);
}

/// The result could not be read. [hostForgotIt] means asking again is useless.
class UrlImportUnverified<T> extends UrlImportOutcome<T> {
  final bool hostForgotIt;
  const UrlImportUnverified({required this.hostForgotIt});
}

/// Follows one import on the host until its result is known.
///
/// Losing the import response is not a failure: the host keeps working, so the
/// status endpoint decides.
class UrlImportTracker<T> {
  final Future<UrlImportStatus<T>> Function() fetchStatus;

  /// Whether an error is the host's own answer, not a lost connection.
  final bool Function(Object error) isHostAnswer;
  final void Function(UrlImportStatus<T> status)? onProgress;
  final Duration interval;

  /// Consecutive answers without a record before giving up.
  final int missingLimit;

  /// Consecutive unanswered checks before giving up.
  final int unreachableLimit;
  final Duration maxDuration;

  bool _stopped = false;
  void Function()? _wake;

  UrlImportTracker({
    required this.fetchStatus,
    required this.isHostAnswer,
    this.onProgress,
    this.interval = const Duration(seconds: 2),
    this.missingLimit = 3,
    this.unreachableLimit = 150,
    this.maxDuration = const Duration(hours: 24),
  });

  void stop() {
    _stopped = true;
    _wake?.call();
  }

  Future<void> _pause() {
    final done = Completer<void>();
    final timer = Timer(interval, () {
      if (!done.isCompleted) done.complete();
    });
    _wake = () {
      timer.cancel();
      if (!done.isCompleted) done.complete();
    };
    return done.future;
  }

  /// Returns null when [stop] was called first. Without [submission], follows
  /// an import that was already sent.
  Future<UrlImportOutcome<T>?> run({Future<T>? submission}) async {
    UrlImportOutcome<T>? answer;
    Object? connectionError;
    var submitting = submission != null;
    unawaited(
      submission?.then<void>(
        (result) => answer = UrlImportFinished<T>(result),
        onError: (Object error) {
          if (isHostAnswer(error)) {
            answer = UrlImportFailed<T>(error);
          } else {
            connectionError = error;
          }
        },
      ).whenComplete(() {
        submitting = false;
        _wake?.call();
      }),
    );

    final elapsed = Stopwatch()..start();
    var seen = false;
    var missing = 0;
    var unreachable = 0;
    if (submission != null) await _pause();
    while (!_stopped && answer == null) {
      try {
        final status = await fetchStatus();
        if (_stopped || answer != null) break;
        unreachable = 0;
        switch (status.state) {
          case UrlImportState.running:
            seen = true;
            missing = 0;
            onProgress?.call(status);
          case UrlImportState.completed when status.result != null:
            return UrlImportFinished<T>(status.result as T);
          case UrlImportState.failed:
            return UrlImportFailed<T>(status.error ?? status.label);
          case UrlImportState.completed || UrlImportState.unknown:
            if (!submitting && ++missing >= missingLimit) {
              final error = connectionError;
              return !seen && error != null
                  ? UrlImportFailed<T>(error)
                  : UrlImportUnverified<T>(hostForgotIt: true);
            }
        }
      } catch (error) {
        if (_stopped || answer != null) break;
        if (!submitting &&
            (isHostAnswer(error) || ++unreachable >= unreachableLimit)) {
          return UrlImportUnverified<T>(hostForgotIt: false);
        }
      }
      if (elapsed.elapsed >= maxDuration) {
        return UrlImportUnverified<T>(hostForgotIt: false);
      }
      await _pause();
    }
    return _stopped ? null : answer;
  }
}

/// What the browser remembers so a reopened page can find its import again.
/// Holds no token, URL or file path; the host is stored only as a digest.
class PendingUrlImport {
  static const String storageKey = 'web.remoteViewer.pendingUrlImport.v1';

  final String requestId;
  final String host;
  final bool isHitomi;

  const PendingUrlImport._(this.requestId, this.host, this.isHitomi);

  factory PendingUrlImport.create(String baseUrl, {required bool isHitomi}) {
    final random = Random.secure();
    final id = List.generate(
      16,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    return PendingUrlImport._('web_$id', _digest(baseUrl), isHitomi);
  }

  static String _digest(String baseUrl) => sha256
      .convert(utf8.encode(baseUrl.trim().replaceFirst(RegExp(r'/+$'), '')))
      .toString();

  /// Returns null for unreadable records and records of another host.
  static PendingUrlImport? decode(String? raw, String baseUrl) {
    if (raw == null) return null;
    try {
      final json = jsonDecode(raw);
      if (json case {
        'requestId': final String requestId,
        'host': final String host,
        'isHitomi': final bool isHitomi,
      } when requestId.isNotEmpty && host == _digest(baseUrl)) {
        return PendingUrlImport._(requestId, host, isHitomi);
      }
    } on FormatException {
      return null;
    }
    return null;
  }

  String encode() => jsonEncode({
    'requestId': requestId,
    'host': host,
    'isHitomi': isHitomi,
  });
}
