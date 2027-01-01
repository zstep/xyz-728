part of 'pengbao_service.dart';

// Team market capabilities layered on the existing `/api/desktop/bots` catalog:
// templates, favorites, reviews, personal copies / team-shared installs, update
// checks and publishing. Newer endpoints are capability-probed: an older cloud
// without them answers 404/405 and the mobile UI reports the limitation instead
// of pretending the action succeeded.

final _marketCaps = Expando<Map<String, bool>>('pengbao.market.caps');

Map<String, bool> _capsFor(PengbaoCloud cloud) => _marketCaps[cloud] ??= <String, bool>{};

class MarketReply {
  const MarketReply(this.status, this.data, this.text);
  final int status;
  final dynamic data;
  final String text;

  Map<String, dynamic>? get map => data is Map ? Map<String, dynamic>.from(data as Map) : null;
  String? get detail => map?['detail'] is String ? map!['detail'] as String : null;
  bool get ok => status >= 200 && status < 300;

  /// FastAPI's default body for an absent route, or a method not supported.
  bool get missingRoute {
    if (status == 405 || status == 501) return true;
    if (status != 404) return false;
    final text = detail?.trim();
    return text == null || text.isEmpty || text == 'Not Found' || text == 'Method Not Allowed';
  }

  void ensureOk(String fallback) {
    if (ok) return;
    final message = detail?.trim();
    throw PengbaoFailure(message != null && message.isNotEmpty ? message : '$fallback（$status）', statusCode: status);
  }
}

Future<MarketReply> _marketSend(
  PengbaoCloud cloud,
  String method,
  String path, {
  Map<String, Object?>? body,
}) async {
  cloud._check();
  final service = cloud._service;
  final session = service._session;
  Future<http.StreamedResponse> fire() async {
    service._check(session);
    final request = http.Request(method, Uri.parse('$_server$path'))..followRedirects = false;
    request.headers['Accept'] = 'application/json';
    if (body != null) {
      request.headers['Content-Type'] = 'application/json';
      request.body = jsonEncode(body);
    }
    if (service._access != null) request.headers['Authorization'] = 'Bearer ${service._access}';
    final response = await service._client.send(request);
    service._check(session);
    return response;
  }

  var response = await fire();
  if (response.statusCode == 401 && service._refresh != null) {
    await response.stream.drain<void>();
    service._check(session);
    await service._rotate();
    response = await fire();
    if (response.statusCode == 401) await service._clear();
  }
  final text = await response.stream.bytesToString();
  cloud._check();
  dynamic decoded;
  if (text.trim().isNotEmpty) {
    try {
      decoded = jsonDecode(text);
    } on FormatException {
      decoded = null;
    }
  }
  return MarketReply(response.statusCode, decoded, text);
}

String _marketId(String value) {
  final id = value.trim();
  if (id.isEmpty || !RegExp(r'^[A-Za-z0-9._:-]{1,200}$').hasMatch(id)) {
    throw const PengbaoFailure('标识无效');
  }
  return Uri.encodeComponent(id);
}

Map<String, dynamic> _mMap(Object? value) => value is Map ? Map<String, dynamic>.from(value) : <String, dynamic>{};
List<Object?> _mList(Object? value) => value is List ? value : const <Object?>[];
String _mStr(Object? value) => value is String ? value : '';
String? _mStrOrNull(Object? value) => value is String && value.trim().isNotEmpty ? value : null;
int _mInt(Object? value) => value is num ? value.toInt() : int.tryParse(value is String ? value : '') ?? 0;
double _mDouble(Object? value) => value is num ? value.toDouble() : double.tryParse(value is String ? value : '') ?? 0;
bool _mBool(Object? value) => value == true;

