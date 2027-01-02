// Per-account conversation cache for the lightweight mobile shell: an in-memory
// LRU over a small SQLite file in the app support directory. Titles, cloud
// chats (raw server JSON), the pending turn, Bot threads, scroll positions and
// drafts survive restarts per account; signing out or switching account clears
// the previous account's rows.
//
// The memory LRU is bounded by bytes as well as entries. Large JSON payloads
// are encoded and written from a background isolate so a long history saves
// without blocking the UI isolate.

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sqlite3/sqlite3.dart';

import 'pengbao_service.dart'
    show CloudChat, CloudJson, CloudTitle, CloudTurn, pengbaoJsonBytesEstimate, pengbaoUtf8Length;

const _createCacheTable = '''
  CREATE TABLE IF NOT EXISTS cache (
    account TEXT NOT NULL,
    kind TEXT NOT NULL,
    key TEXT NOT NULL,
    value TEXT NOT NULL,
    updated_at INTEGER NOT NULL,
    PRIMARY KEY (account, kind, key)
  )
''';

void _initCacheDb(String root, String path) {
  Directory(root).createSync(recursive: true);
  final db = sqlite3.open(path);
  try {
    db.execute('PRAGMA journal_mode = WAL');
    db.execute('PRAGMA synchronous = NORMAL');
    db.execute('PRAGMA busy_timeout = 2000');
    db.execute(_createCacheTable);
  } finally {
    db.close();
  }
}

void _persistCacheJson(String path, String account, String kind, String key, Object value, int updatedAt) {
  final encoded = jsonEncode(value);
  final db = sqlite3.open(path);
  try {
    db.execute('PRAGMA busy_timeout = 2000');
    db.execute(
      'INSERT OR REPLACE INTO cache (account, kind, key, value, updated_at) VALUES (?, ?, ?, ?, ?)',
      [account, kind, key, encoded, updatedAt],
    );
  } finally {
    db.close();
  }
}

class _LargeCacheWrite {
  const _LargeCacheWrite(this.account, this.kind, this.key, this.memKey, this.value, this.updatedAt);

  final String account;
  final String kind;
  final String key;
  final String memKey;
  final Object value;
  final int updatedAt;
}

class PengbaoChatCache {
  PengbaoChatCache._(this._db, this._dbPath, this.maxEntries, this.maxBytes);

  static const defaultMaxEntries = 400;
  static const defaultMaxBytes = 32 * 1024 * 1024;

  /// Payloads at or above this estimate are encoded and written off the UI
  /// isolate. Small rows (drafts, scroll offsets, titles) stay synchronous.
  static const largeWriteThreshold = 24 * 1024;
  static const _largeWriteDebounce = Duration(milliseconds: 60);

  static PengbaoChatCache? _instance;
  static Future<PengbaoChatCache>? _opening;
  static PengbaoChatCache? get instance => _instance;

  @visibleForTesting
  int get memoryEntries => _lru.length;

  @visibleForTesting
  int get memoryBytes => _memBytes;

  final Database? _db;
  final String? _dbPath;
  final int maxEntries;
  final int maxBytes;
  final LinkedHashMap<String, Object> _lru = LinkedHashMap<String, Object>();
  final Map<String, int> _sizes = {};
  int _memBytes = 0;
  final Map<String, ({Object source, CloudChat chat})> _chatMemo = {};

  final Map<String, _LargeCacheWrite> _pendingLarge = {};
  final Map<String, int> _inflightLarge = {};
  Timer? _largeTimer;
  Future<void> _background = Future<void>.value();
  int _backgroundPending = 0;

  /// Opens the cache once. [directory] replaces the default support folder
  /// (tests); if the folder or SQLite is unavailable the cache still works in
  /// memory for this run.
  static Future<PengbaoChatCache> open({
    String? directory,
    int maxEntries = defaultMaxEntries,
    int maxBytes = defaultMaxBytes,
  }) {
    final existing = _instance;
    if (existing != null) return Future.value(existing);
    return _opening ??= _open(directory: directory, maxEntries: maxEntries, maxBytes: maxBytes);
  }

