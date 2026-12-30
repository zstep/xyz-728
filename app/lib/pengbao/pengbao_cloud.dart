part of 'pengbao_service.dart';

typedef CloudJson = Map<String, dynamic>;
typedef CloudTitle = ({String id, String title});
const _invalid = PengbaoFailure('鹏宝云端数据格式无效');
const _conflict = PengbaoFailure('网页端已更改会话，未覆盖云端内容', statusCode: 409);
CloudJson _object(Object? value) => value is CloudJson ? value : throw _invalid;
String _id(Object? value) => value is String && RegExp(r'^[a-zA-Z0-9_-]+$').hasMatch(value) ? value : throw _invalid;

class CloudChat {
  factory CloudChat.fromRaw(CloudJson raw) => CloudChat._(raw);

  CloudChat._(this.raw) : id = _id(raw['id']), title = raw['title'] as String {
    final chat = _object(raw['chat']);
    final history = _object(chat['history']);
    nodes = _object(history['messages']);
    final cursor = history['currentId'] ?? raw['current_message_id'];
    final seen = <String>{};
    String? current = cursor as String?;
    while (current != null) {
      if (!seen.add(current)) throw _invalid;
      final node = _object(nodes[current]);
      if (node['id'] != current) throw _invalid;
      path.add(node);
      current = node['parentId'] as String?;
    }
    if (path.isEmpty && nodes.isNotEmpty) throw _invalid;
    path = path.reversed.toList();
  }

  final CloudJson raw;
  final String id;
  final String title;
  late final CloudJson nodes;
  List<CloudJson> path = [];
  // The server's updated_at has second precision. Keep a digest, not a second local copy of the thread.
  late final String revision = base64Encode(const DartSha256().hashSync(utf8.encode(jsonEncode(path))).bytes);
  String? get tip => path.lastOrNull?['id'] as String?;
  bool get active => (raw['run_ids'] as List? ?? []).isNotEmpty || path.lastOrNull?['done'] == false;
  String? get model => (raw['chat']['models'] as List?)?.firstOrNull as String?;
}

class CloudTurn {
  CloudTurn._new(this._owner, CloudChat? chat, String model, String prompt, List<CloudJson> files)
    : chatId = chat?.id,
      // A knowledge base or web page reference is stored on the user node's
      // files list so the next turn and retries re-send the same reference.
      revision = chat?.revision,
      title = chat?.title ?? String.fromCharCodes(prompt.runes.take(36)) {
    final userId = const Uuid().v4();
    final stamp = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    user = {
      'id': userId,
      'role': 'user',
      'parentId': chat?.tip,
      'childrenIds': <String>[],
      'content': prompt,
      'timestamp': stamp,
      'models': [model],
      if (files.isNotEmpty) 'files': files,
    };
    assistant = {
      'id': const Uuid().v4(),
      'role': 'assistant',
      'parentId': userId,
      'childrenIds': <String>[],
      'model': model,
      'content': '',
      'timestamp': stamp,
      'done': false,
    };
  }

  factory CloudTurn.fromStored(String owner, CloudJson saved) => CloudTurn._(owner, saved);

  CloudTurn._(this._owner, CloudJson saved)
    : chatId = saved['chatId'],
      title = saved['title'],
      revision = saved['revision'],
      creating = saved['creating'],
      user = _object(saved['user']),
      assistant = _object(saved['assistant']);

  final String _owner;
  final String? revision;
  final String title;
  String? chatId;
  bool creating = false;
  late final CloudJson user;
  late final CloudJson assistant;
  String get model => assistant['model'];
  bool get complete => assistant['done'] == true;
  CloudJson toJson() => {
    'revision': revision,
    'chatId': chatId,
    'title': title,
    'creating': creating,
    'user': user,
    'assistant': assistant,
  };
}

class PengbaoCloud {
  PengbaoCloud._(this._service, this._session, this.account);
  final PengbaoService _service;
  final int _session;
  final String account;
  String get _key => 'pengbao.pending.$account';
  Future<Map<String, String>>? _deviceFacts;
  Future<String>? _timeZone;

