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
      bytes = row['distribution']['bytes'] as int,
      teamId = row['teamId'] is String ? row['teamId'] as String : '',
      sourceType = row['sourceType'] is String ? row['sourceType'] as String : '',
      mine = row['mine'] == true,
      status = row['status'] is String ? row['status'] as String : 'active',
      statusReason = row['statusReason'] is String ? row['statusReason'] as String : null,
      latestVersion = row['latestVersion'] is String ? row['latestVersion'] as String : null,
      updatedAt = _marketTime(row['updatedAt']),
      avatarUrl = row['avatarUrl'] is String && (row['avatarUrl'] as String).isNotEmpty ? row['avatarUrl'] as String : null,
      details = row['details'] is Map ? Map<String, dynamic>.from(row['details'] as Map) : const {},
      recommended = row['recommended'] == true,
      recommendedRank = row['recommendedRank'] is num ? (row['recommendedRank'] as num).toInt() : null,
      recommendedNote = row['recommendedNote'] is String && (row['recommendedNote'] as String).isNotEmpty ? row['recommendedNote'] as String : null,
      reviewAverage = row['reviewSummary'] is Map ? ((row['reviewSummary'] as Map)['average'] as num?)?.toDouble() ?? 0 : 0,
      reviewCount = row['reviewSummary'] is Map ? ((row['reviewSummary'] as Map)['count'] as num?)?.toInt() ?? 0 : 0,
      stats = row['stats'] is Map ? Map<String, dynamic>.from(row['stats'] as Map) : const {},
      favorited = row['favorited'] == true {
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
  final String teamId;
  final String sourceType;
  final bool mine;
  final String status;
  final String? statusReason;
  final String? latestVersion;
  final DateTime? updatedAt;
  final String? avatarUrl;
  final CloudJson details;
  final bool recommended;
  final int? recommendedRank;
  final String? recommendedNote;
  final double reviewAverage;
  final int reviewCount;
  final CloudJson stats;
  final bool favorited;

  bool get desktopOnly => ['connectors', 'tasks', 'workdirInit'].any((key) => summary[key] != 0);
  bool get teamSource => sourceType == 'team';
  String get sourceLabel => teamSource ? '团队' : '企业';
  String get scopeLabel => teamSource ? '团队 · $source' : '企业';
  bool updateAvailableFrom(String? installed) => installed != null && compareMarketVersion(version, installed) > 0;
  bool get active => status == 'active';
  String get statusLabel => switch (status) {
    'active' => '已上架',
    'withdrawn' => '已撤回',
    'delisted' => '已下架',
    _ => status,
  };
  int get installCount => (stats['installs'] as num?)?.toInt() ?? 0;
  int get runCount => (stats['runs'] as num?)?.toInt() ?? 0;

  /// Fields that require a desktop runtime (connectors, tasks, workdir files).
  List<String> get desktopReasons => [
    if (summary['connectors'] != 0) '连接器',
    if (summary['tasks'] != 0) '定时任务',
    if (summary['workdirInit'] != 0) '工作目录文件',
  ];
  String get detailsRole => details['role'] is String ? details['role'] as String : '';
  List<String> get requiredPermissions => [
    for (final item in details['requiredPermissions'] is List ? details['requiredPermissions'] as List : const [])
      if (item is Map)
        (item['label'] is String && (item['label'] as String).trim().isNotEmpty)
            ? item['label'] as String
            : item['id'] is String
            ? item['id'] as String
            : '',
  ].where((item) => item.isNotEmpty).toList();
  List<String> get skillNames => [
    for (final item in details['skills'] is List ? details['skills'] as List : const [])
      if (item is Map && item['name'] is String && (item['name'] as String).isNotEmpty) item['name'] as String,
  ];
  List<String> get taskTitles => [
    for (final item in details['tasks'] is List ? details['tasks'] as List : const [])
      if (item is Map && item['title'] is String && (item['title'] as String).isNotEmpty) item['title'] as String,
  ];
}

DateTime? _marketTime(Object? value) {
  if (value is String && value.trim().isNotEmpty) return DateTime.tryParse(value.trim())?.toUtc();
  if (value is num && value > 0) {
    final n = value.toInt();
    return DateTime.fromMillisecondsSinceEpoch(n > 100000000000 ? n : n * 1000, isUtc: true);
  }
  return null;
}

final _semverCore = RegExp(r'^(\d+)\.(\d+)\.(\d+)(?:-([0-9A-Za-z.-]+))?(?:\+[0-9A-Za-z.-]+)?$');

int _comparePre(String? left, String? right) {
  if (left == null && right == null) return 0;
  if (left == null) return 1;
  if (right == null) return -1;
  final a = left.split('.'), b = right.split('.');
  for (var i = 0; i < a.length || i < b.length; i++) {
    if (i >= a.length) return -1;
    if (i >= b.length) return 1;
    final an = int.tryParse(a[i]), bn = int.tryParse(b[i]);
    if (an != null && bn != null) {
      if (an != bn) return an.compareTo(bn);
    } else if (an != null || bn != null) {
      return an != null ? -1 : 1;
    } else if (a[i] != b[i]) {
      return a[i].compareTo(b[i]);
    }
  }
  return 0;
}

/// SemVer comparison for market versions; unparseable versions sort below valid ones.
int compareMarketVersion(String left, String right) {
  final a = _semverCore.firstMatch(left.trim());
  final b = _semverCore.firstMatch(right.trim());
  if (a == null || b == null) return left.compareTo(right);
  for (var i = 1; i <= 3; i++) {
    final delta = int.parse(a.group(i)!).compareTo(int.parse(b.group(i)!));
    if (delta != 0) return delta;
  }
  return _comparePre(a.group(4), b.group(4));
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
