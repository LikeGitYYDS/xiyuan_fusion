import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../academic_session.dart';
import '../campus_network/campus_webvpn.dart';
import '../storage_service.dart';
import 'campus_access_route.dart';
import 'campus_session.dart';
import 'cas_client.dart';

class DormBuilding {
  const DormBuilding(this.name, this.feeItem, this.value, [this.campus = '1']);

  final String name;
  final int feeItem;
  final String value;
  final String campus;
}

class DormRoom {
  const DormRoom(this.building, this.number);

  final DormBuilding building;
  final String number;

  static const storageKey = 'academic_dorm_room';
  static final current = ValueNotifier<DormRoom?>(null);

  String get label => '${building.name} $number';

  @override
  bool operator ==(Object other) =>
      other is DormRoom &&
      building.name == other.building.name &&
      number == other.number;

  @override
  int get hashCode => Object.hash(building.name, number);

  static Future<DormRoom?> load() async {
    final account = AcademicSession();
    final prefs = await SharedPreferences.getInstance();
    account.check();
    final username = StorageService.academicUsername(prefs);
    final parts = prefs.getStringList(storageKey);
    if (username.isEmpty ||
        parts == null ||
        (parts.length != 2 && parts.length != 3) ||
        !isValidNumber(parts[1]) ||
        (parts.length == 3 && parts[2] != username)) {
      return null;
    }
    for (final building in CampusWallet.buildings) {
      if (building.name == parts.first) return DormRoom(building, parts[1]);
    }
    return null;
  }

  Future<void> save() async {
    final account = AcademicSession();
    if (!isValidNumber(number)) throw const FormatException('房号无效');
    final prefs = await SharedPreferences.getInstance();
    account.check();
    final username = StorageService.academicUsername(prefs);
    if (username.isEmpty) throw StateError('请先登录教务账号');
    await AcademicSession.write(() async {
      if (!await prefs.setStringList(
        storageKey,
        [building.name, number, username],
      )) {
        throw StateError('无法保存宿舍');
      }
      if (account.isCurrent) current.value = this;
    });
  }

  static bool isValidNumber(String number) =>
      RegExp(r'^[0-9A-Za-z-]{1,12}$').hasMatch(number);
}

class DormElectricity {
  const DormElectricity({required this.yuan, required this.kwh});

  final double? yuan;
  final double? kwh;

  static DormElectricity parse(String description) {
    double? read(String label) => double.tryParse(
          RegExp('$label' r'\s*[:：=＝为是]?\s*(-?\d+(?:\.\d+)?)')
                  .firstMatch(description)
                  ?.group(1) ??
              '',
        );
    final balance = read(r'(?:剩余金额|剩余电费|余额)');
    final price = read('单价') ?? 0.54;
    final energy = read('剩余电量');
    return DormElectricity(
      yuan: balance,
      kwh: energy ?? (balance == null || price <= 0 ? null : balance / price),
    );
  }
}

class CardTransaction {
  const CardTransaction(
      this.label, this.time, this.place, this.cents, this.income);

  final String label;
  final String time;
  final String place;
  final int cents;
  final bool income;
}

class CardTurnover {
  const CardTurnover(this.items, this.page, this.lastPage);

  final List<CardTransaction> items;
  final int page;
  final int lastPage;

  static CardTurnover parse(Map<String, dynamic> json, int requestedPage) {
    final data = json['data'];
    if (json['code'].toString() != '200' ||
        data is! Map ||
        data['records'] is! List) {
      throw const FormatException('一卡通消费明细返回异常');
    }
    final page = int.tryParse('${data['current']}') ?? requestedPage;
    if (page != requestedPage) throw const FormatException('消费明细未返回所请求的页');
    final items = <CardTransaction>[];
    for (final item in data['records'] as List) {
      if (item is! Map) continue;
      final cents = int.tryParse('${item['tranamt']}');
      if (cents == null) continue;
      items.add(CardTransaction(
        '${item['payName'] ?? item['resume'] ?? ''}',
        '${item['jndatetimeStr'] ?? ''}',
        '${item['locationName'] ?? ''}',
        cents.abs(),
        item['typeFrom'].toString() == '1',
      ));
    }
    final last = int.tryParse('${data['pages']}') ?? page;
    return CardTurnover(items, page, last);
  }
}