  static Future<PengbaoChatCache> _open({
    String? directory,
    int maxEntries = defaultMaxEntries,
    int maxBytes = defaultMaxBytes,
  }) async {
    Database? db;
    String? dbPath;
    try {
      final String root;
      if (directory != null) {
        root = directory;
      } else {
        // Tests without a path_provider host must not hang the login splash.
        final support = await getApplicationSupportDirectory().timeout(const Duration(milliseconds: 400));
        root = '${support.path}/pengbao';
      }
      final path = '$root/chat_cache.sqlite3';
      if (directory != null) {
        _initCacheDb(root, path);
      } else {
        final initRoot = root;
        await Isolate.run(() => _initCacheDb(initRoot, path));
      }
      db = sqlite3.open(path);
      db.execute('PRAGMA busy_timeout = 2000');
      db.execute('PRAGMA synchronous = NORMAL');
      dbPath = path;
    } on Object {
      db?.close();
      db = null;
      dbPath = null;
    }
    final cache = _instance = PengbaoChatCache._(db, dbPath, maxEntries, maxBytes);
    _opening = null;
    return cache;
  }

  @visibleForTesting
  static Future<PengbaoChatCache> openForTest({
    String? directory,
    int maxEntries = defaultMaxEntries,
    int maxBytes = defaultMaxBytes,
  }) {
    closeInstance();
    return open(directory: directory, maxEntries: maxEntries, maxBytes: maxBytes);
  }

  @visibleForTesting
  static void closeInstance() {
    final instance = _instance;
    if (instance != null) {
      instance._largeTimer?.cancel();
      instance._largeTimer = null;
      instance._pendingLarge.clear();
      instance._inflightLarge.clear();
      instance._db?.close();
      instance._lru.clear();
      instance._sizes.clear();
      instance._chatMemo.clear();
      instance._memBytes = 0;
    }
    _instance = null;
    _opening = null;
  }

  void close() => closeInstance();

  /// Waits until queued large writes have reached SQLite.
  Future<void> flush() async {
    for (var i = 0; i < 1000; i++) {
      _flushLargePending();
      final pending = _background;
      await pending;
      final timer = _largeTimer;
      if (timer != null) {
        timer.cancel();
        _largeTimer = null;
      }
      if (_pendingLarge.isEmpty && _largeTimer == null && identical(pending, _background)) return;
    }
  }

  String _memKey(String account, String kind, String key) => '$account\u0000$kind\u0000$key';

  int _valueBytes(Object value) =>
      value is String ? pengbaoUtf8Length(value) : pengbaoJsonBytesEstimate(value, cap: maxBytes + 1);

  Object? _read(String account, String kind, String key) {
    final memKey = _memKey(account, kind, key);
    final hit = _lru.remove(memKey);
    if (hit != null) {
      _lru[memKey] = hit;
      return hit;
    }
    final db = _db;
    if (db == null) return null;
    try {
      final rows = db.select(
        'SELECT value FROM cache WHERE account = ? AND kind = ? AND key = ?',
        [account, kind, key],
      );
      if (rows.isEmpty) return null;
      final value = rows.first['value'] as String;
      _remember(memKey, value);
      return value;
    } on Object {
      return null;
    }
  }

  void _remember(String memKey, Object value, {int? size}) {
    final old = _lru.remove(memKey);
    if (old != null) _memBytes -= _sizes.remove(memKey) ?? 0;
    _chatMemo.remove(memKey);
    final bytes = size ?? _valueBytes(value);
    if (bytes > maxBytes || maxBytes <= 0 || maxEntries <= 0) return;
    _lru[memKey] = value;
    _sizes[memKey] = bytes;
    _memBytes += bytes;
    while (_lru.length > maxEntries || _memBytes > maxBytes) {
      final oldest = _lru.keys.first;
      _lru.remove(oldest);
      _memBytes -= _sizes.remove(oldest) ?? 0;
      _chatMemo.remove(oldest);
    }
  }

  void _forget(String memKey) {
    final old = _lru.remove(memKey);
    if (old != null) _memBytes -= _sizes.remove(memKey) ?? 0;
    _sizes.remove(memKey);
    _chatMemo.remove(memKey);
  }

  void _forgetWhere(bool Function(String memKey) test, {bool alsoPending = true}) {
    final removed = <String>[];
    _lru.removeWhere((key, _) {
      if (!test(key)) return false;
      removed.add(key);
      return true;
    });
    for (final key in removed) {
      _memBytes -= _sizes.remove(key) ?? 0;
      _chatMemo.remove(key);
    }
    _chatMemo.removeWhere((key, _) => test(key));
    if (alsoPending) _pendingLarge.removeWhere((key, _) => test(key));
  }