  void _check() => _service._check(_session);

  Future<Map<String, dynamic>> _localContext() async {
    final device = await (_deviceFacts ??= readPengbaoDeviceFacts());
    final zone = await (_timeZone ??= readPengbaoTimeZone());
    return {'role': 'system', 'content': pengbaoLocalContext(now: DateTime.now(), timeZone: zone, device: device)};
  }

  CloudTurn start(CloudChat? chat, String model, String prompt, List<PengbaoUpload> uploads, {List<CloudJson> libraryFiles=const []}) {
    _check();
    if ((chat != null && chat.raw['user_id'] != account) ||
        uploads.any((item) => item._account != account || item.file == null)) {
      throw const PengbaoFailure('请确认账号和附件状态');
    }
    return CloudTurn._new(account, chat, model, prompt, [
      for (final item in uploads) item.file!,
      ...libraryFiles,
    ]);
  }

  void _checkTurn(CloudTurn? turn) {
    _check();
    if (turn != null && turn._owner != account) throw const PengbaoFailure('消息属于其他账号');
  }

  Future<List<CloudTitle>> list({bool all = false}) async {
    _check();
    final result = await _service._request(
      '/api/v1/chats/list?include_folders=true&include_pinned=true&status=${all ? 'all' : 'active'}',
    );
    if (result is! List) throw _invalid;
    final rows = [for (final row in result) (id: _id(row['id']), title: row['title'] as String)];
    PengbaoChatCache.instance?.saveTitles(account, rows);
    return rows;
  }

  /// Conversation titles from the account's local cache, if any.
  List<CloudTitle>? cachedTitles() => PengbaoChatCache.instance?.titles(account);

  /// A cloud conversation from the local cache, synchronous for instant display.
  CloudChat? cachedChat(String id) => PengbaoChatCache.instance?.chat(account, _id(id));

  /// All cached conversations of this account (offline and local lists).
  List<CloudChat> cachedChats() => PengbaoChatCache.instance?.chats(account) ?? const [];

  Future<CloudChat> open(String id) async {
    _check();
    final result = await _service._json('/api/v1/chats/${_id(id)}');
    if (result['id'] != id || result['user_id'] != account) throw const PengbaoFailure('会话不属于当前账号');
    final chat = CloudChat._(result);
    PengbaoChatCache.instance?.saveChat(account, chat.id, result);
    return chat;
  }

  Future<CloudTurn?> pending() async {
    _check();
    final saved = await _service._storage.read(key: _key);
    _check();
    if (saved == null) return PengbaoChatCache.instance?.pendingTurn(account);
    final turn = CloudTurn._(account, _object(jsonDecode(saved)));
    PengbaoChatCache.instance?.savePendingTurn(account, turn);
    return turn;
  }

  Future<void> remember(CloudTurn? turn) {
    _checkTurn(turn);
    PengbaoChatCache.instance?.savePendingTurn(account, turn);
    return turn == null
        ? _service._storage.delete(key: _key)
        : _service._storage.write(key: _key, value: jsonEncode(turn));
  }

  Future<CloudChat> _latest(String id) async {
    final fresh = await open(id);
    if (fresh.active) throw const PengbaoFailure('网页端正在生成，请稍后重试');
    if (fresh.raw['write_access'] == false) throw const PengbaoFailure('当前会话只读');
    return fresh;
  }

  bool _unchanged(CloudTurn turn, CloudChat fresh) =>
      fresh.tip == turn.user['parentId'] && (turn.revision == null || turn.revision == fresh.revision);

