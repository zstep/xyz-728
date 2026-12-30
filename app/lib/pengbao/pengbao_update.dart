import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../update/downloader.dart';
import '../update/installer.dart';
import '../update/release.dart' show ApkFlavor;
import '../update/update_config.dart' show DownloadUrl;
import '../update/update_http.dart';

/// Origin of the Pengbao site that serves the Android download catalog and
/// APKs. Tests and staging builds override it with `PENGBAO_SITE_ORIGIN`.
const pengbaoUpdateOrigin = String.fromEnvironment(
  'PENGBAO_SITE_ORIGIN',
  defaultValue: 'https://pengbao.ecombus.net',
);
const pengbaoAndroidDownloadsPath = '/api/mobile/android/downloads';

final _fileName = RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]*\.apk$');
final _sha256 = RegExp(r'^[0-9a-fA-F]{64}$');

/// Why a check, download or install stopped.
enum PengbaoUpdateProblem { network, unavailable, checksum, storage, permission, invalid, installer }

enum PengbaoUpdatePhase { idle, checking, upToDate, available, downloading, verifying, ready, needsPermission, installing, installed, failed }

class PengbaoAndroidArtifact {
  const PengbaoAndroidArtifact({
    required this.id,
    required this.filename,
    required this.size,
    required this.sha256,
    required this.versionCode,
    required this.url,
  });

  final String id;
  final String filename;
  final int size;
  final String sha256;
  final int versionCode;
  final Uri url;

  /// Parses one catalog platform entry; null on anything unsafe or incomplete.
  static PengbaoAndroidArtifact? tryParse(Object? raw, Uri origin, {int? fallbackVersionCode}) {
    if (raw is! Map) return null;
    final json = Map<String, dynamic>.from(raw);
    final id = json['id'];
    final filename = json['filename'];
    final size = json['size'];
    final digest = json['sha256'];
    final versionCode = json['versionCode'] ?? fallbackVersionCode;
    final downloadUrl = json['downloadUrl'];
    if (id is! String || id.isEmpty || filename is! String || !_fileName.hasMatch(filename)) return null;
    if (size is! int || size <= 0) return null;
    if (digest is! String || !_sha256.hasMatch(digest)) return null;
    if (versionCode is! int || versionCode <= 0) return null;
    if (downloadUrl is! String || downloadUrl.isEmpty) return null;
    final resolved = origin.resolve(downloadUrl);
    if (resolved.scheme != origin.scheme || resolved.host != origin.host || resolved.port != origin.port) return null;
    if (resolved.path != '$pengbaoAndroidDownloadsPath/$filename') return null;
    return PengbaoAndroidArtifact(
      id: id,
      filename: filename,
      size: size,
      sha256: digest.toLowerCase(),
      versionCode: versionCode,
      url: resolved,
    );
  }
}

class PengbaoAndroidRelease {
  const PengbaoAndroidRelease({
    required this.version,
    required this.versionCode,
    required this.platforms,
    this.releasedAt,
    this.note,
  });

  final String version;
  final int versionCode;
  final DateTime? releasedAt;
  final String? note;
  final List<PengbaoAndroidArtifact> platforms;

  static PengbaoAndroidRelease? tryParse(Object? raw, Uri origin) {
    if (raw is! Map) return null;
    final json = Map<String, dynamic>.from(raw);
    final version = json['version'];
    final versionCode = json['versionCode'];
    final platformsRaw = json['platforms'];
    if (version is! String || version.isEmpty || platformsRaw is! List) return null;
    final platforms = <PengbaoAndroidArtifact>[
      for (final entry in platformsRaw)
        ?PengbaoAndroidArtifact.tryParse(entry, origin, fallbackVersionCode: versionCode is int ? versionCode : null),
    ];
    if (versionCode is! int || versionCode <= 0) return null;
    if (platformsRaw.isNotEmpty && platforms.isEmpty) return null;
    final releasedAt = json['releasedAt'];
    final note = json['note'];
    return PengbaoAndroidRelease(
      version: version,
      versionCode: versionCode,
      releasedAt: releasedAt is String ? DateTime.tryParse(releasedAt) : null,
      note: note is String && note.trim().isNotEmpty ? note.trim() : null,
      platforms: platforms,
    );
  }

