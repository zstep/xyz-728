// Builds a publishable `.pengbaobot` archive from a confirmed creation draft.
// The manifest mirrors the cloud validator in open-webui
// `utils/desktop_bot_package.py` and never carries personal knowledge, local
// paths or credentials.

import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart' show Archive, ArchiveFile, GZipEncoder, TarEncoder;
import 'package:crypto/crypto.dart' show sha256;

import 'pengbao_work.dart';

const _semver = r'^\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]{1,32})?(?:\+[0-9A-Za-z.-]{1,32})?$';
final _semverRe = RegExp(_semver);
final _packageIdRe = RegExp(r'^[a-z][a-z0-9._-]{2,99}$');

class BuiltBotPackage {
  const BuiltBotPackage({
    required this.bytes,
    required this.sha256Hex,
    required this.packageId,
    required this.version,
    required this.manifest,
    required this.skillPath,
  });

  final Uint8List bytes;
  final String sha256Hex;
  final String packageId;
  final String version;
  final Map<String, dynamic> manifest;
  final String skillPath;

  String get base64 => base64Encode(bytes);
}

String botPackageIdFor(String name) {
  final ascii = name
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
      .replaceAll(RegExp(r'^-+|-+$'), '');
  final stem = ascii.length >= 3 ? ascii.substring(0, ascii.length > 28 ? 28 : ascii.length) : '';
  if (stem.isNotEmpty && RegExp(r'^[a-z][a-z0-9-]{2,}$').hasMatch(stem)) return 'pengbao.mobile.$stem';
  final digest = sha256.convert(utf8.encode(name)).toString().substring(0, 8);
  return 'pengbao.mobile.bot-$digest';
}

String _clip(String text, int max) {
  final runes = text.trim().runes.toList();
  return runes.length <= max ? String.fromCharCodes(runes) : String.fromCharCodes(runes.take(max));
}

String _skillFrontmatterValue(String text) => text.replaceAll(RegExp(r'[\r\n]+'), ' ').trim();

String _categoryFor(String role) {
  if (RegExp(r'经营|财务|退款|售后|营收|利润').hasMatch(role)) return 'finance';
  if (RegExp(r'数据|分析|报表|图表').hasMatch(role)) return 'data';
  if (RegExp(r'汇报|文档|办公|会议').hasMatch(role)) return 'office';
  if (RegExp(r'设计|品牌|创意').hasMatch(role)) return 'design';
  if (RegExp(r'销售|市场|运营').hasMatch(role)) return 'sales';
  if (RegExp(r'研发|开发|代码|测试').hasMatch(role)) return 'development';
  return 'general';
}

