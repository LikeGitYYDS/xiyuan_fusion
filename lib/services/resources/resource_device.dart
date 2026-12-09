import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:pointycastle/asn1.dart';
import 'package:pointycastle/export.dart';

/// The resource service recognizes an installation by a signed P-256 key.
class ResourceDevice {
  const ResourceDevice();

  static const _secure = FlutterSecureStorage();
  static const _key = 'control_device_private_key';
  static const _id = 'control_installation_id';
  static const _token = 'control_device_token';
  static final _curve = ECDomainParameters('secp256r1');
  static const _spki = [
    0x30,
    0x59,
    0x30,
    0x13,
    0x06,
    0x07,
    0x2a,
    0x86,
    0x48,
    0xce,
    0x3d,
    0x02,
    0x01,
    0x06,
    0x08,
    0x2a,
    0x86,
    0x48,
    0xce,
    0x3d,
    0x03,
    0x01,
    0x07,
    0x03,
    0x42,
    0x00,
  ];

  Future<String?> readToken() => _secure.read(key: _token);

  Future<void> saveToken(String token) =>
      _secure.write(key: _token, value: token);

  Future<Map<String, String>> registration() async {
    var installation = await _secure.read(key: _id);
    var privateKey = await _secure.read(key: _key);
    if (installation == null || privateKey == null) {
      final random = Random.secure();
      Uint8List bytes(int length) =>
          Uint8List.fromList(List.generate(length, (_) => random.nextInt(256)));
      final generator = ECKeyGenerator()
        ..init(ParametersWithRandom(
          ECKeyGeneratorParameters(_curve),
          FortunaRandom()..seed(KeyParameter(bytes(32))),
        ));
      final scalar =
          (generator.generateKeyPair().privateKey as ECPrivateKey).d!;
      installation = _encode(bytes(16));
      privateKey = _encode([
        for (var offset = 31; offset >= 0; offset--)
          ((scalar >> (offset * 8)) & BigInt.from(255)).toInt(),
      ]);
      await _secure.write(key: _id, value: installation);
      await _secure.write(key: _key, value: privateKey);
    }

    final scalar = base64Url
        .decode(base64Url.normalize(privateKey))
        .fold(BigInt.zero, (result, byte) => (result << 8) + BigInt.from(byte));
    final point = (_curve.G * scalar)!;
    final publicKey = _encode([..._spki, ...point.getEncoded(false)]);
    final info = await PackageInfo.fromPlatform();
    final version = '${info.version}+${info.buildNumber}';
    final created = DateTime.now().toUtc().toIso8601String().split('.').first;
    final timestamp = '$created+00:00';
    final message = [
      'xiyuan-control-device',
      installation,
      publicKey,
      'android',
      version,
      timestamp,
    ].join('\n');
    final signer = Signer('SHA-256/DET-ECDSA')
      ..init(true, PrivateKeyParameter(ECPrivateKey(scalar, _curve)));
    final signature = signer.generateSignature(
      Uint8List.fromList(utf8.encode(message)),
    ) as ECSignature;
    final der = ASN1Sequence(elements: [
      ASN1Integer(signature.r),
      ASN1Integer(signature.s),
    ]);

    return {
      'installation_id': installation,
      'public_key': publicKey,
      'platform': 'android',
      'app_version': version,
      'created_at': timestamp,
      'signature': _encode(der.encode()),
    };
  }

  static String _encode(List<int> bytes) =>
      base64UrlEncode(bytes).replaceAll('=', '');
}
