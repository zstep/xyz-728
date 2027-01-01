// Per-account conversation cache for the lightweight mobile shell: an in-memory
// LRU over a small SQLite file in the app support directory. Titles, cloud
// chats (raw server JSON), the pending turn, Bot threads, scroll positions and
// drafts survive restarts per account; signing out or switching account clears
// the previous account's rows.

import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sqlite3/sqlite3.dart';

import 'pengbao_service.dart' show CloudChat, CloudJson, CloudTitle, CloudTurn;

class PengbaoChatCache {
  PengbaoChatCache._(this._db, this.maxEntries);

  static PengbaoChatCache? _instance;
  static Future<PengbaoChatCache>? _opening;
  static PengbaoChatCache? get instance => _instance;

  @visibleForTesting
  int get memoryEntries => _lru.length;

  final Database? _db;
  final int maxEntries;
  final LinkedHashMap<String, String> _lru = LinkedHashMap<String, String>();

  /// Opens the cache once. [directory] replaces the default support folder
  /// (tests); if the folder or SQLite is unavailable the cache still works in
  /// memory for this run.
  static Future<PengbaoChatCache> open({String? directory, int maxEntries = 400}) {
    final existing = _instance;
    if (existing != null) return Future.value(existing);
    return _opening ??= _open(directory: directory, maxEntries: maxEntries);
  }

  static Future<PengbaoChatCache> _open({String? directory, int maxEntries = 400}) async {
    Database? db;
    try {
      String root;
      if (directory != null) {
        root = directory;
      } else {
        // Tests without a path_provider host must not hang the login splash.
        final support = await getApplicationSupportDirectory().timeout(const Duration(milliseconds: 400));
        root = '${support.path}/pengbao';
      }
      Directory(root).createSync(recursive: true);
      db = sqlite3.open('$root/chat_cache.sqlite3');
      db.execute('PRAGMA journal_mode = WAL');
      db.execute('''
        CREATE TABLE IF NOT EXISTS cache (
          account TEXT NOT NULL,
          kind TEXT NOT NULL,
          key TEXT NOT NULL,
          value TEXT NOT NULL,
          updated_at INTEGER NOT NULL,
          PRIMARY KEY (account, kind, key)
        )
      ''');
    } on Object {
      db?.close();
      db = null;
    }
    final cache = _instance = PengbaoChatCache._(db, maxEntries);
    _opening = null;
    return cache;
  }

  @visibleForTesting
  static Future<PengbaoChatCache> openForTest({String? directory, int maxEntries = 400}) {
    closeInstance();
    return open(directory: directory, maxEntries: maxEntries);
  }

  @visibleForTesting
  static void closeInstance() {
    _instance?._db?.close();
    _instance?._lru.clear();
    _instance = null;
    _opening = null;
  }

  void close() => closeInstance();

  String _memKey(String account, String kind, String key) => '$account\u0000$kind\u0000$key';

  String? _readRaw(String account, String kind, String key) {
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

  void _remember(String memKey, String value) {
    _lru.remove(memKey);
    _lru[memKey] = value;
    while (_lru.length > maxEntries) {
      _lru.remove(_lru.keys.first);
    }
  }

  void _writeRaw(String account, String kind, String key, String value) {
    final memKey = _memKey(account, kind, key);
    _remember(memKey, value);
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

  void remove(String account, String kind, String key) {
    _lru.remove(_memKey(account, kind, key));
    final db = _db;
    if (db == null) return;
    try {
      db.execute('DELETE FROM cache WHERE account = ? AND kind = ? AND key = ?', [account, kind, key]);
    } on Object {
      // Ignored: the memory entry is already gone.
    }
  }

  // Local originals belong to the account on this installation, even after logout.
  bool _localLibraryKey(String key) => key.endsWith('\u0000library\u0000queue') || key.endsWith('\u0000library\u0000local');
  static const _transient = "NOT (kind = 'library' AND key IN ('queue','local'))";

  void clearLibraryViews(String account) {
    final prefix = '$account\u0000library\u0000';
    _lru.removeWhere((key, _) => key.startsWith(prefix) && !_localLibraryKey(key));
    _db?.execute("DELETE FROM cache WHERE account = ? AND kind = 'library' AND $_transient", [account]);
  }

  void clearAccount(String account) {
    _lru.removeWhere((key, _) => key.startsWith('$account\u0000') && !_localLibraryKey(key));
    final db = _db;
    if (db == null) return;
    try {
      db.execute('DELETE FROM cache WHERE account = ? AND $_transient', [account]);
    } on Object {
      // Ignored.
    }
  }

  void clearAll() {
    _lru.removeWhere((key, _) => !_localLibraryKey(key));
    final db = _db;
    if (db == null) return;
    try {
      db.execute('DELETE FROM cache WHERE $_transient');
    } on Object {
      // Ignored.
    }
  }

  // ── Titles ───────────────────────────────────────────────────────────────

  List<CloudTitle>? titles(String account) {
    final raw = _readRaw(account, 'titles', 'list');
    if (raw == null) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return null;
      return [
        for (final row in decoded)
          if (row is Map && row['id'] is String && row['title'] is String)
            (id: row['id'] as String, title: row['title'] as String),
      ];
    } on FormatException {
      return null;
    }
  }

  void saveTitles(String account, List<CloudTitle> rows) {
    _writeRaw(account, 'titles', 'list', jsonEncode([for (final row in rows) {'id': row.id, 'title': row.title}]));
  }

  // ── Cloud chats ──────────────────────────────────────────────────────────

  CloudJson? chatRaw(String account, String id) {
    final raw = _readRaw(account, 'chat', id);
    if (raw == null) return null;
    try {
      final decoded = jsonDecode(raw);
      return decoded is Map ? Map<String, dynamic>.from(decoded) : null;
    } on FormatException {
      return null;
    }
  }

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
    _writeRaw(account, 'chat', id, jsonEncode(raw));
  }