class MarketTemplate {
  const MarketTemplate({
    required this.id,
    required this.packageId,
    this.key,
    required this.name,
    this.role = '',
    this.description = '',
    this.scenario = '',
    this.category = '',
    this.version = '',
    this.hash = '',
    this.state = '',
    this.botId,
    this.scenarioLabel = '',
    this.skills = 0,
    this.tasks = 0,
    this.workdirInit = 0,
    this.identityPrompt = '',
    this.responsibilities = const [],
    this.useCases = const [],
    this.examples = const [],
    this.requiredPermissions = const [],
    this.permissionDetails = const [],
    this.materials = const [],
    this.taskPresets = const [],
  });

  factory MarketTemplate.fromJson(Object? json) {
    final map = _mMap(json);
    final summary = _mMap(map['summary']);
    final permissionDetails = <Map<String, dynamic>>[];
    for (final item in _mList(map['requiredPermissions'])) {
      if (item is Map) {
        permissionDetails.add(_mMap(item));
      } else if (item is String && item.trim().isNotEmpty) {
        permissionDetails.add({'id': item.trim(), 'label': item.trim(), 'required': true});
      }
    }
    return MarketTemplate(
      id: _mStr(map['id']).isNotEmpty ? _mStr(map['id']) : _mStr(map['packageId']),
      packageId: _mStr(map['packageId']).isNotEmpty ? _mStr(map['packageId']) : _mStr(map['id']),
      key: _mStrOrNull(map['key']),
      name: _mStr(map['name']),
      role: _mStr(map['role']),
      description: _mStr(map['description']),
      scenario: _mStr(map['scenario']),
      category: _mStr(map['category']),
      version: _mStr(map['version']).isEmpty ? '1.0.0' : _mStr(map['version']),
      hash: _mStr(map['hash']),
      state: _mStr(map['state']),
      botId: _mStrOrNull(map['botId']),
      skills: summary.containsKey('skills') ? _mInt(summary['skills']) : _mList(map['skills']).length,
      tasks: summary.containsKey('tasks') ? _mInt(summary['tasks']) : _mList(map['taskPresets']).length,
      workdirInit: _mInt(summary['workdirInit']),
      identityPrompt: _mStr(map['identityPrompt']),
      responsibilities: [for (final item in _mList(map['responsibilities'])) if (item is String) item],
      useCases: [for (final item in _mList(map['useCases'])) if (item is String) item],
      examples: [
        for (final row in _mList(map['examples']))
          if (row is Map && _mStr(_mMap(row)['prompt']).isNotEmpty)
            (title: _mStr(_mMap(row)['title']), prompt: _mStr(_mMap(row)['prompt'])),
      ],
      requiredPermissions: [
        for (final item in permissionDetails)
          _mStr(item['label']).isNotEmpty ? _mStr(item['label']) : _mStr(item['id']),
      ].where((item) => item.isNotEmpty).toList(),
      permissionDetails: permissionDetails,
      materials: [for (final row in _mList(map['materials'])) _mMap(row)],
      taskPresets: [for (final row in _mList(map['taskPresets'])) _mMap(row)],
    );
  }

  final String id;
  final String packageId;
  final String? key;
  final String name;
  final String role;
  final String description;
  final String scenario;
  final String category;
  final String version;
  final String hash;
  final String state;
  final String? botId;
  final String scenarioLabel;
  final int skills;
  final int tasks;
  final int workdirInit;
  final String identityPrompt;
  final List<String> responsibilities;
  final List<String> useCases;
  final List<({String title, String prompt})> examples;
  final List<String> requiredPermissions;
  final List<Map<String, dynamic>> permissionDetails;
  final List<Map<String, dynamic>> materials;
  final List<Map<String, dynamic>> taskPresets;

  String get stateLabel => switch (state) {
    'available' => '可使用',
    'installed' || 'present' => '已安装',
    'name-conflict' => '名称冲突',
    _ => state.isEmpty ? '可使用' : state,
  };
  bool get installed => state == 'installed' || state == 'present';
  String get categoryLabel => switch (category) {
    'general' => '通用',
    'office' => '办公',
    'data' => '数据',
    'finance' => '财务',
    'development' => '研发',
    'design' => '设计',
    'sales' => '销售',
    'hr' => '人力',
    _ => category.isEmpty ? '通用' : category,
  };
}