/// Builds the gzip-compressed tar package and its sha256. Throws [WorkFailure]
/// when the draft cannot be published safely or misses required fields.
BuiltBotPackage buildBotPackage(
  BotDraft draft, {
  String? packageId,
  String version = '1.0.0',
  String? title,
  String? description,
  String? skillName,
}) {
  final safe = draft.publishable();
  String clean(String text) => sanitizePublishableText(text);
  final safeName = clean(safe.name);
  final name = _clip(safeName.trim().isNotEmpty ? safeName : clean(safe.role), 40);
  final role = _clip(clean(safe.role).trim().isNotEmpty ? clean(safe.role) : '专业助手', 24);
  if (name.isEmpty) throw const WorkFailure('请先为 Bot 填写名称');
  if (!_semverRe.hasMatch(version)) throw const WorkFailure('版本号需为 SemVer（例如 1.0.0）');
  final id = packageId?.trim().isNotEmpty == true ? packageId!.trim() : botPackageIdFor(name);
  if (!_packageIdRe.hasMatch(id)) throw const WorkFailure('包标识需以小写字母开头，可含小写字母、数字、点、短横线和下划线');
  final summary = _clip(
    description?.trim().isNotEmpty == true
        ? clean(description!)
        : (clean(safe.sentence).trim().isNotEmpty ? clean(safe.sentence) : '$name（$role）的处理流程'),
    2000,
  );
  final instructions = _clip(
    clean(safe.instructions).trim().isNotEmpty ? clean(safe.instructions) : clean(buildDraftInstructions(safe)),
    20000,
  );
  if (instructions.isEmpty) throw const WorkFailure('身份说明不能为空');
  final skill = skillName?.trim().isNotEmpty == true ? skillName!.trim() : 'work-method';
  if (!RegExp(r'^[a-z0-9][a-z0-9._-]{0,63}$').hasMatch(skill)) {
    throw const WorkFailure('技能名称无效');
  }
  final skillPath = 'skills/$skill/SKILL.md';
  final skillDescription = _skillFrontmatterValue('$name（$role）的工作方法与边界');
  final skillText = [
    '---',
    'name: $skill',
    'description: $skillDescription',
    '---',
    '',
    '# $name',
    '',
    instructions,
    '',
  ].join('\n');

  final responsibilities = [
    for (final item in safe.responsibilities.map((item) => _clip(clean(item), 200)).where((item) => item.isNotEmpty).take(20)) item,
  ];
  final useCases = [
    for (final item in safe.deliverables.map((item) => _clip(clean(item), 300)).where((item) => item.isNotEmpty).take(20)) item,
  ];
  final examples = <Map<String, String>>[];
  for (final sample in safe.samples) {
    final prompt = _clip(clean(sample.input), 1000);
    if (prompt.isEmpty) continue;
    examples.add({'title': _clip(clean(sample.title).isEmpty ? '试跑样例' : clean(sample.title), 120), 'prompt': prompt, 'output': ''});
    if (examples.length >= 10) break;
  }
  final materials = <Map<String, Object?>>[
    for (final item in safe.knowledge)
      if (item.scope == KnowledgeScope.team && item.kind != 'file' && item.kind != 'folder')
        {'name': _clip(clean(item.title), 120), 'kind': 'knowledge', 'required': false},
    for (final item in safe.materials.map((item) => _clip(clean(item), 120)).where((item) => item.isNotEmpty).take(20))
      {'name': item, 'kind': 'other', 'required': false},
  ];
  final manifest = <String, dynamic>{
    'schemaVersion': 1,
    'id': id,
    'version': version,
    'name': name,
    'role': role,
    'description': summary,
    'identityPrompt': instructions,
    'recommendedModel': <String, String>{},
    'skills': [
      {'name': skill, 'path': skillPath, 'description': skillDescription},
    ],
    'connectors': <Object?>[],
    'tasks': <Object?>[],
    'workdirInit': <Object?>[],
    'minDesktopVersion': '0.0.0',
    'license': 'Internal',
    'category': _categoryFor(role),
    'scenario': 'work',
    if (responsibilities.isNotEmpty) 'responsibilities': responsibilities,
    if (useCases.isNotEmpty) 'useCases': useCases,
    if (examples.isNotEmpty) 'examples': examples,
    if (materials.isNotEmpty) 'materials': materials,
    'requiredPermissions': [
      {
        'id': 'approval-required',
        'label': '对外写入需审批',
        'reason': '修改网页、对外发布或写入业务系统前必须由用户确认',
        'required': true,
      },
    ],
  };

  // Fail locally before uploading if anything sensitive slipped into the draft.
  final manifestFinding = publishSafetyFinding(manifest);
  if (manifestFinding != null) {
    throw const WorkFailure('草稿包含不允许发布的本地路径、凭据或私人内容，请修改后再发布');
  }
  if (publishSafetyFinding(skillText) != null) {
    throw const WorkFailure('草稿包含不允许发布的本地路径、凭据或私人内容，请修改后再发布');
  }

  final archive = Archive()
    ..addFile(ArchiveFile.bytes('package/bot.json', utf8.encode(const JsonEncoder.withIndent('  ').convert(manifest))))
    ..addFile(ArchiveFile.bytes('package/$skillPath', utf8.encode(skillText)));
  final bytes = GZipEncoder().encodeBytes(TarEncoder().encodeBytes(archive));
  return BuiltBotPackage(
    bytes: bytes,
    sha256Hex: sha256.convert(bytes).toString(),
    packageId: id,
    version: version,
    manifest: manifest,
    skillPath: skillPath,
  );
}