/// Separate CAS and school wallet sessions. Tokens and cookies stay in memory.
typedef WalletRecharge = ({
  Uri initial,
  Uri? destination,
  WalletGateway? gateway
});

/// Snapshot of an authenticated gateway session, limited to the wallet host.
class WalletGateway {
  WalletGateway.fromJson(Map<String, dynamic> data)
      : id = data['sessionId'] as int,
        prefix = Uri.parse(data['prefix'] as String),
        cookie = data['cookie'] as String {
    if (prefix.origin != CampusWebVpnService.gateway ||
        prefix.userInfo.isNotEmpty ||
        prefix.hasQuery ||
        prefix.hasFragment ||
        !RegExp(r'^/http/[0-9a-f]+/$').hasMatch(prefix.path) ||
        cookie.isEmpty) {
      throw const FormatException('WebVPN 一卡通会话无效');
    }
  }

  static const cookieName = 'wengine_vpn_ticketwebvpn_cwxu_edu_cn';
  final int id;
  final Uri prefix;
  final String cookie;

  Uri wrap(Uri address) {
    if (!CampusWallet._isWalletUri(address.removeFragment())) {
      throw const FormatException('校园一卡通平台返回了未知地址');
    }
    final path = address.toString().substring(address.origin.length);
    return Uri.parse(
        '$prefix${path.startsWith('/') ? path.substring(1) : path}');
  }

  Uri? unwrap(Uri address) {
    if (address.scheme != 'https' ||
        address.origin != prefix.origin ||
        address.userInfo.isNotEmpty ||
        !address.path.startsWith(prefix.path)) return null;
    return Uri.parse(
        '${CampusWallet._base}/${address.toString().substring(prefix.toString().length)}');
  }
}

class _WalletConnection {
  _WalletConnection([this.gateway])
      : session = CampusSession(timeout: const Duration(seconds: 10)) {
    if (gateway case final gateway?) {
      session.cookies[WalletGateway.cookieName] = gateway.cookie;
    }
  }

  final WalletGateway? gateway;
  final CampusSession session;
  final _vpnRevision = CampusWebVpnService.sessionRevision.value;
  String? token;

  bool get isCurrent =>
      gateway == null ||
      _vpnRevision == CampusWebVpnService.sessionRevision.value;

  Future<CampusResponse> request(
    Uri address, {
    Map<String, String>? params,
    Map<String, String>? headers,
  }) async {
    if (!isCurrent) throw StateError('WebVPN 会话已变更，请重新连接');
    final vpn = gateway;
    final routed = vpn?.wrap(address) ?? address;
    final response = params == null
        ? await session.get(routed.toString(),
            headers: headers, followRedirects: false)
        : await session.postForm(routed.toString(), params,
            headers: headers, followRedirects: false);
    if (!isCurrent) throw StateError('WebVPN 会话已变更，请重新连接');
    final location = response.location;
    if (vpn == null || location == null) return response;
    final target = Uri.parse(location);
    final gatewayTarget = routed.resolveUri(target);
    final unwrapped = vpn.unwrap(gatewayTarget);
    if (unwrapped == null &&
        gatewayTarget.scheme == 'https' &&
        gatewayTarget.origin == vpn.prefix.origin &&
        gatewayTarget.path == '/login') {
      throw StateError('WebVPN 会话已失效，请重新连接');
    }
    // The gateway can return either a wrapped or an original server Location.
    return CampusResponse(
      statusCode: response.statusCode,
      body: response.body,
      url: address.toString(),
      location: unwrapped?.toString() ?? location,
    );
  }
}

class CampusWallet {
  static const electricityCachePrefix = 'academic_dorm_elec_cache_';
  static Future<void> _lastAuth = Future.value();

  static Future<T> serializeAuth<T>(Future<T> Function() operation) {
    final result = _lastAuth.then((_) => operation());
    _lastAuth =
        result.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return result;
  }

  static String _electricityKey(DormRoom room) =>
      '$electricityCachePrefix${Uri.encodeComponent(room.building.name)}_${room.number}';