class MarketTeam {
  const MarketTeam({required this.id, required this.name});
  final String id;
  final String name;
}

class MarketAudience {
  const MarketAudience({
    this.teams = const [],
    this.userId = '',
    this.userName = '',
    this.role = '',
    this.botScopes = const [],
  });

  factory MarketAudience.fromJson(Object? json) {
    final map = _mMap(json);
    final user = _mMap(map['user']);
    final capabilities = _mMap(map['capabilities']);
    return MarketAudience(
      teams: [
        for (final row in _mList(map['teams']))
          if (_mStr(_mMap(row)['id']).isNotEmpty)
            MarketTeam(id: _mStr(_mMap(row)['id']), name: _mStr(_mMap(row)['name'])),
      ],
      userId: _mStr(user['id']),
      userName: _mStr(user['name']),
      role: _mStr(user['role']),
      botScopes: [
        for (final item in _mList(capabilities['botScopes']))
          if (item is String) item,
      ],
    );
  }

  final List<MarketTeam> teams;
  final String userId;
  final String userName;
  final String role;
  final List<String> botScopes;

  bool get admin => role == 'admin';
  bool get canPublishEnterprise => botScopes.contains('enterprise');
  bool get canPublishTeam => botScopes.contains('team');
}

class MarketReview {
  const MarketReview({
    required this.id,
    required this.botId,
    this.userName = '',
    this.rating = 0,
    this.content = '',
    this.mine = false,
    this.createdAt,
    this.updatedAt,
  });
  factory MarketReview.fromJson(Object? json) {
    final map = _mMap(json);
    return MarketReview(
      id: _mStr(map['id']),
      botId: _mStr(map['botId']),
      userName: _mStr(map['userName']),
      rating: _mInt(map['rating']),
      content: _mStr(map['content']),
      mine: _mBool(map['mine']),
      createdAt: _marketTime(map['createdAt']),
      updatedAt: _marketTime(map['updatedAt']),
    );
  }
  final String id;
  final String botId;
  final String userName;
  final int rating;
  final String content;
  final bool mine;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  Map<String, dynamic> toJson() => {
    'id': id,
    'botId': botId,
    'userName': userName,
    'rating': rating,
    'content': content,
    'mine': mine,
    if (createdAt != null) 'createdAt': createdAt!.toIso8601String(),
    if (updatedAt != null) 'updatedAt': updatedAt!.toIso8601String(),
  };
}

class MarketReviews {
  const MarketReviews({this.reviews = const [], this.average = 0, this.count = 0});
  factory MarketReviews.fromJson(Object? json) {
    final map = _mMap(json);
    final summary = _mMap(map['summary']);
    return MarketReviews(
      reviews: [for (final row in _mList(map['reviews'])) MarketReview.fromJson(row)],
      average: _mDouble(summary['average']),
      count: _mInt(summary['count']),
    );
  }
  final List<MarketReview> reviews;
  final double average;
  final int count;

  Map<String, dynamic> toJson() => {
    'reviews': [for (final review in reviews) review.toJson()],
    'summary': {'average': average, 'count': count},
  };
}

class MarketInstall {
  const MarketInstall({
    required this.id,
    required this.scope,
    this.sourceKind = '',
    this.source = const {},
    this.teamId,
    this.ownerId = '',
    this.ownerName = '',
    this.maintainerId = '',
    this.maintainerName = '',
    this.executionUserId = '',
    this.name = '',
    this.title = '',
    this.description = '',
    this.role = '',
    this.status = 'active',
    this.permissions = const {},
    this.grants = const [],
    this.updatedAt,
  });