  void _persistRaw(String account, String kind, String key, String value) {
    final db = _db;
    if (db == null) return;
    try {
      db.execute(
        'INSERT OR REPLACE INTO cache (account, kind, key, value, updated_at) VALUES (?, ?, ?, ?, ?)',
        [account, kind, key, value, DateTime.now().millisecondsSinceEpoch],
      );
    } on Object {
      // A full or read-only cache must never break a conversation.
    }
  }

  void _writeRaw(String account, String kind, String key, String value) {
    final memKey = _memKey(account, kind, key);
    _remember(memKey, value);
    _persistRaw(account, kind, key, value);
  }

  void _writeJson(String account, String kind, String key, Object value) {
    if (pengbaoJsonBytesEstimate(value, cap: largeWriteThreshold) < largeWriteThreshold) {
      final memKey = _memKey(account, kind, key);
      final encoded = jsonEncode(value);
      // This write is newer than any still-debounced large snapshot for the key.
      _pendingLarge.remove(memKey);
      _writeRaw(account, kind, key, encoded);
      if (_inflightLarge.containsKey(memKey)) {
        // A large snapshot for this key is already encoding off-isolate; re-apply
        // the newer value once the background queue drains so it cannot win.
        _enqueueCleanup(
          (db) => db.execute(
            'INSERT OR REPLACE INTO cache (account, kind, key, value, updated_at) VALUES (?, ?, ?, ?, ?)',
            [account, kind, key, encoded, DateTime.now().millisecondsSinceEpoch],
          ),
        );
      }
      return;
    }
    final memKey = _memKey(account, kind, key);
    _remember(memKey, value, size: pengbaoJsonBytesEstimate(value, cap: maxBytes + 1));
    _pendingLarge[memKey] = _LargeCacheWrite(
      account,
      kind,
      key,
      memKey,
      value,
      DateTime.now().millisecondsSinceEpoch,
    );
    _largeTimer ??= Timer(_largeWriteDebounce, _flushLargePending);
  }

  void _flushLargePending() {
    _largeTimer?.cancel();
    _largeTimer = null;
    if (_pendingLarge.isEmpty) return;
    final batch = _pendingLarge.values.toList(growable: false);
    _pendingLarge.clear();
    for (final write in batch) {
      _backgroundPending++;
      _inflightLarge.update(write.memKey, (count) => count + 1, ifAbsent: () => 1);
      _background = _background.then((_) async {
        try {
          await _runLargeWrite(write);
        } catch (_) {
          // Cache persistence is best effort; the live conversation stays intact.
        } finally {
          _backgroundPending--;
          final left = (_inflightLarge[write.memKey] ?? 1) - 1;
          if (left <= 0) {
            _inflightLarge.remove(write.memKey);
          } else {
            _inflightLarge[write.memKey] = left;
          }
        }
      });
    }
  }

  Future<void> _runLargeWrite(_LargeCacheWrite write) async {
    final path = _dbPath;
    final account = write.account;
    final kind = write.kind;
    final key = write.key;
    final value = write.value;
    final updatedAt = write.updatedAt;
    if (path == null) {
      await Isolate.run(() => jsonEncode(value));
      return;
    }
    await Isolate.run(() => _persistCacheJson(path, account, kind, key, value, updatedAt));
  }

  void _enqueueCleanup(void Function(Database db) action) {
    if (_backgroundPending <= 0) return;
    _backgroundPending++;
    _background = _background.then((_) {
      try {
        final db = _db;
        if (db != null) action(db);
      } on Object {
        // Ignored: the memory entry is already gone.
      } finally {
        _backgroundPending--;
      }
    });
  }

  void remove(String account, String kind, String key) {
    _forget(_memKey(account, kind, key));
    _pendingLarge.remove(_memKey(account, kind, key));
    final db = _db;
    if (db != null) {
      try {
        db.execute('DELETE FROM cache WHERE account = ? AND kind = ? AND key = ?', [account, kind, key]);
      } on Object {
        // Ignored: the memory entry is already gone.
      }
    }
    _enqueueCleanup((db) => db.execute('DELETE FROM cache WHERE account = ? AND kind = ? AND key = ?', [account, kind, key]));
  }