  /// All cached cloud chats for [account], newest server timestamp first.
  List<CloudChat> chats(String account) {
    final out = <CloudChat>[];
    final seen = <String>{};
    for (final entry in _entries(account)) {
      if (entry.$1 != 'chat') continue;
      final raw = chatRaw(account, entry.$2);
      if (raw == null) continue;
      try {
        final chat = CloudChat.fromRaw(raw);
        if (seen.add(chat.id)) out.add(chat);
      } on Object {
        // A damaged row is skipped.
      }
    }
    return out;
  }

  List<(String, String)> _entries(String account) {
    final out = <(String, String)>[];
    final prefix = '$account\u0000';
    for (final key in _lru.keys.where((k) => k.startsWith(prefix))) {
      final parts = key.substring(prefix.length).split('\u0000');
      if (parts.length == 2) out.add((parts[0], parts[1]));
    }
    final db = _db;
    if (db != null) {
      try {
        for (final row in db.select('SELECT kind, key FROM cache WHERE account = ?', [account])) {
          final entry = (row['kind'] as String, row['key'] as String);
          if (!out.contains(entry)) out.add(entry);
        }
      } on Object {
        // Only memory entries are available.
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
    _writeRaw(account, 'turn', 'pending', jsonEncode(turn.toJson()));
  }

  CloudTurn? pendingTurn(String account) {
    final raw = _readRaw(account, 'turn', 'pending');
    if (raw == null) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      return CloudTurn.fromStored(account, Map<String, dynamic>.from(decoded));
    } on FormatException {
      return null;
    } on Object {
      return null;
    }
  }

  // ── Bot conversations ────────────────────────────────────────────────────

  CloudJson? bot(String account, String key) {
    final raw = _readRaw(account, 'bot', key);
    if (raw == null) return null;
    try {
      final decoded = jsonDecode(raw);
      return decoded is Map ? Map<String, dynamic>.from(decoded) : null;
    } on FormatException {
      return null;
    }
  }

  void saveBot(String account, String key, CloudJson value) {
    _writeRaw(account, 'bot', key, jsonEncode(value));
  }

  // ── Resource library ─────────────────────────────────────────────────────

  CloudJson? library(String account) => _map(_readRaw(account, 'library', 'list'));

  void saveLibrary(String account, CloudJson value) {
    _writeRaw(account, 'library', 'list', jsonEncode(value));
  }

  CloudJson? libraryDetail(String account, String id) => _map(_readRaw(account, 'library', 'detail:$id'));

  void saveLibraryDetail(String account, String id, CloudJson value) {
    _writeRaw(account, 'library', 'detail:$id', jsonEncode(value));
  }

  CloudJson? librarySpaces(String account) => _map(_readRaw(account, 'library', 'spaces'));

  void saveLibrarySpaces(String account, CloudJson value) {
    _writeRaw(account, 'library', 'spaces', jsonEncode(value));
  }

  CloudJson localLibrary(String account) => _map(_readRaw(account, 'library', 'local')) ?? {};

  void saveLocalLibrary(String account, CloudJson value) => _writeRaw(account, 'library', 'local', jsonEncode(value));

  CloudJson? libraryQueue(String account) => _map(_readRaw(account, 'library', 'queue'));

  void saveLibraryQueue(String account, CloudJson value) {
    _writeRaw(account, 'library', 'queue', jsonEncode(value));
  }

  // ── Desktop DS Bot Host ──────────────────────────────────────────────────

  CloudJson? desktopBot(String account, String key) => _map(_readRaw(account, 'botHost', key));

  void saveDesktopBot(String account, String key, CloudJson value) {
    _writeRaw(account, 'botHost', key, jsonEncode(value));
  }

  // Work-team cache: collaboration works, notices, dispatches, cloud task
  // snapshots and local feedback. Account-scoped, cleared on sign-out/switch.
  CloudJson? workData(String account, String key) => _map(_readRaw(account, 'work', key));

  void saveWorkData(String account, String key, CloudJson value) {
    _writeRaw(account, 'work', key, jsonEncode(value));
  }

  void removeWorkData(String account, String key) {
    remove(account, 'work', key);
  }

  CloudJson? _map(String? raw) {
    if (raw == null) return null;
    try {
      final decoded = jsonDecode(raw);
      return decoded is Map ? Map<String, dynamic>.from(decoded) : null;
    } on FormatException {
      return null;
    }
  }

  // ── Last open conversation ───────────────────────────────────────────────

  String? lastChat(String account) => _readRaw(account, 'last', 'chat');

  void saveLastChat(String account, String? id) {
    if (id == null) {
      remove(account, 'last', 'chat');
    } else {
      _writeRaw(account, 'last', 'chat', id);
    }
  }

  // ── Scroll positions and drafts ──────────────────────────────────────────

  double? scrollOffset(String account, String conversation) {
    final raw = _readRaw(account, 'scroll', conversation);
    return raw == null ? null : double.tryParse(raw);
  }

  void saveScrollOffset(String account, String conversation, double offset) {
    _writeRaw(account, 'scroll', conversation, offset.toString());
  }

  String? draft(String account, String conversation) => _readRaw(account, 'draft', conversation);

  void saveDraft(String account, String conversation, String text) {
    if (text.isEmpty) {
      remove(account, 'draft', conversation);
    } else {
      _writeRaw(account, 'draft', conversation, text);
    }
  }
}