  factory MarketInstall.fromJson(Object? json) {
    final map = _mMap(json);
    return MarketInstall(
      id: _mStr(map['id']),
      scope: _mStr(map['scope']).isEmpty ? 'personal' : _mStr(map['scope']),
      sourceKind: _mStr(map['sourceKind']),
      source: _mMap(map['source']),
      teamId: _mStrOrNull(map['teamId']),
      ownerId: _mStr(map['ownerId']),
      ownerName: _mStr(map['ownerName']),
      maintainerId: _mStr(map['maintainerId']),
      maintainerName: _mStr(map['maintainerName']),
      executionUserId: _mStr(map['executionUserId']),
      name: _mStr(map['name']),
      title: _mStr(map['title']),
      description: _mStr(map['description']),
      role: _mStr(map['role']),
      status: _mStr(map['status']).isEmpty ? 'active' : _mStr(map['status']),
      permissions: {
        for (final entry in _mMap(map['permissions']).entries) entry.key: _mBool(entry.value),
      },
      grants: [for (final row in _mList(map['grants'])) _mMap(row)],
      updatedAt: _marketTime(map['updatedAt']),
    );
  }

  final String id;
  final String scope;
  final String sourceKind;
  final Map<String, dynamic> source;
  final String? teamId;
  final String ownerId;
  final String ownerName;
  final String maintainerId;
  final String maintainerName;
  final String executionUserId;
  final String name;
  final String title;
  final String description;
  final String role;
  final String status;
  final Map<String, bool> permissions;
  final List<Map<String, dynamic>> grants;
  final DateTime? updatedAt;

  bool get teamShared => scope == 'team';
  String get kindLabel => teamShared ? '团队共用' : '个人副本';
  String get displayName => title.trim().isNotEmpty ? title : (name.trim().isNotEmpty ? name : role);
  String get sourceVersion => _mStr(source['version']);
  String get sourcePackageId => _mStr(source['packageId']);
  String get sourceBotId => _mStr(source['botId']);
  String? get statusLabel => switch (status) {
    'active' => '使用中',
    'paused' => '已暂停',
    'withdrawn' => '已撤回',
    'revoked' => '已撤销',
    'disabled' => '已停用',
    _ => status,
  };
  bool get canRun => permissions['canRun'] != false;
  bool get canManage => permissions['canManage'] == true;
  bool get canView => permissions['canView'] != false;

  MarketInstall copyWith({String? status, Map<String, bool>? permissions}) => MarketInstall(
    id: id,
    scope: scope,
    sourceKind: sourceKind,
    source: source,
    teamId: teamId,
    ownerId: ownerId,
    ownerName: ownerName,
    maintainerId: maintainerId,
    maintainerName: maintainerName,
    executionUserId: executionUserId,
    name: name,
    title: title,
    description: description,
    role: role,
    status: status ?? this.status,
    permissions: permissions ?? this.permissions,
    grants: grants,
    updatedAt: updatedAt,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'scope': scope,
    'sourceKind': sourceKind,
    'source': source,
    if (teamId != null) 'teamId': teamId,
    'ownerId': ownerId,
    'ownerName': ownerName,
    'maintainerId': maintainerId,
    'maintainerName': maintainerName,
    'executionUserId': executionUserId,
    'name': name,
    'title': title,
    'description': description,
    'role': role,
    'status': status,
    'permissions': permissions,
    'grants': grants,
    if (updatedAt != null) 'updatedAt': updatedAt!.toIso8601String(),
  };
}

class MarketUseResult {
  const MarketUseResult({required this.install, this.created = false});
  final MarketInstall install;
  final bool created;

  Map<String, dynamic> toJson() => {'install': install.toJson(), 'created': created};
}

class MarketUpdateCheck {
  const MarketUpdateCheck({
    this.available = false,
    this.currentVersion = '',
    this.latestVersion,
    this.sourceStatus,
    this.requiresReauthorization = false,
    this.dismissed = false,
    this.changes = const [],
    this.newPermissions = const [],
    this.raw = const {},
  });

  factory MarketUpdateCheck.fromJson(Object? json) {
    final map = _mMap(json);
    return MarketUpdateCheck(
      available: _mBool(map['available']),
      currentVersion: _mStr(map['currentVersion']),
      latestVersion: _mStrOrNull(map['latestVersion']),
      sourceStatus: _mStrOrNull(map['sourceStatus']),
      requiresReauthorization: _mBool(map['requiresReauthorization']),
      dismissed: _mBool(map['dismissed']),
      changes: [for (final row in _mList(map['changes'])) _mMap(row)],
      newPermissions: [for (final row in _mList(map['newPermissions'])) _mMap(row)],
      raw: map,
    );
  }

