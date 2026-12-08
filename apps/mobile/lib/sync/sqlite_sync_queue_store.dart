import 'dart:convert';
import 'dart:math';

import 'package:fieldproof_core/fieldproof_core.dart';
import 'package:sqlite3/sqlite3.dart';

/// [SyncQueueStore] in a SQLite file in the app's support directory.
///
/// Every change is one statement in autocommit mode, so a write queued
/// before the app is killed is on disk when it starts again. Rows that can
/// no longer be read (a damaged row, a queue from an incompatible version)
/// are left out of [all] and kept for support, never sent.
final class SqliteSyncQueueStore implements SyncQueueStore {
  SqliteSyncQueueStore._(this._db) {
    _migrate();
    installId = _loadOrCreateInstallId();
  }

  /// Opens (or creates) the queue at [path].
  factory SqliteSyncQueueStore.open(String path) =>
      SqliteSyncQueueStore._(sqlite3.open(path));

  /// A queue that lives only as long as the process (tests).
  factory SqliteSyncQueueStore.inMemory() =>
      SqliteSyncQueueStore._(sqlite3.openInMemory());

  final Database _db;

  /// Schema version in `PRAGMA user_version`.
  static const schemaVersion = 1;

  @override
  late final String installId;

  void _migrate() {
    _db.execute('PRAGMA journal_mode = WAL');
    _db.execute('PRAGMA synchronous = FULL');
    final version = _db.select('PRAGMA user_version').first.columnAt(0) as int;
    if (version > schemaVersion) {
      throw StateError(
        'The sync queue was written by a newer app version ($version).',
      );
    }
    if (version < 1) {
      _db.execute('''
        CREATE TABLE IF NOT EXISTS meta (
          key   TEXT PRIMARY KEY NOT NULL,
          value TEXT NOT NULL
        ) STRICT;
        CREATE TABLE IF NOT EXISTS pending_writes (
          seq             INTEGER PRIMARY KEY AUTOINCREMENT,
          event_id        TEXT NOT NULL UNIQUE,
          org_id          TEXT NOT NULL,
          inspection_id   TEXT NOT NULL,
          draft_json      TEXT NOT NULL,
          state           TEXT NOT NULL DEFAULT 'waiting'
                          CHECK (state IN ('waiting', 'refused')),
          attempts        INTEGER NOT NULL DEFAULT 0 CHECK (attempts >= 0),
          queued_at       TEXT NOT NULL,
          last_attempt_at TEXT,
          error           TEXT
        ) STRICT;
        PRAGMA user_version = 1;
      ''');
    }
  }

  String _loadOrCreateInstallId() {
    final rows = _db.select("SELECT value FROM meta WHERE key = 'install_id'");
    if (rows.isNotEmpty) return rows.first['value'] as String;
    const alphabet = '0123456789abcdefghjkmnpqrstvwxyz';
    final random = Random.secure();
    final id =
        'inst-${List.generate(20, (_) => alphabet[random.nextInt(32)]).join()}';
    // INSERT OR IGNORE + re-read: two openers racing agree on one ID.
    _db.execute(
      "INSERT OR IGNORE INTO meta (key, value) VALUES ('install_id', ?)",
      [id],
    );
    return _db
            .select("SELECT value FROM meta WHERE key = 'install_id'")
            .first['value']
        as String;
  }

  static String _time(DateTime t) => t.toUtc().toIso8601String();

  PendingWrite? _read(Row row) {
    try {
      final draft = InspectionEventDraft.fromJson(
        (jsonDecode(row['draft_json'] as String) as Map)
            .cast<String, Object?>(),
      );
      if (draft.id != row['event_id']) return null;
      final lastAttempt = row['last_attempt_at'] as String?;
      return PendingWrite(
        seq: row['seq'] as int,
        orgId: row['org_id'] as String,
        inspectionId: row['inspection_id'] as String,
        draft: draft,
        state: PendingState.values.byName(row['state'] as String),
        attempts: row['attempts'] as int,
        queuedAt: DateTime.parse(row['queued_at'] as String),
        lastAttemptAt: lastAttempt == null ? null : DateTime.parse(lastAttempt),
        error: row['error'] as String?,
      );
    } on FormatException {
      return null;
    }
  }

  @override
  List<PendingWrite> all() => [
    for (final row in _db.select('SELECT * FROM pending_writes ORDER BY seq'))
      ?_read(row),
  ];

  /// Rows that could not be read back (see the class comment).
  int get unreadableCount {
    final total =
        _db.select('SELECT COUNT(*) AS n FROM pending_writes').first['n']
            as int;
    return total - all().length;
  }

  @override
  PendingWrite enqueue(
    String orgId,
    String inspectionId,
    InspectionEventDraft draft,
    DateTime now,
  ) {
    _db.execute(
      'INSERT OR IGNORE INTO pending_writes '
      '(event_id, org_id, inspection_id, draft_json, queued_at) '
      'VALUES (?, ?, ?, ?, ?)',
      [draft.id, orgId, inspectionId, jsonEncode(draft.toJson()), _time(now)],
    );
    final row = _db.select('SELECT * FROM pending_writes WHERE event_id = ?', [
      draft.id,
    ]).first;
    return _read(row)!;
  }

  @override
  void markAttempt(int seq, DateTime now) => _db.execute(
    'UPDATE pending_writes SET attempts = attempts + 1, last_attempt_at = ? '
    "WHERE seq = ? AND state = 'waiting'",
    [_time(now), seq],
  );

  @override
  void markFailed(int seq, String error) => _db.execute(
    "UPDATE pending_writes SET error = ? WHERE seq = ? AND state = 'waiting'",
    [error, seq],
  );

  @override
  void markConfirmed(int seq, DateTime now) {
    _db.execute('BEGIN IMMEDIATE');
    try {
      _db.execute('DELETE FROM pending_writes WHERE seq = ?', [seq]);
      _db.execute(
        'INSERT INTO meta (key, value) VALUES (?, ?) '
        'ON CONFLICT (key) DO UPDATE SET value = excluded.value',
        ['last_confirmed_at', _time(now)],
      );
      _db.execute('COMMIT');
    } on Object {
      _db.execute('ROLLBACK');
      rethrow;
    }
  }

  @override
  void markRefused(int seq, String code, DateTime now) => _db.execute(
    "UPDATE pending_writes SET state = 'refused', error = ?, "
    'last_attempt_at = ? WHERE seq = ?',
    [code, _time(now), seq],
  );

  @override
  void dismiss(int seq) => _db.execute(
    "DELETE FROM pending_writes WHERE seq = ? AND state = 'refused'",
    [seq],
  );

  @override
  DateTime? get lastConfirmedAt {
    final rows = _db.select(
      "SELECT value FROM meta WHERE key = 'last_confirmed_at'",
    );
    return rows.isEmpty ? null : DateTime.parse(rows.first['value'] as String);
  }

  /// Closes the database (tests; the app keeps it open).
  void close() => _db.close();
}
