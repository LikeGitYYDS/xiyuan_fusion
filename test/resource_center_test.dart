import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:pointycastle/asn1.dart';
import 'package:pointycastle/export.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xiyuan_pocket/pages/tools/resource_center_page.dart';
import 'package:xiyuan_pocket/services/resources/resource_client.dart';
import 'package:xiyuan_pocket/services/resources/resource_device.dart';
import 'package:xiyuan_pocket/services/resources/resource_library.dart';
import 'package:xiyuan_pocket/services/resources/resource_models.dart';

const _file = ResourceFile(
  id: 7,
  name: '../高等数学.pdf',
  kind: ResourceKind.exam,
  uploadId: 2,
);
const _payload = '%PDF-1.7\n% resource test\n';

Map<String, Object> _catalog() => {
      'courses': [
        {
          'courseName': '高等数学',
          'bookName': '上册',
          'files': [_file.toJson(), _file.toJson()],
        },
        {
          'courseName': '高等数学',
          'bookName': '下册',
          'files': [
            const ResourceFile(
                    id: 9, name: '积分答案.docx', kind: ResourceKind.answer)
                .toJson(),
          ],
        },
      ],
    };

class _Device extends ResourceDevice {
  String token = 'old';
  int registrations = 0;

  @override
  Future<String?> readToken() async => token;

  @override
  Future<Map<String, String>> registration() async {
    registrations++;
    return {'installation_id': 'synthetic'};
  }

  @override
  Future<void> saveToken(String token) async => this.token = token;
}

class _Transport implements HttpClientAdapter {
  _Transport(this.respond);

  final ResponseBody Function(RequestOptions) respond;

  @override
  Future<ResponseBody> fetch(RequestOptions options,
      Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    await requestStream?.drain<void>();
    return respond(options);
  }

  @override
  void close({bool force = false}) {}
}

ResponseBody _json(Object data, [int status = 200]) => ResponseBody.fromString(
      jsonEncode(data),
      status,
      headers: {
        Headers.contentTypeHeader: ['application/json']
      },
    );