  final bool available;
  final String currentVersion;
  final String? latestVersion;
  final String? sourceStatus;
  final bool requiresReauthorization;
  final bool dismissed;
  final List<Map<String, dynamic>> changes;
  final List<Map<String, dynamic>> newPermissions;
  final Map<String, dynamic> raw;

  String get summary => changes.isEmpty
      ? '已是最新版本'
      : changes
            .map((change) => '${_mStr(change['field']).isEmpty ? '内容' : _mStr(change['field'])}：${_mStr(change['kind']).isEmpty ? '更新' : _mStr(change['kind'])}')
            .take(4)
            .join(' · ');
}

class MarketUpgradeResult {
  const MarketUpgradeResult({required this.install, required this.update});
  final MarketInstall install;
  final MarketUpdateCheck update;
}

class MarketPublishOutcome {
  const MarketPublishOutcome({required this.botId, this.version = '', this.status = '', this.bot});
  final String botId;
  final String version;
  final String status;
  final MarketBot? bot;

  Map<String, dynamic> toJson() => {
    'botId': botId,
    'version': version,
    'status': status,
    if (bot != null)
      'bot': {
        'id': bot!.id,
        'title': bot!.title,
        'version': bot!.version,
        'scope': bot!.scopeLabel,
        'status': bot!.status,
      },
  };
}

extension MarketApi on PengbaoCloud {
  Future<MarketReply> _marketCall(String method, String path, {Map<String, Object?>? body}) =>
      _marketSend(this, method, path, body: body);

  /// Whether a capability probe already found the endpoint absent.
  bool marketUnavailable(String capability) => _capsFor(this)[capability] == false;

  Future<MarketAudience> marketAudience() async {
    final reply = await _marketCall('GET', '$_market/audience');
    reply.ensureOk('获取发布范围失败');
    return MarketAudience.fromJson(reply.data);
  }

  Future<List<MarketTemplate>?> marketTemplates({bool force = false}) async {
    final caps = _capsFor(this);
    if (!force && caps['templates'] == false) return null;
    final reply = await _marketCall('GET', '$_market/templates');
    if (reply.missingRoute) {
      caps['templates'] = false;
      return null;
    }
    reply.ensureOk('获取官方模板失败');
    caps['templates'] = true;
    return [for (final row in _mList(reply.map?['templates'])) MarketTemplate.fromJson(row)];
  }

  Future<List<MarketBot>?> marketFavorites({bool force = false}) async {
    final caps = _capsFor(this);
    if (!force && caps['favorites'] == false) return null;
    final reply = await _marketCall('GET', '$_market/favorites');
    if (reply.missingRoute) {
      caps['favorites'] = false;
      return null;
    }
    reply.ensureOk('获取收藏失败');
    caps['favorites'] = true;
    try {
      return [for (final row in _mList(reply.map?['bots'])) MarketBot._(_mMap(row))];
    } on Object {
      throw _invalidBot;
    }
  }

  Future<bool?> setMarketFavorite(String botId, {required bool favorite}) async {
    final caps = _capsFor(this);
    if (caps['favorites'] != true) {
      final probed = await marketFavorites();
      if (probed == null) return null;
    }
    final id = _marketId(botId);
    final reply = await _marketCall(favorite ? 'POST' : 'DELETE', '$_market/$id/favorite', body: favorite ? const {} : null);
    if (reply.missingRoute) {
      caps['favorites'] = false;
      return null;
    }
    reply.ensureOk(favorite ? '收藏失败' : '取消收藏失败');
    return _mBool(reply.map?['favorited']) || favorite;
  }