  static Future<({DormElectricity info, DateTime savedAt})?>
      loadElectricityCache(DormRoom room) async {
    final account = AcademicSession();
    final prefs = await SharedPreferences.getInstance();
    account.check();
    final username = StorageService.academicUsername(prefs);
    final raw = prefs.getString(_electricityKey(room));
    if (raw == null || username.isEmpty) return null;
    try {
      final value = jsonDecode(raw);
      if (value is! Map ||
          value['owner'] != username ||
          value['savedAt'] is! int) return null;
      final yuan = value['yuan'];
      final kwh = value['kwh'];
      if (yuan is! num && kwh is! num) return null;
      return (
        info: DormElectricity(
          yuan: yuan is num ? yuan.toDouble() : null,
          kwh: kwh is num ? kwh.toDouble() : null,
        ),
        savedAt: DateTime.fromMillisecondsSinceEpoch(value['savedAt'] as int),
      );
    } on FormatException {
      return null;
    }
  }

  static Future<void> saveElectricityCache(
      DormRoom room, DormElectricity info) async {
    final account = AcademicSession();
    final prefs = await SharedPreferences.getInstance();
    account.check();
    final username = StorageService.academicUsername(prefs);
    if (username.isEmpty) return;
    await AcademicSession.write(() async {
      if (!await prefs.setString(
          _electricityKey(room),
          jsonEncode({
            'owner': username,
            'yuan': info.yuan,
            'kwh': info.kwh,
            'savedAt': DateTime.now().millisecondsSinceEpoch,
          }))) throw StateError('无法保存电费余额');
    });
  }

  static const _host = '10.3.100.110';
  static const _base = 'http://$_host';
  static const _casService = '$_base/berserker-auth/cas/login/lyCas'
      '?targetUrl=http%3A%2F%2F10.3.100.110%2Fplat%2F%3Fname%3DloginTransit';
  static final cardRecharge = Uri.parse(
    '$_base/campus-card/cardRecharge?appId=27&loginFrom=h5&synAccessSource=h5',
  );
  static final _platform = Uri.parse('$_base/plat/');

  static bool isRechargePaymentApp(Uri uri) =>
      uri.userInfo.isEmpty &&
      uri.host.isNotEmpty &&
      const {'alipays', 'alipay', 'weixin'}.contains(uri.scheme);

  static bool canOpenRechargePage(Uri uri) {
    if (uri.userInfo.isNotEmpty || uri.host.isEmpty) return false;
    if (uri.scheme == 'http' && uri.host == _host && uri.port == 80) {
      return true;
    }
    if (uri.scheme != 'https' || uri.port != 443) return false;
    return const {
          'wx.tenpay.com',
          'payapp.weixin.qq.com',
          'mclient.alipay.com',
          'mapi.alipay.com',
          'openapi.alipay.com',
          'alipay.com',
          'cwxu.edu.cn',
        }.contains(uri.host) ||
        uri.host.endsWith('.cwxu.edu.cn');
  }

  static bool _isWalletUri(Uri uri) =>
      uri.scheme == 'http' &&
      uri.host == _host &&
      uri.port == 80 &&
      uri.userInfo.isEmpty &&
      !uri.hasFragment;

  static bool isWalletPage(Uri uri) => _isWalletUri(uri.removeFragment());

  static bool _isPlatformPage(Uri uri) =>
      _isWalletUri(uri) && (uri.path == '/plat' || uri.path == _platform.path);

  static bool isRechargeTransit(Uri uri) =>
      _isPlatformPage(uri.removeFragment());

  static const buildings = [
    DormBuilding('桃一', 448, 'A1&桃园壹號A1'),
    DormBuilding('桃二', 448, 'A2&桃园贰號A2'),
    DormBuilding('桃三', 448, 'A3&桃园叁號A3'),
    DormBuilding('桃四', 448, 'A4&桃园肆號A4'),
    DormBuilding('李一', 448, 'A5&李园壹號A5'),
    DormBuilding('李二', 448, 'A7&李园贰號A7'),
    DormBuilding('李三', 448, 'A6&李园叄号A6'),
    DormBuilding('李四', 448, 'A8&李园肆号A8'),
    DormBuilding('李五', 448, 'A9&李园伍号A9'),
    DormBuilding('李六', 448, 'A10&李园陆号A10'),
    DormBuilding('李七', 448, 'A11&李园柒号A11'),
    DormBuilding('李八', 448, 'A12&李园捌号A12'),
    DormBuilding('李九', 449, '12460&李九', '1&无锡学院'),
    DormBuilding('李十', 449, '13276&李十', '1&无锡学院'),
    DormBuilding('李十一', 449, '12868&李十一', '1&无锡学院'),
    DormBuilding('梅一', 450, '2309046091500776&1号楼', '2309045673200002&无锡学院'),
    DormBuilding('梅二', 450, '2407124814801010&2号楼', '2309045673200002&无锡学院'),
    DormBuilding('梅三', 450, '2407124814300001&3号楼', '2309045673200002&无锡学院'),
    DormBuilding('青教公寓', 448, 'A9L&青教公寓A9L'),
  ];

