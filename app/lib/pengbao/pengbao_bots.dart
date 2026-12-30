part of 'pengbao_service.dart';

const _mainBot = 'pengbao';
typedef BotChoice = ({String id, String title, String version});

class BotWorkspace {
  BotWorkspace(this._cloud);
  final PengbaoCloud _cloud;
  late final _key = 'pengbao.mobile.${Uri.parse(_server).host}.${_cloud.account}';
  CloudJson _index = {};
  CloudJson _book = {};
  _BotProfile? _profile;

  String? get cloudId => _index['cloud'];
  bool get botMode => _index['mode'] == 'bot';
  String get active => _index['active'] ?? _mainBot;
  CloudJson get _favorites => _index['bots'] ?? <String, dynamic>{};
  List<BotChoice> get choices => [
    (id: _mainBot, title: '鹏宝', version: '主理 Bot'),
    for (final entry in _favorites.entries)
      (id: entry.key, title: entry.value['title'] as String, version: entry.value['version'] as String),
  ];
  BotChoice get selected => choices.firstWhere((item) => item.id == active);
  bool get main => active == _mainBot;
  String? get current => _book['current'];
  CloudJson get _threads => _book['threads'] ?? <String, dynamic>{};
  List<CloudJson> get messages => _thread(current);
  List<CloudJson> _thread(String? id) => (_threads[id] as List? ?? const []).cast<CloudJson>();
  List<CloudTitle> get history => [
    for (final id in _threads.keys)
      (id: id, title: String.fromCharCodes((_thread(id).first['content'] as String).runes.take(36))),
  ];
  String? get model => _book['model'] ?? _profile?.recommended;

  Future<CloudJson> _read(String key) async {
    _cloud._check();
    final value = await _cloud._service._storage.read(key: key);
    _cloud._check();
    return value == null ? {} : _object(jsonDecode(value));
  }

  Future<CloudJson> _write(String key, CloudJson data) async {
    _cloud._check();
    await _cloud._service._storage.write(key: key, value: jsonEncode(data));
    _cloud._check();
    return data;
  }

  // An updated package never receives messages written for an older identity.
  String _bookKey(CloudJson index) {
    final id = index['active'] ?? _mainBot;
    final revision = id == _mainBot ? 'builtin' : index['bots'][id]['digest'];
    return '$_key.$id.$revision';
  }

  Future<void> restore() async {
    _index = await _read(_key);
    _book = await _read(_bookKey(_index));
  }

  Future<void> rememberCloud(String? id) async {
    _index = await _write(_key, {..._index, 'cloud': id});
  }

  Future<void> mode(bool bot) async {
    _index = await _write(_key, {..._index, 'mode': bot ? 'bot' : 'cloud'});
  }

  Future<void> _select(CloudJson index, _BotProfile? profile) async {
    final book = await _read(_bookKey(index));
    _index = await _write(_key, index);
    _book = book;
    _profile = profile;
  }

  Future<void> use(MarketBot bot, {Future<void>? abort}) async {
    final profile = await _cloud._download(bot, abort);
    await _select({
      ..._index,
      'active': bot.id,
      'mode': 'bot',
      'bots': {
        ..._favorites,
        bot.id: {'title': bot.title, 'version': bot.version, 'digest': bot.digest},
      },
    }, profile);
  }

  Future<void> select(String id) async {
    if (id != _mainBot && !_favorites.containsKey(id)) throw _invalidBot;
    await _select({..._index, 'active': id, 'mode': 'bot'}, null);
  }

  Future<void> remove(String id) async {
    final favorites = {..._favorites}..remove(id);
    final next = {..._index, 'bots': favorites};
    if (id == active) {
      await _select({...next, 'active': _mainBot}, null);
    } else {
      _index = await _write(_key, next);
    }
  }

  Future<void> open(String? id) async {
    if (id != null && !_threads.containsKey(id)) throw _invalidBot;
    _book = await _write(_bookKey(_index), {..._book, 'current': id});
  }

  Future<void> _append(String prompt, String reply, String model,List<CloudJson> files) async {
    final id = current ?? const Uuid().v4();
    final threads = {..._threads}..remove(id);
    _book = await _write(_bookKey(_index), {
      'current': id,
      'model': model,
      'threads': {
        id: [
          ...messages,
          {'role': 'user', 'content': prompt,if(files.isNotEmpty)'files':files},
          {'role': 'assistant', 'content': reply},
        ],
        ...threads,
      },
    });
  }

  Future<_BotProfile> _resolve(Future<void> abort) async {
    if (main) return const _BotProfile('你是鹏宝主理 Bot。帮助用户梳理目标、制定计划并完成文本任务。需要推荐团队助手时请查询市场，说明选用路径，不代替用户安装。', {}, null);
    final catalog = await _cloud.market(abort: abort);
    final entry = catalog.firstWhereOrNull((item) => item.id == active);
    if (entry == null) throw const PengbaoFailure('Bot 已下架或访问权限已变更');
    if (_favorites[active]['digest'] != entry.digest) throw const PengbaoFailure('Bot 已更新，请到市场重新选用');
    return _profile ?? await _cloud._download(entry, abort);
  }
}