  Future<MarketReviews?> marketReviews(String botId) async {
    final caps = _capsFor(this);
    if (caps['reviews'] == false) return null;
    final id = _marketId(botId);
    final reply = await _marketCall('GET', '$_market/$id/reviews');
    if (reply.missingRoute) {
      caps['reviews'] = false;
      return null;
    }
    reply.ensureOk('获取评价失败');
    caps['reviews'] = true;
    return MarketReviews.fromJson(reply.data);
  }

  Future<MarketReviews?> submitMarketReview(String botId, {required int rating, String content = ''}) async {
    final caps = _capsFor(this);
    if (caps['reviews'] == false) return null;
    final id = _marketId(botId);
    final reply = await _marketCall('POST', '$_market/$id/reviews', body: {'rating': rating, 'content': content.trim()});
    if (reply.missingRoute) {
      caps['reviews'] = false;
      return null;
    }
    reply.ensureOk('提交评价失败');
    caps['reviews'] = true;
    final map = reply.map ?? const <String, dynamic>{};
    return MarketReviews(
      reviews: map['review'] is Map ? [MarketReview.fromJson(map['review'])] : const [],
      average: _mDouble(_mMap(map['summary'])['average']),
      count: _mInt(_mMap(map['summary'])['count']),
    );
  }

  /// Creates a personal copy or a team-shared instance from a market Bot.
  /// Returns null when the cloud has not deployed the install endpoint yet.
  Future<MarketUseResult?> useMarketBot(
    String botId, {
    String scope = 'personal',
    String? teamId,
    bool acceptPermissions = false,
    String? name,
  }) async {
    final caps = _capsFor(this);
    if (caps['use'] == false) return null;
    final id = _marketId(botId);
    final reply = await _marketCall('POST', '$_market/$id/use', body: {
      'scope': scope,
      if (teamId != null && teamId.isNotEmpty) 'teamId': teamId,
      if (name != null && name.trim().isNotEmpty) 'name': name.trim(),
      'acceptPermissions': acceptPermissions,
    });
    if (reply.missingRoute) {
      caps['use'] = false;
      return null;
    }
    reply.ensureOk('使用 Bot 失败');
    caps['use'] = true;
    final map = reply.map ?? const <String, dynamic>{};
    return MarketUseResult(
      install: MarketInstall.fromJson(map['install'] ?? map),
      created: _mBool(map['created']),
    );
  }

  /// Creates a personal or team-shared copy from an official market template.
  Future<MarketUseResult?> useMarketTemplate(
    String templateId, {
    String scope = 'personal',
    String? teamId,
    bool acceptPermissions = false,
    String? name,
  }) async {
    final caps = _capsFor(this);
    if (caps['templates'] == false) return null;
    final id = _marketId(templateId);
    final reply = await _marketCall('POST', '$_market/templates/$id/use', body: {
      'scope': scope,
      if (teamId != null && teamId.isNotEmpty) 'teamId': teamId,
      if (name != null && name.trim().isNotEmpty) 'name': name.trim(),
      'acceptPermissions': acceptPermissions,
    });
    if (reply.missingRoute) {
      caps['templates'] = false;
      return null;
    }
    reply.ensureOk('使用模板失败');
    caps['templates'] = true;
    final map = reply.map ?? const <String, dynamic>{};
    return MarketUseResult(
      install: MarketInstall.fromJson(map['install'] ?? map),
      created: _mBool(map['created']),
    );
  }

  Future<MarketBot?> withdrawMarketBot(String botId, {String? reason}) async {
    final id = _marketId(botId);
    final reply = await _marketCall('POST', '$_market/$id/withdraw', body: {
      if (reason != null && reason.trim().isNotEmpty) 'reason': reason.trim(),
    });
    reply.ensureOk('撤回发布失败');
    final map = _mMap(reply.map?['bot']);
    try {
      return map.isEmpty ? null : MarketBot._(map);
    } on Object {
      return null;
    }
  }

