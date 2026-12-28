part of 'pengbao_service.dart';

const _pengbaoDiagnostics = MethodChannel('dsh/diagnostics');
const _pengbaoAppChannel = MethodChannel('dsh/app');

String _trimmed(Object? value) => value is String ? value.trim() : '';

/// The phone's own facts for local Pengbao turns: platform, OS, maker, model
/// and app version, read from the same native diagnostics channel the rest of
/// the app uses. Missing native sides leave only what Dart already knows.
Future<Map<String, String>> readPengbaoDeviceFacts() async {
  Map<Object?, Object?>? raw;
  try {
    raw = await _pengbaoDiagnostics.invokeMapMethod<Object?, Object?>('info');
  } on MissingPluginException {
    // A test host or a build without the diagnostics plugin: use Dart's own facts.
  } on PlatformException {
    // Native facts are best-effort; the current time still answers time questions.
  }
  final device = raw?['device'];
  final app = raw?['app'];
  final d = device is Map ? device : const <Object?, Object?>{};
  final a = app is Map ? app : const <Object?, Object?>{};
  String pick(Map<Object?, Object?> map, String key) => _trimmed(map[key]);
  final nativePlatform = pick(d, 'platform');
  final platform = nativePlatform.isEmpty ? Platform.operatingSystem : nativePlatform;
  var os = pick(d, 'osVersion');
  final android = pick(d, 'android');
  if (os.isEmpty && android.isNotEmpty) os = 'Android $android';
  if (os.isEmpty) {
    final version = Platform.operatingSystemVersion.trim();
    if (version.isNotEmpty) {
      final name = switch (platform) {
        'android' => 'Android',
        'ios' => 'iOS',
        'ohos' => 'HarmonyOS',
        'macos' => 'macOS',
        'windows' => 'Windows',
        'linux' => 'Linux',
        _ => platform,
      };
      os = version.toLowerCase().startsWith(name.toLowerCase()) ? version : '$name $version';
    }
  }
  final maker = pick(d, 'manufacturer');
  final brand = pick(d, 'brand');
  final model = pick(d, 'model');
  final appVersion = pick(a, 'versionName');
  return {
    'platform': platform,
    if (os.isNotEmpty) 'os': os,
    if (maker.isNotEmpty) 'manufacturer': maker,
    if (brand.isNotEmpty) 'brand': brand,
    if (model.isNotEmpty) 'model': model,
    if (appVersion.isNotEmpty) 'app': appVersion,
  };
}

/// The phone's IANA time zone (the same channel the schedule editor reads).
Future<String> readPengbaoTimeZone() async {
  try {
    final id = await _pengbaoAppChannel.invokeMethod<String>('getTimeZoneId');
    final zone = id?.trim() ?? '';
    if (zone.isNotEmpty) return zone;
  } on MissingPluginException {
    // Fall back to the numeric offset Dart reports.
  } on PlatformException {
    // Fall back to the numeric offset Dart reports.
  }
  return _utcOffset(DateTime.now().timeZoneOffset);
}

String _utcOffset(Duration offset) {
  final sign = offset.isNegative ? '-' : '+';
  final minutes = offset.inMinutes.abs();
  String two(int value) => value.toString().padLeft(2, '0');
  return 'UTC$sign${two(minutes ~/ 60)}:${two(minutes % 60)}';
}

/// The system context a local Pengbao turn carries: the model could not read
/// the phone's clock or model before, so every local turn states them.
String pengbaoLocalContext({required DateTime now, required String timeZone, required Map<String, String> device}) {
  const weekdays = ['星期一', '星期二', '星期三', '星期四', '星期五', '星期六', '星期日'];
  String two(int value) => value.toString().padLeft(2, '0');
  final date = '${now.year}-${two(now.month)}-${two(now.day)}';
  final clock = '${two(now.hour)}:${two(now.minute)}:${two(now.second)}';
  final lines = <String>[
    '你是鹏宝 AI 手机端应用中的助手，正在与用户在本机直接对话。',
    '以下本机信息由应用直接读取，回答当前时间、日期、设备型号、平台或系统相关问题时必须以此为准，不要声称没有权限或无法读取。',
    '当前本机时间：$date $clock ${weekdays[now.weekday - 1]}（时区：$timeZone，${_utcOffset(now.timeZoneOffset)}）',
  ];
  final platform = device['platform'] ?? '';
  final os = device['os'] ?? (platform.isEmpty ? '未知' : platform);
  lines.add('设备平台：$os${device['app'] != null ? '；应用版本：${device['app']}' : ''}');
  final maker = device['manufacturer'] ?? '';
  if (maker.isNotEmpty) lines.add('设备厂商：$maker');
  final brand = device['brand'] ?? '';
  if (brand.isNotEmpty && brand != maker) lines.add('设备品牌：$brand');
  final model = device['model'] ?? '';
  lines.add('设备型号：${model.isEmpty ? '未知' : model}');
  return lines.join('\n');
}