  final _account = AcademicSession();
  final _direct = _WalletConnection();
  _WalletConnection? _wrapped;
  String? _tgt;
  String? _vpnUser;
  bool _closed = false;

  void close() {
    _closed = true;
    _direct.session.close();
    _wrapped?.session.close();
  }

  void _check() {
    _account.check();
    if (_closed) throw StateError('请重新打开一卡通页面');
  }

  Future<_WalletConnection> _connection({bool refresh = false}) async {
    _check();
    final route =
        await CampusAccess.choose(CampusServiceTarget.wallet, refresh: refresh);
    _check();
    if (route == CampusAccessRoute.direct) return _direct;
    final config = await _account.run(StorageService.loadUserConfig);
    final user = config.username.trim();
    if (user.isEmpty) throw StateError('请先登录教务账号');
    await _account
        .run(() => CampusWebVpnService.ensureForAccount(user, config.password));
    final access =
        await _account.run(() => CampusWebVpnService.walletAccess(user));
    _check();
    final gateway = WalletGateway.fromJson(access);
    if (_wrapped case final current?
        when current.isCurrent &&
            current.gateway?.id == gateway.id &&
            _vpnUser == user) {
      return current;
    }
    _wrapped?.session.close();
    _vpnUser = user;
    return _wrapped = _WalletConnection(gateway);
  }

  static Uri serviceTicketUrl(String ticket) {
    if (!ticket.startsWith('ST-') ||
        ticket.length <= 3 ||
        ticket.contains(RegExp(r'\s'))) {
      throw const FormatException('校园一卡通票据无效');
    }
    return Uri.parse('$_casService&ticket=${Uri.encodeQueryComponent(ticket)}');
  }

  static bool _isPlatformTicket(String value) =>
      value.isNotEmpty &&
      value.length <= 2048 &&
      !value.startsWith('ST-') &&
      !value.startsWith('TGT-') &&
      !value.contains(RegExp(r'[\s\x00-\x1f\x7f]'));

  /// The CAS ticket is consumed by lyCas. Stop before the redirect that
  /// would consume the new platform ticket so it can be used by the caller.
  static Future<String?> locatePlatformTicket(
    String serviceTicket,
    Future<CampusResponse> Function(Uri) request,
  ) async {
    var uri = serviceTicketUrl(serviceTicket);
    for (var hop = 0; hop < 6; hop++) {
      final response = await request(uri);
      final location = response.location;
      if (location == null ||
          response.statusCode < 300 ||
          response.statusCode >= 400) {
        return null;
      }
      final next = uri.resolve(location).removeFragment();
      if (!_isWalletUri(next)) {
        throw const FormatException('校园一卡通平台返回了未知地址');
      }
      if (_isPlatformPage(next)) {
        final tickets = next.queryParametersAll['ticket'];
        if (tickets != null) {
          if (tickets.length != 1) return null;
          // The school can encode the platform ticket twice in Location.
          final ticket = Uri.decodeComponent(tickets.single);
          return _isPlatformTicket(ticket) ? ticket : null;
        }
      }
      uri = next;
    }
    return null;
  }

  static Uri cardRechargeTransit(String platformTicket) {
    if (!_isPlatformTicket(platformTicket)) {
      throw const FormatException('校园一卡通平台票据无效');
    }
    return _platform.replace(queryParameters: {
      'name': 'loginTransit',
      'ticket': platformTicket,
      'targetUrl': cardRecharge.toString(),
    });
  }

  static Uri electricityRechargeUrl(DormRoom room, String token) => Uri.http(
        _host,
        '/charge-app',
        {
          'name': 'pays',
          'id': room.building.feeItem.toString(),
          'paymentUrl': '$_base/plat',
          'token': token,
        },
      );

