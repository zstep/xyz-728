import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:dsh_app/update/update_http.dart';
import 'package:dsh_app/workshop/workshop_http.dart';
import 'package:dsh_app/workshop/workshop_models.dart';
import 'package:flutter_test/flutter_test.dart';

final workshopTestOrigin = Uri.parse('https://workshop.example');
final workshopTestAccount = Uri.parse('https://github.com');
const workshopTestId = '0123456789abcdef0123456789abcdef';
const workshopTestDate = '2026-11-11T00:00:00.000Z';

Matcher workshopError(String code, {bool? unknown}) => throwsA(
  isA<WorkshopException>()
      .having((e) => e.code, 'code', code)
      .having((e) => e.resultUnknown, 'resultUnknown', unknown ?? anything),
);

Map<String, Object?> workshopMeta({
  String kind = 'pet',
  String id = 'cat',
  String version = '1.0.0',
  String minApp = '1.0.0',
  List<int> bytes = const [1, 2, 3, 4],
}) => {
  'kind': kind,
  'id': id,
  'version': version,
  'minApp': minApp,
  'title': {'zh': '小猫', 'en': 'Cat'},
  'author': 'Author',
  'license': 'CC0-1.0',
  'source': 'https://source.example/cat',
  'sha256': sha256.convert(bytes).toString(),
  'size': bytes.length,
  'rightsConfirmed': true,
};

Map<String, Object?> workshopEntryJson({Map<String, Object?>? metadata, List<String> blocked = const []}) {
  final m = metadata ?? workshopMeta();
  return {
    ...m,
    'url': '/market/workshop/${m['kind']}/${m['id']}/${m['version']}/${m['sha256']}.zip',
    'blockedVersions': blocked,
  };
}

Map<String, Object?> workshopCatalogJson({
  List<Object?>? entries,
  List<Object?> withdrawn = const [],
  bool uploads = true,
  bool companion = true,
  String at = workshopTestDate,
}) => {
  'schema': 1,
  'generatedAt': at,
  'features': {'uploads': uploads, 'companion': companion},
  'entries': entries ?? [workshopEntryJson()],
  'withdrawn': withdrawn,
};

Map<String, Object?> workshopCaps({
  bool uploads = true,
  bool companion = true,
  String? account,
  String? clientId = 'test-client-id',
}) => {
  'schema': 1,
  'features': {'uploads': uploads, 'companion': companion},
  'kinds': ['pet', 'companion', 'theme'],
  'licenses': workshopLicenses.toList(),
  'account': {'origin': account ?? workshopTestAccount.toString(), 'clientId': clientId},
  'maxMocVersion': 6,
  'limits': {
    'archiveBytes': workshopArchiveBytes,
    'expandedBytes': workshopExpandedBytes,
    'companionMemberBytes': 32 * 1024 * 1024,
    'companionEntries': 1000,
    'petEntries': 256,
  },
};

Map<String, Object?> workshopSubmissionJson({
  String id = workshopTestId,
  String status = 'draft',
  Map<String, Object?>? metadata,
}) => {
  'submissionId': id,
  'owner': {'accountOrigin': workshopTestAccount.toString(), 'accountId': 42, 'username': 'author'},
  'metadata': metadata ?? workshopMeta(),
  'status': status,
  'createdAt': workshopTestDate,
  'updatedAt': workshopTestDate,
  if (status == 'rejected' || status == 'approved')
    'review': {
      'at': workshopTestDate,
      'decision': status == 'approved' ? 'approve' : 'reject',
      'reason': 'review reason',
    },
  if (status == 'withdrawn') 'withdrawal': {'at': workshopTestDate, 'reason': 'author withdrew'},
};

typedef WorkshopTestRoute = FutureOr<UpdateHttpResponse> Function(
  String method,
  Uri url,
  Map<String, String> headers,
  List<int>? body,
);

class FakeWorkshopHttp extends WorkshopHttp {
  FakeWorkshopHttp(this.route);
  WorkshopTestRoute route;
  final requests = <({String method, Uri url, Map<String, String> headers, List<int>? body})>[];
  @override
  Future<UpdateHttpResponse> request(
    String method,
    Uri url, {
    Map<String, String> headers = const {},
    List<int>? body,
    Duration timeout = const Duration(seconds: 30),
  }) async {
    requests.add((method: method, url: url, headers: Map.of(headers), body: body == null ? null : List.of(body)));
    return route(method, url, headers, body);
  }
}

UpdateHttpResponse workshopJsonResponse(Object? json, {int status = 200, Map<String, String> headers = const {}}) {
  final bytes = utf8.encode(jsonEncode(json));
  return UpdateHttpResponse(status: status, contentLength: bytes.length, headers: headers, body: Stream.value(bytes));
}