  // Local originals belong to the account on this installation, even after logout.
  bool _localLibraryKey(String key) => key.endsWith('\u0000library\u0000queue') || key.endsWith('\u0000library\u0000local');
  static const _transient = "NOT (kind = 'library' AND key IN ('queue','local'))";

  void clearLibraryViews(String account) {
    final prefix = '$account\u0000library\u0000';
    bool removable(String key) => key.startsWith(prefix) && !_localLibraryKey(key);
    _forgetWhere(removable);
    _db?.execute("DELETE FROM cache WHERE account = ? AND kind = 'library' AND $_transient", [account]);
    _enqueueCleanup(
      (db) => db.execute("DELETE FROM cache WHERE account = ? AND kind = 'library' AND $_transient", [account]),
    );
  }

  void clearAccount(String account) {
    final prefix = '$account\u0000';
    bool removable(String key) => key.startsWith(prefix) && !_localLibraryKey(key);
    _forgetWhere(removable);
    final db = _db;
    if (db != null) {
      try {
        db.execute('DELETE FROM cache WHERE account = ? AND $_transient', [account]);
      } on Object {
        // Ignored.
      }
    }
    _enqueueCleanup((db) => db.execute('DELETE FROM cache WHERE account = ? AND $_transient', [account]));
  }

  void clearAll() {
    bool removable(String key) => !_localLibraryKey(key);
    _forgetWhere(removable);
    final db = _db;
    if (db != null) {
      try {
        db.execute('DELETE FROM cache WHERE $_transient');
      } on Object {
        // Ignored.
      }
    }
    _enqueueCleanup((db) => db.execute('DELETE FROM cache WHERE $_transient'));
  }

  // ── Titles ───────────────────────────────────────────────────────────────

  List<CloudTitle>? titles(String account) {
    final raw = _read(account, 'titles', 'list');
    if (raw == null) return null;
    Object? decoded = raw;
    if (raw is String) {
      try {
        decoded = jsonDecode(raw);
      } on FormatException {
        return null;
      }
    }
    if (decoded is! List) return null;
    return [
      for (final row in decoded)
        if (row is Map && row['id'] is String && row['title'] is String)
          (id: row['id'] as String, title: row['title'] as String),
    ];
  }

  void saveTitles(String account, List<CloudTitle> rows) {
    _writeJson(account, 'titles', 'list', [
      for (final row in rows) {'id': row.id, 'title': row.title},
    ]);
  }

  // ── Cloud chats ──────────────────────────────────────────────────────────

  CloudJson? _map(Object? raw) {
    if (raw == null) return null;
    if (raw is Map) return Map<String, dynamic>.from(raw);
    if (raw is! String) return null;
    try {
      final decoded = jsonDecode(raw);
      return decoded is Map ? Map<String, dynamic>.from(decoded) : null;
    } on FormatException {
      return null;
    }
  }

  CloudJson? chatRaw(String account, String id) => _map(_read(account, 'chat', id));

  CloudChat? chat(String account, String id) {
    final raw = chatRaw(account, id);
    if (raw == null) return null;
    try {
      return CloudChat.fromRaw(raw);
    } on Object {
      return null;
    }
  }

  void saveChat(String account, String id, CloudJson raw) {
    _writeJson(account, 'chat', id, raw);
  }

  /// All cached cloud chats for [account], newest server timestamp first.
  List<CloudChat> chats(String account) {
    final out = <CloudChat>[];
    final seen = <String>{};
    final prefix = '$account\u0000chat\u0000';
    final sources = <String, Object>{};
    final db = _db;
    if (db != null) {
      try {
        for (final row in db.select("SELECT key, value FROM cache WHERE account = ? AND kind = 'chat'", [account])) {
          sources[row['key'] as String] = row['value'] as String;
        }
      } on Object {
        // Only memory entries are available.
      }
    }
    for (final entry in _lru.entries) {
      if (!entry.key.startsWith(prefix)) continue;
      sources[entry.key.substring(prefix.length)] = entry.value;
    }
    for (final entry in sources.entries) {
      final memKey = '$prefix${entry.key}';
      final source = entry.value;
      final map = _map(source);
      if (map == null) continue;
      final memo = _chatMemo[memKey];
      try {
        if (memo != null && identical(memo.source, source)) {
          if (seen.add(memo.chat.id)) out.add(memo.chat);
          continue;
        }
        final chat = CloudChat.fromRaw(map);
        // Cache the decoded chat against the remembered source so repeated
        // `chats()` calls over the same raw row skip JSON/shape re-parsing.
        // Only memoize while the row is in the byte-bounded LRU: a row too
        // large for the budget must not keep its parsed copy alive here.
        if (!_lru.containsKey(memKey)) _remember(memKey, source);
        if (_lru.containsKey(memKey)) _chatMemo[memKey] = (source: source, chat: chat);
        if (seen.add(chat.id)) out.add(chat);
      } on Object {
        // A damaged row is skipped.
      }
    }
    return out;
  }