  Future<WalletRecharge> prepareCardRecharge({bool refresh = false}) async {
    final connection = await _connection(refresh: refresh);
    return serializeAuth(() async {
      _check();
      final session = _WalletConnection(connection.gateway);
      try {
        final serviceTicket = await _serviceTicket(connection);
        final ticket = await _platformTicket(session, serviceTicket);
        if (ticket == null) throw StateError('未取得一卡通平台充值票据');
        return (
          initial: cardRechargeTransit(ticket),
          destination: cardRecharge,
          gateway: connection.gateway,
        );
      } finally {
        session.session.close();
      }
    });
  }

  Future<WalletRecharge> prepareElectricityRecharge(DormRoom room,
      {bool refresh = false}) async {
    final connection = await _connection(refresh: refresh);
    if (refresh) connection.token = null;
    final token = await _account.run(() => _authorized(connection));
    return (
      initial: electricityRechargeUrl(room, token),
      destination: null,
      gateway: connection.gateway,
    );
  }

  Future<String?> _platformTicket(
          _WalletConnection connection, String serviceTicket) =>
      locatePlatformTicket(
        serviceTicket,
        (uri) => _account.run(
          () => connection.request(uri),
        ),
      );

  Future<String> _serviceTicket(_WalletConnection connection) async {
    final gateway = connection.gateway;
    if (gateway == null) return _freshServiceTicket();
    final user = _vpnUser;
    if (user == null) throw StateError('请先登录教务账号');
    final access = await _account
        .run(() => CampusWebVpnService.walletAccess(user, serviceTicket: true));
    if (access['sessionId'] != gateway.id ||
        access['serviceTicket'] is! String) {
      throw StateError('WebVPN 会话已变更，请重试');
    }
    return access['serviceTicket'] as String;
  }

  Future<String> _freshServiceTicket() async {
    final config = await _account.run(StorageService.loadUserConfig);
    if (config.username.trim().isEmpty || config.password.isEmpty) {
      throw StateError('请先登录教务账号');
    }
    final cas = CampusSession(timeout: const Duration(seconds: 10));
    try {
      for (var attempt = 0; attempt < 2; attempt++) {
        final cachedTgt = _tgt;
        if (cachedTgt == null) {
          final result = await _account.run(() => CasClient.login(
                cas,
                config.username.trim(),
                config.password,
                service: _casService,
                maxAttempts: 3,
              ));
          if (!result.ok || result.tgt == null) {
            throw StateError('一卡通统一认证失败');
          }
          _tgt = result.tgt;
        }
        final response = await _account.run(() => cas.postForm(
              '${CasClient.casBase}/lyuapServer/v1/tickets/${Uri.encodeComponent(_tgt!)}',
              {'service': _casService},
              headers: {'Referer': '${CasClient.casBase}/'},
              followRedirects: false,
            ));
        final ticket =
            (CampusSession.tryJson(response.body)?['ticket'] ?? response.body)
                .toString()
                .trim();
        if (response.ok && ticket.startsWith('ST-')) return ticket;
        _tgt = null;
        if (cachedTgt == null) break;
      }
      throw StateError('一卡通换票失败');
    } finally {
      cas.close();
    }
  }

  Future<String> _authenticate(_WalletConnection connection) async {
    final st = await _serviceTicket(connection);
    final platformTicket = await _platformTicket(connection, st);
    if (platformTicket == null && connection.gateway != null) {
      throw StateError('未取得一卡通平台票据');
    }
    final ticket = platformTicket ?? st;
    final response = await _account.run(() => connection.request(
          Uri.parse('$_base/berserker-auth/oauth/token'),
          params: {
            'username': ticket,
            'password': ticket,
            'grant_type': 'password',
            'scope': 'all',
            'loginFrom': 'app',
            'logintype': 'sso',
            'device_token': 'h5',
          },
          headers: {'Authorization': _appAuthorization},
        ));
    final token = CampusSession.tryJson(response.body)?['access_token'];
    if (!response.ok || token is! String || token.isEmpty) {
      throw StateError('一卡通平台登录失败');
    }
    return token;
  }

  // Client identifiers used by the school's campus wallet app.
  static const _appAuthorization =
      'Basic bW9iaWxlX3NlcnZpY2VfcGxhdGZvcm06bW9iaWxlX3NlcnZpY2VfcGxhdGZvcm1fc2VjcmV0';
  static const _electricAuthorization = 'Basic Y2hhcmdlOmNoYXJnZV9zZWNyZXQ=';