Uint8List workshopPng([int width = 32, int height = 16]) {
  // A transparent RGBA PNG (8-bit, colour type 6), generated with dart:io's zlib.
  final raw = <int>[];
  for (var y = 0; y < height; y++) {
    raw.add(0);
    for (var x = 0; x < width; x++) {
      final hit = x == 0 && y == 0;
      raw.addAll([hit ? 224 : 0, hit ? 48 : 0, hit ? 32 : 0, 255]);
    }
  }
  List<int> chunk(String type, List<int> data) {
    final out = <int>[];
    final len = data.length;
    out.addAll([(len >> 24) & 255, (len >> 16) & 255, (len >> 8) & 255, len & 255]);
    final body = [...type.codeUnits, ...data];
    out.addAll(body);
    var crc = 0xffffffff;
    for (final b in body) {
      crc ^= b;
      for (var i = 0; i < 8; i++) {
        crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xedb88320 : crc >> 1;
      }
    }
    final c = crc ^ 0xffffffff;
    out.addAll([(c >> 24) & 255, (c >> 16) & 255, (c >> 8) & 255, c & 255]);
    return out;
  }
  final ihdr = <int>[
    (width >> 24) & 255, (width >> 16) & 255, (width >> 8) & 255, width & 255,
    (height >> 24) & 255, (height >> 16) & 255, (height >> 8) & 255, height & 255,
    8, 6, 0, 0, 0,
  ];
  final z = ZLibEncoder().encode(raw);
  return Uint8List.fromList([
    137, 80, 78, 71, 13, 10, 26, 10,
    ...chunk('IHDR', ihdr),
    ...chunk('IDAT', z),
    ...chunk('IEND', const []),
  ]);
}

Map<String, Object?> workshopPet({String id = 'cat'}) => {
  'schema': 1,
  'id': id,
  'name': 'Cat',
  'author': 'Author',
  'license': 'CC0-1.0',
  'source': 'https://source.example/cat',
  'canvas': {'w': 16, 'h': 16},
  'contentBox': {'x': 0, 'y': 0, 'w': 16, 'h': 16},
  'animations': {
    'idle': {
      'sheet': 'idle.png',
      'frameW': 16,
      'frameH': 16,
      'cols': 2,
      'box': {'x': 0, 'y': 0, 'w': 16, 'h': 16},
      'frames': [
        {'i': 0, 'ms': 200},
        {'i': 1, 'ms': 300},
      ],
    },
  },
  'states': {
    'idle': ['idle'],
  },
};

Map<String, List<int>> workshopRuntime() => {
  'runtime/live2dcubismcore.min.js': utf8.encode('test core'),
  'runtime/cubism-framework.js': utf8.encode('test framework'),
  'runtime/shaders/test.vert': utf8.encode('test shader'),
};

Map<String, List<int>> workshopCharacter({String name = 'Private name', int moc = 6}) => {
  'character/character.json': utf8.encode(
    jsonEncode({
      'schema': 1,
      'name': name,
      'persona': 'PRIVATE_PERSONA',
      'model': 'm.model3.json',
      'author': 'Author',
      'license': 'CC0-1.0',
      'source': 'https://source.example/cat',
      'apiKey': 'PRIVATE_CHARACTER_KEY',
      'tail': ['ParamTail'],
      'framing': {'zoom': 1.2, 'y': 0, 'key': 'PRIVATE_FRAMING_KEY'},
    }),
  ),
  'character/m.model3.json': utf8.encode(
    jsonEncode({
      'Version': 3,
      'FileReferences': {
        'Moc': 'm.moc3',
        'Textures': ['texture.png'],
        'Motions': {
          'Idle': [
            {'File': 'idle.motion3.json', 'Sound': 'voice.wav'},
          ],
        },
        'key': 'PRIVATE_REF_KEY',
      },
      'custom': {'key': 'PRIVATE_MODEL_KEY'},
    }),
  ),
  'character/m.moc3': [...ascii.encode('MOC3'), moc, ...List.filled(32, 0)],
  'character/texture.png': workshopPng(1, 1),
  'character/idle.motion3.json': utf8.encode(
    jsonEncode({
      'Version': 3,
      'Meta': {'Duration': 1.0, 'Fps': 30, 'Loop': true, 'CurveCount': 0, 'TotalSegmentCount': 0, 'TotalPointCount': 0},
      'Curves': [],
      'UserData': [
        {'Time': 0, 'Value': 'PRIVATE_EVENT'},
      ],
      'apiKey': 'PRIVATE_MOTION_KEY',
    }),
  ),
  'character/voice.wav': utf8.encode('PRIVATE_AUDIO'),
  'character/notes.json': utf8.encode('{"apiKey":"PRIVATE_NOTES"}'),
  'character/LICENSE.txt': utf8.encode('Public licence text'),
};

File workshopZip(Directory directory, Map<String, List<int>> files) {
  final archive = Archive();
  files.forEach((name, bytes) => archive.add(ArchiveFile.bytes(name, bytes)));
  return File('${directory.path}/input-${DateTime.now().microsecondsSinceEpoch}.zip')
    ..writeAsBytesSync(ZipEncoder().encode(archive));
}

Map<String, Uint8List> workshopUnzip(File file) {
  final archive = ZipDecoder().decodeBytes(file.readAsBytesSync());
  return {
    for (final member in archive.files)
      if (member.isFile)
        member.name: (() {
          final output = OutputMemoryStream();
          member.writeContent(output);
          return output.getBytes();
        })(),
  };
}