  // ── Pending turn ─────────────────────────────────────────────────────────

  void savePendingTurn(String account, CloudTurn? turn) {
    if (turn == null) {
      remove(account, 'turn', 'pending');
      return;
    }
    _writeJson(account, 'turn', 'pending', turn.toJson());
  }

  CloudTurn? pendingTurn(String account) {
    final decoded = _map(_read(account, 'turn', 'pending'));
    if (decoded == null) return null;
    try {
      return CloudTurn.fromStored(account, decoded);
    } on FormatException {
      return null;
    } on Object {
      return null;
    }
  }

  // ── Bot conversations ────────────────────────────────────────────────────

  CloudJson? bot(String account, String key) => _map(_read(account, 'bot', key));

  void saveBot(String account, String key, CloudJson value) {
    _writeJson(account, 'bot', key, value);
  }

  // ── Resource library ─────────────────────────────────────────────────────

  CloudJson? library(String account) => _map(_read(account, 'library', 'list'));

  void saveLibrary(String account, CloudJson value) {
    _writeJson(account, 'library', 'list', value);
  }

  CloudJson? libraryDetail(String account, String id) => _map(_read(account, 'library', 'detail:$id'));

  void saveLibraryDetail(String account, String id, CloudJson value) {
    _writeJson(account, 'library', 'detail:$id', value);
  }

  CloudJson? librarySpaces(String account) => _map(_read(account, 'library', 'spaces'));

  void saveLibrarySpaces(String account, CloudJson value) {
    _writeJson(account, 'library', 'spaces', value);
  }

  CloudJson localLibrary(String account) => _map(_read(account, 'library', 'local')) ?? {};

  void saveLocalLibrary(String account, CloudJson value) => _writeJson(account, 'library', 'local', value);

  CloudJson? libraryQueue(String account) => _map(_read(account, 'library', 'queue'));

  void saveLibraryQueue(String account, CloudJson value) {
    _writeJson(account, 'library', 'queue', value);
  }

  // ── Desktop DS Bot Host ──────────────────────────────────────────────────

  CloudJson? desktopBot(String account, String key) => _map(_read(account, 'botHost', key));

  void saveDesktopBot(String account, String key, CloudJson value) {
    _writeJson(account, 'botHost', key, value);
  }

  // Work-team cache: collaboration works, notices, dispatches, cloud task
  // snapshots and local feedback. Account-scoped, cleared on sign-out/switch.
  CloudJson? workData(String account, String key) => _map(_read(account, 'work', key));

  void saveWorkData(String account, String key, CloudJson value) {
    _writeJson(account, 'work', key, value);
  }

  void removeWorkData(String account, String key) {
    remove(account, 'work', key);
  }

  // ── Last open conversation ───────────────────────────────────────────────

  String? lastChat(String account) {
    final raw = _read(account, 'last', 'chat');
    return raw is String ? raw : null;
  }

  void saveLastChat(String account, String? id) {
    if (id == null) {
      remove(account, 'last', 'chat');
    } else {
      _writeRaw(account, 'last', 'chat', id);
    }
  }

  // ── Scroll positions and drafts ──────────────────────────────────────────

  double? scrollOffset(String account, String conversation) {
    final raw = _read(account, 'scroll', conversation);
    return raw is String ? double.tryParse(raw) : null;
  }

  void saveScrollOffset(String account, String conversation, double offset) {
    _writeRaw(account, 'scroll', conversation, offset.toString());
  }

  String? draft(String account, String conversation) {
    final raw = _read(account, 'draft', conversation);
    return raw is String ? raw : null;
  }

  void saveDraft(String account, String conversation, String text) {
    if (text.isEmpty) {
      remove(account, 'draft', conversation);
    } else {
      _writeRaw(account, 'draft', conversation, text);
    }
  }
}
