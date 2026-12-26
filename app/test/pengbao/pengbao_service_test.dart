import 'dart:convert';

import 'package:dsh_app/pengbao/pengbao_service.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  test('MFA login creates a renewable session and filters the shared model catalog', () async {
    final paths = <String>[];
    final service = PengbaoService(
      client: MockClient((request) async {
        paths.add(request.url.path);
        expect(request.url.scheme, 'https');
        expect(request.url.host, 'pengbao.ecombus.net');
        switch (request.url.path) {
          case '/api/v1/auths/signin':
            expect(jsonDecode(request.body), {'email': 'person@example.invalid', 'password': 'password'});
            return http.Response(jsonEncode({'challenge_token': 'challenge'}), 200);
          case '/api/v1/auths/mfa/verify':
            expect(jsonDecode(request.body), {'challenge_token': 'challenge', 'code': '123456', 'recovery': false});
            return http.Response(jsonEncode({'token': 'short-lived'}), 200);
          case '/api/v1/auths/sessions':
            expect(request.headers['authorization'], 'Bearer short-lived');
            return http.Response(jsonEncode({'token': 'access', 'refresh_token': 'refresh'}), 200);
          case '/api/v1/models':
            expect(request.headers['authorization'], 'Bearer access');
            return http.Response(
              jsonEncode({
                'data': [
                  {
                    'id': 'text-model',
                    'name': 'Text',
                    'info': {
                      'meta': {
                        'client': {
                          'enabled': true,
                          'types': ['text'],
                        },
                      },
                    },
                  },
                  {
                    'id': 'image-model',
                    'name': 'Image',
                    'info': {
                      'meta': {
                        'client': {
                          'enabled': true,
                          'types': ['image'],
                        },
                      },
                    },
                  },
                  {
                    'id': 'disabled-model',
                    'info': {
                      'meta': {
                        'client': {
                          'enabled': false,
                          'types': ['text'],
                        },
                      },
                    },
                  },
                ],
              }),
              200,
            );
          default:
            fail('Unexpected endpoint');
        }
      }),
    );

    expect(await service.signIn('person@example.invalid', 'password'), isFalse);
    expect(await service.signIn('person@example.invalid', 'password', code: '123456'), isTrue);
    final models = await service.models();
    expect(models.map((model) => model.id), ['text-model']);
    expect(await const FlutterSecureStorage().read(key: 'pengbao.refresh'), 'refresh');
    expect(await const FlutterSecureStorage().read(key: 'pengbao.access'), isNull);
    expect(paths, ['/api/v1/auths/signin', '/api/v1/auths/mfa/verify', '/api/v1/auths/sessions', '/api/v1/models']);
  });

  test('streaming chat stays on Pengbao and surfaces quota errors', () async {
    final service = PengbaoService(
      client: MockClient((request) async {
        expect(request.url.origin, 'https://pengbao.ecombus.net');
        expect(request.url.path, '/api/v1/chat/completions');
        expect(request.followRedirects, isFalse);
        return http.Response(jsonEncode({'detail': 'insufficient_user_quota'}), 402);
      }),
    );
    // The service has no public token setter. Exercise the unauthenticated server
    // error path by restoring an empty credential store and checking the stable status.
    await service.restore();
    await expectLater(
      service.chat('model', const []),
      emitsError(isA<PengbaoFailure>().having((error) => error.quotaEmpty, 'quotaEmpty', isTrue)),
    );
  });

  test('expired access credentials rotate once and retry against Pengbao', () async {
    var modelRequests = 0;
    final authHeaders = <String?>[];
    final service = PengbaoService(
      client: MockClient((request) async {
        switch (request.url.path) {
          case '/api/v1/auths/signin':
            return http.Response(jsonEncode({'token': 'short-lived'}), 200);
          case '/api/v1/auths/sessions':
            return http.Response(jsonEncode({'token': 'access-1', 'refresh_token': 'refresh-1'}), 200);
          case '/api/v1/models':
            authHeaders.add(request.headers['authorization']);
            modelRequests++;
            if (modelRequests == 1) return http.Response('{"detail":"expired"}', 401);
            return http.Response(jsonEncode({'data': []}), 200);
          case '/api/v1/auths/sessions/refresh':
            expect(jsonDecode(request.body)['refresh_token'], 'refresh-1');
            return http.Response(jsonEncode({'token': 'access-2', 'refresh_token': 'refresh-2'}), 200);
          default:
            fail('Unexpected endpoint');
        }
      }),
    );

    expect(await service.signIn('person@example.invalid', 'password'), isTrue);
    expect(await service.models(), isEmpty);
    expect(authHeaders, ['Bearer access-1', 'Bearer access-2']);
  });
}