  Future<List<MarketInstall>?> marketInstalls({String scope = 'all'}) async {
    final caps = _capsFor(this);
    if (caps['installs'] == false) return null;
    final query = Uri.encodeQueryComponent(scope);
    final reply = await _marketCall('GET', '/api/v1/bots/installs?scope=$query');
    if (reply.missingRoute) {
      caps['installs'] = false;
      return null;
    }
    reply.ensureOk('获取已安装 Bot 失败');
    caps['installs'] = true;
    return [for (final row in _mList(reply.map?['installs'])) MarketInstall.fromJson(row)];
  }

  Future<MarketUpdateCheck?> checkMarketInstallUpdate(String installId) async {
    if (_capsFor(this)['installs'] == false) return null;
    final id = _marketId(installId);
    final reply = await _marketCall('GET', '/api/v1/bots/installs/$id/update-check');
    if (reply.missingRoute) {
      _capsFor(this)['installs'] = false;
      return null;
    }
    reply.ensureOk('检查更新失败');
    return MarketUpdateCheck.fromJson(reply.data);
  }

  Future<MarketUpgradeResult?> upgradeMarketInstall(
    String installId, {
    bool acceptNewPermissions = false,
    List<String>? fields,
  }) async {
    if (_capsFor(this)['installs'] == false) return null;
    final id = _marketId(installId);
    final reply = await _marketCall('POST', '/api/v1/bots/installs/$id/upgrade', body: {
      'acceptNewPermissions': acceptNewPermissions,
      'fields': ?fields,
    });
    if (reply.missingRoute) {
      _capsFor(this)['installs'] = false;
      return null;
    }
    reply.ensureOk('更新 Bot 失败');
    final map = reply.map ?? const <String, dynamic>{};
    return MarketUpgradeResult(
      install: MarketInstall.fromJson(map['install'] ?? map),
      update: MarketUpdateCheck.fromJson(map['update'] ?? const <String, dynamic>{}),
    );
  }

  Future<List<MarketBot>> marketManaged({String scope = 'mine'}) async {
    if (!const {'mine', 'all'}.contains(scope)) throw const PengbaoFailure('无效的查看范围');
    final reply = await _marketCall('GET', '$_market/manage?scope=$scope');
    reply.ensureOk('获取已发布 Bot 失败');
    try {
      return [for (final row in _mList(reply.map?['bots'])) MarketBot._(_mMap(row))];
    } on Object {
      throw _invalidBot;
    }
  }

  /// Publishes a `.pengbaobot` package built locally; the server validates the
  /// archive, sha256 and publish safety again.
  Future<MarketPublishOutcome> publishMarketBot({
    required String packageBase64,
    required String packageSha256,
    required String packageId,
    required String version,
    required String scope,
    String? teamId,
    required String title,
    required String descriptionZh,
    String? descriptionEn,
    String? category,
    String? license,
  }) async {
    final reply = await _marketCall('POST', '$_market/publish', body: {
      'package': packageBase64,
      'sha256': packageSha256,
      'packageId': packageId,
      'version': version,
      'scope': scope,
      if (scope == 'team') 'teamId': ?teamId,
      'title': title,
      'descriptionZh': descriptionZh,
      if (descriptionEn != null && descriptionEn.trim().isNotEmpty) 'descriptionEn': descriptionEn.trim(),
      if (category != null && category.isNotEmpty) 'category': category,
      if (license != null && license.trim().isNotEmpty) 'license': license.trim(),
    });
    reply.ensureOk('发布到团队市场失败');
    final map = reply.map ?? const <String, dynamic>{};
    final botMap = _mMap(map['bot']);
    MarketBot? bot;
    try {
      bot = botMap.isEmpty ? null : MarketBot._(botMap);
    } on Object {
      bot = null;
    }
    return MarketPublishOutcome(
      botId: _mStr(botMap['id']).isNotEmpty ? _mStr(botMap['id']) : _mStr(_mMap(map['version'])['botId']),
      version: _mStr(_mMap(map['version'])['version']).isNotEmpty ? _mStr(_mMap(map['version'])['version']) : version,
      status: _mStr(botMap['status']),
      bot: bot,
    );
  }
}