ResourceClient _client(
  ResponseBody Function(RequestOptions) respond, {
  ResourceDevice? device,
}) {
  final dio = Dio()..httpClientAdapter = _Transport(respond);
  return ResourceClient(dio: dio, device: device ?? _Device());
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({'user_username': 'local-student'});
    FlutterSecureStorage.setMockInitialValues({});
  });

  test('registration signs the exact wire fields with the saved device key',
      () async {
    PackageInfo.setMockInitialValues(
      appName: 'test',
      packageName: 'app.test',
      version: '1.1.0',
      buildNumber: '15',
      buildSignature: '',
      installerStore: null,
    );
    const device = ResourceDevice();
    final data = await device.registration();
    final again = await device.registration();
    expect(again['public_key'], data['public_key']);
    expect(again['installation_id'], data['installation_id']);
    expect(
        data.keys,
        unorderedEquals([
          'installation_id',
          'public_key',
          'platform',
          'app_version',
          'created_at',
          'signature',
        ]));

    Uint8List decode(String key) =>
        base64Url.decode(base64Url.normalize(data[key]!));
    final domain = ECDomainParameters('secp256r1');
    final key = ECPublicKey(
        domain.curve.decodePoint(decode('public_key').sublist(26)), domain);
    final sequence =
        ASN1Parser(decode('signature')).nextObject() as ASN1Sequence;
    final signature = ECSignature(
      (sequence.elements![0] as ASN1Integer).integer!,
      (sequence.elements![1] as ASN1Integer).integer!,
    );
    final message = [
      'xiyuan-control-device',
      for (final key in [
        'installation_id',
        'public_key',
        'platform',
        'app_version',
        'created_at'
      ])
        data[key]!,
    ].join('\n');
    final verifier = Signer('SHA-256/ECDSA')
      ..init(false, PublicKeyParameter(key));
    expect(
        verifier.verifySignature(
            Uint8List.fromList(utf8.encode(message)), signature),
        isTrue);
  });

  test('account gate prevents resource identity registration in guest mode',
      () async {
    SharedPreferences.setMockInitialValues({});
    final client =
        _client((_) => throw StateError('Guest sent an HTTP request'));
    await expectLater(client.catalog(), throwsA(isA<ResourceException>()));
  });

  test('401 renews the resource token and does not send academic data',
      () async {
    final device = _Device();
    final calls = <String>[];
    final client = _client((request) {
      expect(request.followRedirects, isFalse);
      final auth = request.headers[HttpHeaders.authorizationHeader];
      calls.add('${request.uri.path} $auth');
      if (request.uri.path.endsWith('/register')) {
        expect(request.data, {'installation_id': 'synthetic'});
        return _json({'token': 'new'});
      }
      return auth == 'Device old' ? _json({}, 401) : _json(_catalog());
    }, device: device);
    expect(await client.catalog(), _catalog());
    expect(calls, [
      '/api/v1/resources Device old',
      '/api/v1/devices/register null',
      '/api/v1/resources Device new',
    ]);
    expect(device.registrations, 1);
  });

  test(
      'successful directory sync preserves book variants and keeps cache on failure',
      () async {
    var offline = false;
    final library = ResourceLibrary(
        client: _client(
      (_) => offline
          ? _json({
              'error': {'message': 'service offline'}
            }, 503)
          : _json(_catalog()),
    ));
    final courses = await library.courses(refresh: true);
    expect(courses.map((course) => course.book), ['上册', '下册']);
    expect(courses.first.files.map((file) => file.id), [7]);
    offline = true;
    await expectLater(
        library.courses(refresh: true), throwsA(isA<ResourceException>()));
    expect(
        (await library.courses()).map((course) => course.book), ['上册', '下册']);
  });

  test(
      'CDN redirect strips device token and preview does not create a download',
      () async {
    final directory = await Directory.systemTemp.createTemp('resource_test_');
    addTearDown(() => directory.delete(recursive: true));
    final modes = <String?>[];
    final client = _client((request) {
      final auth = request.headers[HttpHeaders.authorizationHeader];
      if (request.uri.host == 'con.wxxydouge.icu') {
        expect(auth, 'Device old');
        modes.add(request.uri.queryParameters['mode']);
        return ResponseBody.fromString('', 307, headers: {
          'location': ['https://static.wxxydouge.icu/test.pdf'],
        });
      }
      expect(request.uri.host, 'static.wxxydouge.icu');
      expect(auth, isNull);
      return ResponseBody.fromString(_payload, 200, headers: {
        'content-length': ['${_payload.length}'],
        'content-type': ['application/pdf'],
      });
    });
    final library = ResourceLibrary(
      client: client,
      documents: () async => directory,
      cache: () async => directory,
    );
    final preview = await library.fetch(
      _file,
      '高等数学',
      preview: true,
      cancel: CancelToken(),
      onProgress: (_, __) {},
    );
    expect(await preview.readAsString(), _payload);
    expect(await library.downloads(), isEmpty);
    final saved = await library.fetch(
      _file,
      '高等数学',
      preview: false,
      cancel: CancelToken(),
      onProgress: (_, __) {},
    );
    expect(await saved.readAsString(), _payload);
    expect(modes, ['preview', 'download']);
    expect(ResourceLibrary.safeName(_file), '_高等数学.pdf');
    final records = await library.downloads();
    expect(records.single.path, saved.path);
    await library.remove(records.single);
    expect(await library.downloads(), isEmpty);
  });

  test('truncated download never becomes a cached or recorded file', () async {
    final directory = await Directory.systemTemp.createTemp('resource_test_');
    addTearDown(() => directory.delete(recursive: true));
    final library = ResourceLibrary(
      documents: () async => directory,
      client: _client((_) => ResponseBody.fromString(_payload, 200, headers: {
            'content-length': ['${_payload.length + 100}'],
          })),
    );
    await expectLater(
      library.fetch(
        _file,
        '高等数学',
        preview: false,
        cancel: CancelToken(),
        onProgress: (_, __) {},
      ),
      throwsA(isA<ResourceException>()
          .having((e) => e.message, 'message', '下载不完整，请重试')),
    );
    expect(await library.downloads(), isEmpty);
    final root =
        Directory.fromUri(directory.uri.resolve('resource_center/downloads/'));
    expect(await root.list().toList(), isEmpty);
  });

  test(
      'upload fields, document preview, report and audit record use the upstream contract',
      () async {
    final directory = await Directory.systemTemp.createTemp('resource_test_');
    addTearDown(() => directory.delete(recursive: true));
    final file = await File.fromUri(directory.uri.resolve('synthetic.pdf'))
        .writeAsString(_payload);
    final selected = PlatformFile(
      path: file.path,
      name: 'synthetic.pdf',
      size: _payload.length,
    );
    final client = _client((request) {
      switch (request.uri.path) {
        case '/api/v1/resource-uploads':
          final form = request.data as FormData;
          expect(Map.fromEntries(form.fields), {
            'course_name': '高等数学',
            'book_name': '上册',
            'area': 'exam',
            'note': '测试',
            'contributor': '',
          });
          expect(form.files.map((item) => item.key), ['files', 'answer_files']);
          return _json({'ok': true}, 201);
        case '/api/v1/resource-uploads/mine':
          return _json({
            'items': [
              {'status': 'pending'}
            ]
          });
        case '/api/v1/resources/files/7/text':
          return _json({'text': '测试预览', 'truncated': true});
        case '/api/v1/resources/reports':
          expect(request.data,
              {'uploadId': 2, 'fileId': 7, 'reason': 'broken', 'detail': ''});
          return _json({'ok': true}, 201);
      }
      throw StateError('Unexpected path: ${request.uri.path}');
    });
    await client.upload(
      course: '高等数学',
      book: '上册',
      exam: true,
      files: [selected],
      answers: [selected],
      contributor: '',
      note: ' 测试 ',
      cancel: CancelToken(),
      onProgress: (_, __) {},
    );
    expect((await client.uploads())['items'], [
      {'status': 'pending'}
    ]);
    expect((await client.previewText(7))['text'], '测试预览');
    await client.report(_file, 'broken', '');
  });

  testWidgets(
      'search and type filter reach the matching resource on a narrow screen',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 800);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final client = _client(
      (request) => request.path.endsWith('/quota')
          ? _json({'limit': 5, 'used': 2})
          : _json(_catalog()),
    );
    await tester.pumpWidget(MaterialApp(
      home: ResourceCenterPage(library: ResourceLibrary(client: client)),
    ));
    await tester.pumpAndSettle();
    expect(find.text('今日可下载 3 份'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '积分');
    await tester.tap(find.widgetWithText(ChoiceChip, '答案'));
    await tester.pumpAndSettle();
    expect(find.text('下册 · 1 份资料'), findsOneWidget);
    expect(find.text('上册 · 1 份资料'), findsNothing);
    await tester.tap(find.text('高等数学'));
    await tester.pumpAndSettle();
    expect(find.text('积分答案.docx'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