  /// The artifact this phone can install; never picks a build for another ABI.
  PengbaoAndroidArtifact? artifactForAbi(String? abi) {
    final wanted = switch (ApkFlavor.fromAbi(abi)) {
      ApkFlavor.arm64 => 'android-arm64',
      ApkFlavor.x64 => 'android-x64',
      null => null,
    };
    if (wanted == null) return null;
    return platforms.where((artifact) => artifact.id == wanted).firstOrNull;
  }
}

sealed class PengbaoUpdateCheckResult {
  const PengbaoUpdateCheckResult();
}

final class PengbaoUpdateAvailable extends PengbaoUpdateCheckResult {
  const PengbaoUpdateAvailable(this.release, this.artifact);
  final PengbaoAndroidRelease release;
  final PengbaoAndroidArtifact artifact;
}

final class PengbaoUpdateLatest extends PengbaoUpdateCheckResult {
  const PengbaoUpdateLatest([this.release]);
  final PengbaoAndroidRelease? release;
}

final class PengbaoUpdateFailed extends PengbaoUpdateCheckResult {
  const PengbaoUpdateFailed(this.problem);
  final PengbaoUpdateProblem problem;
}

class PengbaoAndroidUpdateFeed {
  PengbaoAndroidUpdateFeed({
    UpdateHttp? http,
    Uri? origin,
    this.timeout = const Duration(seconds: 12),
  }) : _http = http ?? IoUpdateHttp(),
       origin = origin ?? Uri.parse(pengbaoUpdateOrigin);

  final UpdateHttp _http;
  final Uri origin;
  final Duration timeout;

  Uri get endpoint => origin.resolve(pengbaoAndroidDownloadsPath);

  Future<PengbaoUpdateCheckResult> check({String? abi, int? installedVersionCode}) async {
    final UpdateHttpResponse response;
    try {
      response = await _http.get(
        endpoint,
        headers: const {'accept': 'application/json', 'cache-control': 'no-cache'},
        timeout: timeout,
      );
    } on Object {
      return const PengbaoUpdateFailed(PengbaoUpdateProblem.network);
    }
    if (response.status != HttpStatus.ok) {
      await response.discard();
      return PengbaoUpdateFailed(
        response.status >= 500 ? PengbaoUpdateProblem.network : PengbaoUpdateProblem.unavailable,
      );
    }
    final String body;
    try {
      body = await response.text(timeout: timeout);
    } on Object {
      return const PengbaoUpdateFailed(PengbaoUpdateProblem.network);
    }
    final Object? json;
    try {
      json = jsonDecode(body);
    } on FormatException {
      return const PengbaoUpdateFailed(PengbaoUpdateProblem.unavailable);
    }
    if (json is! Map || json['available'] == false) return const PengbaoUpdateLatest();
    final release = PengbaoAndroidRelease.tryParse(json, origin);
    if (release == null) return const PengbaoUpdateFailed(PengbaoUpdateProblem.unavailable);
    final artifact = release.artifactForAbi(abi);
    if (artifact == null) return PengbaoUpdateLatest(release);
    if (installedVersionCode == null || artifact.versionCode <= installedVersionCode) {
      return PengbaoUpdateLatest(release);
    }
    return PengbaoUpdateAvailable(release, artifact);
  }
}

/// Checks the Pengbao Android catalog, downloads the signed update into the
/// app cache, verifies size + SHA-256 + package/signer, then hands it to the
/// native PackageInstaller session (`dsh/update`), falling back to the system
/// installer over the app's FileProvider when the session can't run.
class PengbaoUpdateController extends ChangeNotifier {
  PengbaoUpdateController({
    UpdateHttp? http,
    UpdateInstaller? installer,
    Future<Directory> Function()? directory,
    Uri? origin,
    Sha256Hasher? hasher,
    bool enabled = true,
  }) : this._(
         http ?? IoUpdateHttp(),
         installer ?? const ChannelUpdateInstaller(),
         directory,
         origin,
         hasher,
         enabled,
       );

  PengbaoUpdateController._(
    UpdateHttp http,
    this._installer,
    Future<Directory> Function()? directory,
    Uri? origin,
    this._hasher,
    this.enabled,
  ) : _http = http,
      _feed = PengbaoAndroidUpdateFeed(http: http, origin: origin),
      _directory = directory ?? (() async => Directory('${(await getTemporaryDirectory()).path}/updates'));

