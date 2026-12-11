import 'package:fieldproof_core/fieldproof_core.dart';
import 'package:sqlite3/sqlite3.dart';

/// [PhotoQueueStore] in a SQLite file in the app's support directory, next
/// to the event queue. Every change is one autocommit statement, so a photo
/// queued before the app is killed is still queued when it starts again.
final class SqlitePhotoQueueStore implements PhotoQueueStore {
  SqlitePhotoQueueStore._(this._db) {
    _migrate();
  }

  factory SqlitePhotoQueueStore.open(String path) =>
      SqlitePhotoQueueStore._(sqlite3.open(path));

  /// A queue that lives only as long as the process (tests).
  factory SqlitePhotoQueueStore.inMemory() =>
      SqlitePhotoQueueStore._(sqlite3.openInMemory());

  final Database _db;

  static const schemaVersion = 1;

  void _migrate() {
    _db.execute('PRAGMA journal_mode = WAL');
    _db.execute('PRAGMA synchronous = FULL');
    final version = _db.select('PRAGMA user_version').first.columnAt(0) as int;
    if (version > schemaVersion) {
      throw StateError(
        'The photo queue was written by a newer app version ($version).',
      );
    }
    if (version < 1) {
      _db.execute('''
        CREATE TABLE IF NOT EXISTS pending_photos (
          seq             INTEGER PRIMARY KEY AUTOINCREMENT,
          photo_id        TEXT NOT NULL UNIQUE,
          org_id          TEXT NOT NULL,
          inspection_id   TEXT NOT NULL,
          question_id     TEXT NOT NULL,
          uploader_uid    TEXT NOT NULL,
          local_path      TEXT NOT NULL,
          bytes           INTEGER NOT NULL CHECK (bytes > 0),
          state           TEXT NOT NULL DEFAULT 'waiting'
                          CHECK (state IN ('waiting', 'refused')),
          attempts        INTEGER NOT NULL DEFAULT 0 CHECK (attempts >= 0),
          queued_at       TEXT NOT NULL,
          last_attempt_at TEXT,
          next_attempt_at TEXT,
          error           TEXT
        ) STRICT;
        PRAGMA user_version = 1;
      ''');
    }
  }

  static String _time(DateTime t) => t.toUtc().toIso8601String();
  static DateTime? _parse(Object? value) =>
      value == null ? null : DateTime.parse(value as String);

  PendingPhoto _read(Row row) => PendingPhoto(
    photoId: row['photo_id'] as String,
    orgId: row['org_id'] as String,
    inspectionId: row['inspection_id'] as String,
    questionId: row['question_id'] as String,
    uploaderUid: row['uploader_uid'] as String,
    localPath: row['local_path'] as String,
    bytes: row['bytes'] as int,
    state: PendingPhotoState.values.byName(row['state'] as String),
    attempts: row['attempts'] as int,
    queuedAt: DateTime.parse(row['queued_at'] as String),
    lastAttemptAt: _parse(row['last_attempt_at']),
    nextAttemptAt: _parse(row['next_attempt_at']),
    error: row['error'] as String?,
  );

  @override
  List<PendingPhoto> all() => [
    for (final row in _db.select('SELECT * FROM pending_photos ORDER BY seq'))
      _read(row),
  ];

  @override
  PendingPhoto enqueue(PendingPhoto photo) {
    _db.execute(
      'INSERT OR IGNORE INTO pending_photos (photo_id, org_id, inspection_id, '
      'question_id, uploader_uid, local_path, bytes, queued_at) '
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?)',
      [
        photo.photoId,
        photo.orgId,
        photo.inspectionId,
        photo.questionId,
        photo.uploaderUid,
        photo.localPath,
        photo.bytes,
        _time(photo.queuedAt),
      ],
    );
    return _read(
      _db.select('SELECT * FROM pending_photos WHERE photo_id = ?', [
        photo.photoId,
      ]).first,
    );
  }

  @override
  void markAttempt(String photoId, DateTime now) => _db.execute(
    'UPDATE pending_photos SET attempts = attempts + 1, last_attempt_at = ? '
    "WHERE photo_id = ? AND state = 'waiting'",
    [_time(now), photoId],
  );

  @override
  void markFailed(String photoId, String error, DateTime nextAttemptAt) =>
      _db.execute(
        'UPDATE pending_photos SET error = ?, next_attempt_at = ? '
        "WHERE photo_id = ? AND state = 'waiting'",
        [error, _time(nextAttemptAt), photoId],
      );

  @override
  void markRefused(String photoId, String code) => _db.execute(
    "UPDATE pending_photos SET state = 'refused', error = ?, "
    'next_attempt_at = NULL WHERE photo_id = ?',
    [code, photoId],
  );

  @override
  void markWaiting(String photoId) => _db.execute(
    "UPDATE pending_photos SET state = 'waiting', next_attempt_at = NULL "
    'WHERE photo_id = ?',
    [photoId],
  );

  @override
  void remove(String photoId) =>
      _db.execute('DELETE FROM pending_photos WHERE photo_id = ?', [photoId]);

  void close() => _db.close();
}
