part of 'pengbao_service.dart';

const _market = '/api/desktop/bots';
const _invalidBot = PengbaoFailure('Bot 数据无效，请刷新市场');
const _desktop = PengbaoFailure('此 Bot 需要桌面端的连接器、任务、工作目录或代理环境');
const _packageLimit = 8 * 1024 * 1024;

String _text(dynamic value) => value is String && value.trim().isNotEmpty ? value : throw _invalidBot;

class MarketBot {
  MarketBot._(CloudJson row)
    : id = _id(row['id']),
      packageId = _text(row['packageId']),
      title = _text(row['title']),
      version = _text(row['version']),
      description = _text(
        row['descriptionZh'] == '' ? row['descriptionEn'] : row['descriptionZh'] ?? row['descriptionEn'],
      ),
      source = row['sourceType'] == 'team' ? _text(row['teamName'] == '' ? '团队' : row['teamName']) : '企业',
      category = _text(row['category']),
      owner = row['owner'] as String,
      summary = _object(row['summary']),
      digest = _text(row['distribution']['sha256']),
      bytes = row['distribution']['bytes'] as int {
    if (id == _mainBot ||
        !RegExp(r'^\d+\.\d+\.\d+([-+][A-Za-z0-9.-]+)*$').hasMatch(version) ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(digest) ||
        bytes <= 0 ||
        bytes > _packageLimit) {
      throw _invalidBot;
    }
    // Never follow a package URL supplied by a publisher with the user's credentials.
    if (row['distribution']['url'] != '$id/download/${Uri.encodeComponent(version)}') throw _invalidBot;
  }

  final String id, packageId, title, version, description, source, category, owner, digest;
  final int bytes;
  final CloudJson summary;
  bool get desktopOnly => ['connectors', 'tasks', 'workdirInit'].any((key) => summary[key] != 0);
}

class _BotProfile {
  const _BotProfile(this.identity, this.skills, this.recommended);
  final String identity;
  final Map<String, String> skills;
  final String? recommended;
}

Future<Uint8List> _limited(Stream<List<int>> stream, int limit, [PengbaoFailure error = _invalidBot]) async {
  final buffer = BytesBuilder(copy: false);
  await for (final chunk in stream) {
    if (buffer.length + chunk.length > limit) throw error;
    buffer.add(chunk);
  }
  return buffer.takeBytes();
}

// Keep the HTTP abort future outside the isolate closure's captured scope.
Future<_BotProfile> _parsePackage(MarketBot bot, Uint8List data) => Isolate.run(() => _unpack(bot, data));

Future<_BotProfile> _unpack(MarketBot bot, Uint8List data) async {
  if (data.length != bot.bytes || sha256.convert(data).toString() != bot.digest) {
    throw const PengbaoFailure('Bot 安装包校验失败，请刷新市场');
  }
  final tar = await _limited(gzip.decoder.bind(Stream.value(data)), 64 * 1024 * 1024);
  final documents = <String, String>{};
  var count = 0;
  TarDecoder().decodeBytes(
    tar,
    verify: true,
    keepEntries: false,
    callback: (file) {
      if (++count > 4000 || file.isSymbolicLink || file.name.split('/').contains('..')) throw _invalidBot;
      if (!file.isFile) return;
      final path = file.name;
      final manifest = path == 'package/bot.json';
      if (!manifest && !(path.startsWith('package/skills/') && path.endsWith('/SKILL.md'))) return;
      if (documents.containsKey(path) || file.size > (manifest ? 1024 * 1024 : 64 * 1024)) throw _invalidBot;
      documents[path] = utf8.decode(file.content);
    },
  );
  final manifest = _object(jsonDecode(_text(documents['package/bot.json'])));
  if (manifest['schemaVersion'] != 1 || manifest['id'] != bot.packageId || manifest['version'] != bot.version) {
    throw _invalidBot;
  }
  if (['connectors', 'tasks', 'workdirInit'].any((key) => (manifest[key] as List?)?.isNotEmpty == true) ||
      (manifest['agentPreset'] as String?)?.isNotEmpty == true) {
    throw _desktop;
  }
  final skills = <String, String>{};
  for (final skill in manifest['skills'] as List? ?? const []) {
    final name = _text(skill['name']);
    final path = skill['path'] ?? 'skills/$name/SKILL.md';
    if (path is! String || !path.startsWith('skills/') || skills.containsKey(name)) throw _invalidBot;
    skills[name] = _text(documents['package/$path']);
  }
  if (skills.length != bot.summary['skills']) throw _invalidBot;
  return _BotProfile(_text(manifest['identityPrompt']), skills, manifest['recommendedModel']?['model']);
}

extension BotMarket on PengbaoCloud {
  Future<List<MarketBot>> market({Future<void>? abort}) async {
    _check();
    final catalog = _object(await _service._request('$_market?force=1', abort: abort));
    _check();
    if (catalog['schemaVersion'] != 1 ||
        catalog['kind'] != 'bot-catalog' ||
        catalog['source'] != 'pengbao' ||
        catalog['bots'] is! List) {
      throw _invalidBot;
    }
    try {
      return [for (final row in catalog['bots']) MarketBot._(_object(row))];
    } on TypeError {
      throw _invalidBot;
    }
  }

  Future<_BotProfile> _download(MarketBot bot, Future<void>? abort) async {
    _check();
    if (bot.desktopOnly) throw _desktop;
    final url = Uri.parse('$_server$_market/${bot.id}/download/${Uri.encodeComponent(bot.version)}');
    final response = await _service._authorized(() => http.AbortableRequest('GET', url, abortTrigger: abort));
    if (response.statusCode != 200) {
      throw PengbaoService._failure(response.statusCode, await response.stream.bytesToString());
    }
    final data = await _limited(response.stream, bot.bytes);
    _check();
    try {
      final profile = await _parsePackage(bot, data);
      _check();
      return profile;
    } on PengbaoFailure {
      rethrow;
    } catch (_) {
      throw _invalidBot;
    }
  }
}