  factory PengbaoUpdateController.disabled() => PengbaoUpdateController(enabled: false);

  final bool enabled;
  final UpdateHttp _http;
  final PengbaoAndroidUpdateFeed _feed;
  final UpdateInstaller _installer;
  final Future<Directory> Function() _directory;
  final Sha256Hasher? _hasher;

  PengbaoAndroidRelease? _release;
  PengbaoAndroidArtifact? _artifact;
  PengbaoUpdatePhase _phase = PengbaoUpdatePhase.idle;
  PengbaoUpdateProblem? _problem;
  double? _progress;
  int? _installedVersionCode;
  String? _installedVersionName;
  String? _message;
  CancelToken? _cancel;
  bool _checking = false;
  bool _dismissed = false;
  bool _disposed = false;
  int _downloadRun = 0;

  PengbaoAndroidRelease? get release => _release;
  PengbaoAndroidArtifact? get artifact => _artifact;
  PengbaoUpdatePhase get phase => _phase;
  PengbaoUpdateProblem? get problem => _problem;
  double? get progress => _progress;
  int? get installedVersionCode => _installedVersionCode;
  String? get installedVersionName => _installedVersionName;
  String? get message => _message;
  bool get busy =>
      _phase == PengbaoUpdatePhase.downloading ||
      _phase == PengbaoUpdatePhase.verifying ||
      _phase == PengbaoUpdatePhase.installing;
  bool get hasUpdate => _release != null && _artifact != null;
  bool get bannerVisible => hasUpdate && !_dismissed;