  Stream<String> generate(CloudTurn turn, Future<void> abort) async* {
    _checkTurn(turn);
    final chat = turn.chatId == null ? null : await _latest(turn.chatId!);
    if (chat != null && !_unchanged(turn, chat)) throw _conflict;
    final chain = [...?chat?.path, turn.user];
    final files = <String, CloudJson>{};
    final references = <String, CloudJson>{};
    for (final node in chain) {
      for (final file in messageFiles(node)) {
        if (libraryReferenceTypes.contains(file['type']) && file['id'] != null) {
          final id = _id(file['id']);
          final type = file['type'] as String;
          references['$type:$id'] = {'id': id, 'type': type, if(!type.startsWith('pengbao_')) 'name': file['name'] ?? ''};
        } else if (file['type'] == 'file' && !_image(file) && file['id'] != null) {
          final id = _id(file['id']);
          files[id] = {
            'id': id,
            'type': 'file',
            'name': file['name'],
            'content_type': file['content_type'],
            if (file['context'] == 'full') 'context': 'full',
          };
        }
      }
    }
    final context = await _localContext();
    _check();
    final received = <String, Map<String, dynamic>>{};
    void addFiles(List<Map<String, dynamic>> incoming) {
      for (final file in incoming) {
        final key = file['id'] ?? file['url'] ?? file['name'];
        if (key is String && key.isNotEmpty) received[key] = file;
      }
      if (received.isNotEmpty) turn.assistant['files'] = [for (final file in received.values) Map<String, dynamic>.from(file)];
    }

    yield* _service.chat(
      turn.model,
      [context, ...chain.map(_contextMessage)],
      files: [...files.values, ...references.values],
      abortTrigger: abort,
      onFiles: addFiles,
    );
  }

  // Creation assigns a server id. Never put messages in a non-idempotent request.
  Future<String> _create(CloudTurn turn) async {
    final marker = turn.user['id'];
    if (turn.creating) {
      for (final row in await list(all: true)) {
        if (row.title == turn.title && (await open(row.id)).raw['chat']['mobileDraftId'] == marker) return row.id;
      }
    }
    turn.creating = true;
    await remember(turn);
    _check();
    final result = await _service._json(
      '/api/v1/chats/new',
      body: {
        'chat': {
          'title': turn.title,
          'models': [turn.model],
          'mobileDraftId': marker,
          'history': {'messages': {}, 'currentId': null},
        },
      },
    );
    if (result['user_id'] != account) throw _invalid;
    return _id(result['id']);
  }

  bool _saved(CloudChat chat, CloudJson node) {
    final other = chat.nodes[node['id']];
    if (other == null) return false;
    if (other['role'] != node['role'] ||
        other['content'] != node['content'] ||
        other['parentId'] != node['parentId'] ||
        !const DeepCollectionEquality().equals(
          messageFiles(other).map((file) => file['id']),
          messageFiles(node).map((file) => file['id']),
        )) {
      throw _conflict;
    }
    return true;
  }

  Future<CloudChat> save(CloudTurn turn, {bool branch = false}) async {
    if (!turn.complete) throw const PengbaoFailure('生成尚未完成');
    await remember(turn);
    if (turn.chatId == null) {
      turn.chatId = await _create(turn);
      await remember(turn);
    }
    final id = turn.chatId!;
    var fresh = await _latest(id);
    final hasUser = _saved(fresh, turn.user);
    final hasAnswer = _saved(fresh, turn.assistant);
    if (!hasAnswer) {
      if (!branch && (hasUser ? fresh.tip != turn.user['id'] : !_unchanged(turn, fresh))) throw _conflict;
      if (turn.user['parentId'] != null && !fresh.nodes.containsKey(turn.user['parentId'])) throw _conflict;
      _check();
      final ok = await _service._request(
        '/api/v1/chats/$id/messages',
        body: {
          'messages': {if (!hasUser) turn.user['id']: turn.user, turn.assistant['id']: turn.assistant},
        },
      );
      if (ok != true) throw _invalid;
      fresh = await open(id);
    }
    if (!_saved(fresh, turn.user) || !_saved(fresh, turn.assistant)) throw const PengbaoFailure('尚未确认保存，请重试');
    await remember(null);
    PengbaoChatCache.instance?.saveChat(account, fresh.id, fresh.raw);
    return fresh;
  }
}