  Future<String> _authorized(_WalletConnection connection) =>
      serializeAuth(() async {
        _check();
        if (connection.token case final String token) return token;
        final fresh = await _authenticate(connection);
        _check();
        return connection.token = fresh;
      });

  Future<Map<String, dynamic>> _read(
    _WalletConnection connection,
    String path, {
    Map<String, String>? params,
    Map<String, String> headers = const {},
  }) async {
    final token = await _authorized(connection);
    final response = await _account.run(() => connection.request(
          Uri.parse('$_base$path'),
          params: params,
          headers: {'synjones-auth': 'bearer $token', ...headers},
        ));
    final json = CampusSession.tryJson(response.body);
    if (json == null || !response.ok) {
      if (connection.token == token) connection.token = null;
      throw StateError('校园一卡通平台暂不可用');
    }
    if (json['code'].toString() == '401' && connection.token == token) {
      connection.token = null;
    }
    return json;
  }

  Future<CardTurnover> transactions(int page) async {
    final connection = await _connection();
    final json = await _read(
      connection,
      '/berserker-search/search/personal/turnover'
      '?type=&current=$page&pageSize=20&synAccessSource=app',
      headers: {'synAccessSource': 'app'},
    );
    return CardTurnover.parse(json, page);
  }

  Future<double> balanceViaWebVpn() async {
    final connection = await _connection();
    const headers = {'synAccessSource': 'app'};
    final profile = await _read(
        connection, '/berserker-base/user?synAccessSource=app',
        headers: headers);
    final data = profile['data'];
    if (profile['code'].toString() != '200' || data == null) {
      throw StateError('无法读取当前用户的一卡通资料');
    }
    final account = _cardAccount(data);
    if (account == null) throw StateError('当前账号没有可查询的一卡通');
    final reply = await _read(connection,
        '/berserker-app/ykt/tsm/queryCard?account=${Uri.encodeQueryComponent(account)}&synAccessSource=app',
        headers: headers);
    final details = reply['data'];
    final cards = details is Map ? details['card'] : null;
    if (reply['code'].toString() != '200' ||
        cards is! List ||
        cards.isEmpty ||
        cards.first is! Map) {
      throw StateError('无法读取一卡通余额');
    }
    final card = cards.first as Map;
    final accounts = card['accinfo'];
    if (accounts is List) {
      for (final item in accounts) {
        final amount = item is Map ? item['balance'] : null;
        if (amount is num && amount.isFinite) return amount / 100;
      }
    }
    final amount = card['elec_accamt'];
    if (amount is num && amount.isFinite) return amount / 100;
    throw StateError('平台未返回一卡通余额');
  }

  static String? _cardAccount(Object root) {
    final fields = <String, String>{};
    void visit(Object? value) {
      if (value is Map) {
        for (final entry in value.entries) {
          final key = entry.key.toString().toLowerCase();
          final candidate = entry.value;
          if (candidate is String || candidate is int) {
            if (RegExp(r'^\d{3,10}$').hasMatch('$candidate')) {
              fields.putIfAbsent(key, () => '$candidate');
            }
          } else {
            visit(candidate);
          }
        }
      } else if (value is List) {
        for (final item in value) {
          visit(item);
        }
      }
    }

    visit(root);
    for (final field in const ['cardaccount', 'cardid', 'cardno', 'cardnum']) {
      if (fields[field] case final id?) return id;
    }
    return null;
  }

  Future<DormElectricity> electricity(DormRoom room) async {
    final connection = await _connection();
    final json = await _read(
      connection,
      '/charge/feeitem/getThirdData',
      params: {
        'feeitemid': '${room.building.feeItem}',
        'type': 'IEC',
        'level': '3',
        'campus': room.building.campus,
        'building': room.building.value,
        'room': room.number,
      },
      headers: {
        'Authorization': _electricAuthorization,
      },
    );
    final map = json['map'];
    final show = map is Map ? map['showData'] : null;
    final info = show is Map ? show['信息'] : null;
    if (json['code'].toString() != '200' || info is! String) {
      throw StateError('查不到这个宿舍的电费，请核对楼栋和房号');
    }
    final result = DormElectricity.parse(info);
    if (result.yuan == null && result.kwh == null) {
      throw StateError('平台未返回电费余额');
    }
    await _account.run(() => saveElectricityCache(room, result));
    return result;
  }
}