  void dismiss() {
    if (_dismissed) return;
    _dismissed = true;
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  void _set({
    PengbaoUpdatePhase? phase,
    PengbaoUpdateProblem? Function()? problem,
    double? Function()? progress,
    String? Function()? message,
  }) {
    if (_disposed) return;
    if (phase != null) _phase = phase;
    if (problem != null) _problem = problem();
    if (progress != null) _progress = progress();
    if (message != null) _message = message();
    notifyListeners();
  }

  Future<bool> check({bool manual = false}) async {
    if (!enabled) {
      if (manual) {
        _set(phase: PengbaoUpdatePhase.failed, problem: () => PengbaoUpdateProblem.unavailable, message: () => '当前平台不支持应用内更新');
      }
      return false;
    }
    if (_checking || busy) return hasUpdate;
    _checking = true;
    _set(
      phase: PengbaoUpdatePhase.checking,
      problem: () => null,
      progress: () => null,
      message: () => null,
    );
    try {
      final InstalledApp app;
      try {
        app = await _installer.installedApp();
      } on Object {
        _set(phase: PengbaoUpdatePhase.failed, problem: () => PengbaoUpdateProblem.unavailable, message: () => _problemText(PengbaoUpdateProblem.unavailable));
        return false;
      }
      _installedVersionCode = app.versionCode;
      _installedVersionName = app.versionName;
      final result = await _feed.check(abi: app.androidAbi ?? app.abi, installedVersionCode: app.versionCode);
      switch (result) {
        case PengbaoUpdateAvailable(:final release, :final artifact):
          _release = release;
          _artifact = artifact;
          _dismissed = false;
          _set(phase: PengbaoUpdatePhase.available, message: () => null);
          return true;
        case PengbaoUpdateLatest(:final release):
          _release = release;
          _artifact = null;
          // The session install replaces this process before its result reaches Dart, so
          // the verified package is cleared here on the next launch instead.
          await _deleteInstalledCache(release?.artifactForAbi(app.androidAbi ?? app.abi), app.versionCode);
          _set(phase: PengbaoUpdatePhase.upToDate, message: () => '已是最新版本');
          return false;
        case PengbaoUpdateFailed(:final problem):
          _set(phase: PengbaoUpdatePhase.failed, problem: () => problem, message: () => _problemText(problem));
          return false;
      }
    } finally {
      _checking = false;
    }
  }

  Future<void> install() async {
    if (!enabled || busy) return;
    final artifact = _artifact;
    if (artifact == null) return;
    final run = ++_downloadRun;
    _set(
      phase: PengbaoUpdatePhase.downloading,
      problem: () => null,
      progress: () => 0,
      message: () => null,
    );
    final cancel = _cancel = CancelToken();
    try {
      final directory = await _directory();
      final downloader = ApkDownloader(http: _http, directory: directory, hasher: _hasher ?? sha256OfFile);
      final outcome = await downloader.download(
        fileName: artifact.filename,
        sha256: artifact.sha256,
        urls: [DownloadUrl(artifact.url, mirrorId: null, label: artifact.url.host)],
        expectedSize: artifact.size,
        onProgress: (progress) {
          if (run != _downloadRun) return;
          final ratio = progress.total == null || progress.total == 0
              ? null
              : (progress.received / progress.total!).clamp(0.0, 1.0);
          _set(phase: PengbaoUpdatePhase.downloading, progress: () => ratio);
        },
        onVerifying: () {
          if (run != _downloadRun) return;
          _set(phase: PengbaoUpdatePhase.verifying);
        },
        cancel: cancel,
      );
      if (run != _downloadRun) return;
      switch (outcome) {
        case DownloadCancelled():
          _set(phase: PengbaoUpdatePhase.available, progress: () => null, message: () => '已取消下载');
          return;
        case DownloadFailed(:final failure):
          final problem = switch (failure) {
            DownloadFailure.network => PengbaoUpdateProblem.network,
            DownloadFailure.unavailable => PengbaoUpdateProblem.unavailable,
            DownloadFailure.checksum => PengbaoUpdateProblem.checksum,
            DownloadFailure.storage => PengbaoUpdateProblem.storage,
          };
          _set(phase: PengbaoUpdatePhase.failed, problem: () => problem, progress: () => null, message: () => _problemText(problem));
          return;
        case DownloadDone(:final file):
          await _installVerified(file, artifact, run);
      }
    } on Object {
      if (run == _downloadRun) {
        _set(phase: PengbaoUpdatePhase.failed, problem: () => PengbaoUpdateProblem.installer, progress: () => null, message: () => _problemText(PengbaoUpdateProblem.installer));
      }
    } finally {
      if (identical(_cancel, cancel)) _cancel = null;
    }
  }

  Future<void> _installVerified(File file, PengbaoAndroidArtifact artifact, int run) async {
    if (run != _downloadRun) return;
    ApkInspection inspection;
    try {
      inspection = await _installer.inspect(file.path);
    } on Object {
      inspection = const ApkInspection(valid: false, samePackage: false);
    }
    if (run != _downloadRun) return;
    final wrong = !inspection.valid ||
        !inspection.samePackage ||
        inspection.signatureMatches == false ||
        (inspection.versionCode != null && inspection.versionCode != artifact.versionCode) ||
        (inspection.packageName != null && inspection.packageName != 'net.ecombus.pengbao');
    if (wrong) {
      await _deleteQuietly(file);
      _set(phase: PengbaoUpdatePhase.failed, problem: () => PengbaoUpdateProblem.invalid, progress: () => null, message: () => _problemText(PengbaoUpdateProblem.invalid));
      return;
    }
    bool allowed;
    try {
      allowed = await _installer.canRequestInstalls();
    } on Object {
      allowed = false;
    }
    if (run != _downloadRun) return;
    if (!allowed) {
      try {
        await _installer.openInstallPermission();
      } on Object {
        // The person can still turn it on in system settings.
      }
      if (run != _downloadRun) return;
      _set(phase: PengbaoUpdatePhase.needsPermission, problem: () => PengbaoUpdateProblem.permission, progress: () => null, message: () => _problemText(PengbaoUpdateProblem.permission));
      return;
    }
    _set(phase: PengbaoUpdatePhase.installing, progress: () => null, message: () => '请在系统弹窗中确认安装');
    InstallResult? session;
    try {
      session = await _installer.install(file.path);
    } on Object {
      // No session installer on this build/channel: try the system installer below.
      session = null;
    }
    if (run != _downloadRun) return;
    if (session != null) {
      switch (session.status) {
        case InstallStatus.success:
          // The system normally replaces this process before returning; if it doesn't,
          // the package is installed and the cache copy is no longer needed.
          await _deleteQuietly(file);
          if (run != _downloadRun) return;
          _installedVersionCode = artifact.versionCode;
          _installedVersionName = inspection.versionName ?? _installedVersionName;
          _dismissed = true;
          _set(phase: PengbaoUpdatePhase.installed, message: () => '安装完成，请重新打开应用');
          return;
        case InstallStatus.aborted:
          _set(phase: PengbaoUpdatePhase.ready, message: () => '已取消安装，可重试');
          return;
        case InstallStatus.signature:
          await _deleteQuietly(file);
          if (run != _downloadRun) return;
          _set(phase: PengbaoUpdatePhase.failed, problem: () => PengbaoUpdateProblem.invalid, message: () => '安装包签名不一致，无法安装');
          return;
        case InstallStatus.downgrade:
          await _deleteQuietly(file);
          if (run != _downloadRun) return;
          _set(phase: PengbaoUpdatePhase.failed, problem: () => PengbaoUpdateProblem.invalid, message: () => '安装包版本低于当前版本，无法安装');
          return;
        case InstallStatus.incompatible:
          await _deleteQuietly(file);
          if (run != _downloadRun) return;
          _set(phase: PengbaoUpdatePhase.failed, problem: () => PengbaoUpdateProblem.installer, message: () => '安装包与当前设备不兼容');
          return;
        case InstallStatus.invalid:
          await _deleteQuietly(file);
          if (run != _downloadRun) return;
          _set(phase: PengbaoUpdatePhase.failed, problem: () => PengbaoUpdateProblem.invalid, message: () => '安装包无效，请重试');
          return;
        case InstallStatus.storage:
          _set(phase: PengbaoUpdatePhase.failed, problem: () => PengbaoUpdateProblem.storage, message: () => _problemText(PengbaoUpdateProblem.storage));
          return;
        case InstallStatus.blocked:
          _set(phase: PengbaoUpdatePhase.failed, problem: () => PengbaoUpdateProblem.installer, message: () => '系统安全策略阻止了安装，请检查后重试');
          return;
        case InstallStatus.conflict:
          _set(phase: PengbaoUpdatePhase.failed, problem: () => PengbaoUpdateProblem.installer, message: () => '安装发生冲突，请稍后重试');
          return;
        case InstallStatus.failure:
          // Some OEM builds stop the session before asking; open the system installer instead.
          break;
      }
    }
    bool opened;
    try {
      opened = await _installer.openWithSystemInstaller(file.path);
    } on Object {
      opened = false;
    }
    if (run != _downloadRun) return;
    if (!opened) {
      _set(phase: PengbaoUpdatePhase.failed, problem: () => PengbaoUpdateProblem.installer, message: () => _problemText(PengbaoUpdateProblem.installer));
      return;
    }
    _set(phase: PengbaoUpdatePhase.ready, message: () => '已打开系统安装器，请按提示完成安装');
  }

  Future<void> _deleteInstalledCache(PengbaoAndroidArtifact? artifact, int? installedVersionCode) async {
    if (installedVersionCode == null || artifact == null || artifact.versionCode > installedVersionCode) return;
    try {
      final directory = await _directory();
      await _deleteQuietly(File('${directory.path}/${artifact.filename}'));
      await _deleteQuietly(File('${directory.path}/${artifact.filename}.part'));
    } on Object {
      // Best effort: a stale cache file does not block the next check.
    }
  }

  Future<bool> openInstallPermission() async {
    if (!enabled) return false;
    try {
      return await _installer.openInstallPermission();
    } on Object {
      return false;
    }
  }

  void cancelDownload() {
    _cancel?.cancel();
  }

  static Future<void> _deleteQuietly(File file) async {
    try {
      if (await file.exists()) await file.delete();
    } on FileSystemException {
      // A stale file only forces a fresh download next time.
    }
  }

  String _problemText(PengbaoUpdateProblem problem) => switch (problem) {
    PengbaoUpdateProblem.network => '无法检查更新，请检查网络后重试',
    PengbaoUpdateProblem.unavailable => '暂时无法获取更新信息，请稍后重试',
    PengbaoUpdateProblem.checksum => '安装包校验失败，请重试',
    PengbaoUpdateProblem.storage => '存储空间不足或无法写入缓存',
    PengbaoUpdateProblem.permission => '请在系统设置中允许安装未知应用后重试',
    PengbaoUpdateProblem.invalid => '安装包无效或签名不一致',
    PengbaoUpdateProblem.installer => '无法打开系统安装器',
  };

  @override
  void dispose() {
    _disposed = true;
    _cancel?.cancel();
    super.dispose();
  }
}
