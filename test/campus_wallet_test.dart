import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xiyuan_pocket/pages/tools/campus_wallet_page.dart';
import 'package:xiyuan_pocket/services/campus/campus_session.dart';
import 'package:xiyuan_pocket/services/campus/campus_access_route.dart';
import 'package:xiyuan_pocket/services/campus/campus_wallet.dart';

void main() {
  tearDown(CampusAccess.resetForTest);

  test(
      'per-service network probes select the gate only when direct access fails',
      () async {
    final hosts = <String>[];
    CampusAccess.debugReachable = (uri) async {
      hosts.add(uri.host);
      return uri.host != 'zzwy.cwxu.edu.cn';
    };
    expect(await CampusAccess.choose(CampusServiceTarget.wallet),
        CampusAccessRoute.direct);
    expect(hosts, ['10.3.100.110', '10.3.100.110']);
    expect(await CampusAccess.choose(CampusServiceTarget.printing),
        CampusAccessRoute.webVpn);
    expect(hosts.last, 'webvpn.cwxu.edu.cn');
    CampusAccess.debugReachable = (_) async => true;
    expect(
        await CampusAccess.choose(CampusServiceTarget.printing, refresh: true),
        CampusAccessRoute.direct);
    CampusAccess.debugReachable = (_) async => false;
    await expectLater(
        CampusAccess.choose(CampusServiceTarget.wallet, refresh: true),
        throwsStateError);
  });

  test(
      'wallet gateway wraps only wallet URLs and recognizes its own scoped redirects',
      () {
    final gateway = WalletGateway.fromJson({
      'sessionId': 3,
      'prefix': 'https://webvpn.cwxu.edu.cn/http/0042/',
      'cookie': 'fixture',
    });
    final payment = CampusWallet.cardRechargeTransit('fixture+ticket=');
    final wrapped = gateway.wrap(payment);
    expect(wrapped.host, 'webvpn.cwxu.edu.cn');
    expect(wrapped.path, '/http/0042/plat/');
    expect(gateway.unwrap(wrapped), payment);
    expect(
        gateway.unwrap(Uri.parse('https://webvpn.cwxu.edu.cn/http/0034/plat/')),
        isNull);
    expect(() => gateway.wrap(Uri.parse('http://example.test/plat/')),
        throwsFormatException);
  });
  test('a CAS service ticket is sent to the registered school route', () {
    final url = CampusWallet.serviceTicketUrl('ST-demo+fixture');
    expect(url.host, '10.3.100.110');
    expect(url.path, '/berserker-auth/cas/login/lyCas');
    expect(url.queryParameters['targetUrl'],
        'http://10.3.100.110/plat/?name=loginTransit');
    expect(url.queryParameters['ticket'], 'ST-demo+fixture');
    expect(
        () => CampusWallet.serviceTicketUrl('TGT-demo'), throwsFormatException);
  });

  test(
      'recharge resolves the intermediate platform ticket without consuming it',
      () async {
    final visited = <Uri>[];
    final ticket =
        await CampusWallet.locatePlatformTicket('ST-fixture', (uri) async {
      visited.add(uri);
      return CampusResponse(
        statusCode: 302,
        body: '',
        url: uri.toString(),
        location: visited.length == 1
            ? '/berserker-auth/transit'
            : '/plat/?name=loginTransit&ticket=fixture%252Bticket%253D#/',
      );
    });
    expect(visited.map((uri) => uri.path),
        ['/berserker-auth/cas/login/lyCas', '/berserker-auth/transit']);
    expect(ticket, 'fixture+ticket=');
    final warmup = CampusWallet.cardRechargeTransit(ticket!);
    expect(warmup.path, '/plat/');
    expect(warmup.queryParameters, {
      'name': 'loginTransit',
      'ticket': 'fixture+ticket=',
      'targetUrl': CampusWallet.cardRecharge.toString(),
    });
    expect(() => CampusWallet.cardRechargeTransit('ST-fixture'),
        throwsFormatException);
  });

  test(
      'does not forward tickets to unknown redirect hosts or accept a CAS ticket as a platform ticket',
      () async {
    Future<CampusResponse> redirect(Uri uri, String location) async =>
        CampusResponse(
            statusCode: 302, body: '', url: uri.toString(), location: location);
    await expectLater(
      CampusWallet.locatePlatformTicket('ST-fixture',
          (uri) => redirect(uri, 'https://example.test/plat/?ticket=fixture')),
      throwsFormatException,
    );
    expect(
        await CampusWallet.locatePlatformTicket(
            'ST-fixture', (uri) => redirect(uri, '/plat/?ticket=ST-fixture')),
        isNull);
  });

  test('electricity recharge targets the bound room fee item', () {
    final building = CampusWallet.buildings.firstWhere((b) => b.feeItem == 450);
    final room = DormRoom(building, '301');
    final url = CampusWallet.electricityRechargeUrl(room, 'test-token');
    expect(url.path, '/charge-app');
    expect(url.queryParameters, {
      'name': 'pays',
      'id': '450',
      'paymentUrl': 'http://10.3.100.110/plat',
      'token': 'test-token',
    });
  });

  test('recognizes official checkout origins and native payment schemes', () {
    bool opens(String url) => CampusWallet.canOpenRechargePage(Uri.parse(url));
    expect(
        opens('https://wx.tenpay.com/cgi-bin/mmpayweb-bin/checkmweb'), isTrue);
    expect(opens('https://mclient.alipay.com/cashier'), isTrue);
    expect(opens('http://wx.tenpay.com/cashier'), isFalse);
    expect(opens('https://wx.tenpay.com.example.org/pay'), isFalse);
    expect(opens('https://wx.tenpay.com@evil.example/pay'), isFalse);
    expect(CampusWallet.isRechargePaymentApp(Uri.parse('weixin://wap/pay')),
        isTrue);
    expect(
        CampusWallet.isRechargePaymentApp(
            Uri.parse('alipays://platformapi/startapp')),
        isTrue);
    expect(CampusWallet.isRechargePaymentApp(Uri.parse('intent://entry')),
        isFalse);
  });

  test('parses reported and calculated electricity figures', () {
    final reported = DormElectricity.parse('余额：8.10 元，剩余电量：13.50 度');
    expect(reported.yuan, 8.1);
    expect(reported.kwh, 13.5);
    final calculated = DormElectricity.parse('剩余金额：5.40 元，单价：0.5400');
    expect(calculated.kwh, closeTo(10, 1e-6));
    expect(DormElectricity.parse('宿舍不存在').yuan, isNull);
  });

  test('uses numeric transaction amounts and checks the returned page', () {
    final payload = {
      'code': '200',
      'data': {
        'current': 2,
        'pages': '3',
        'records': [
          {'payName': '食堂', 'tranamt': '-350', 'typeFrom': '0'},
          {'resume': '充值', 'tranamt': 1500, 'typeFrom': 1},
          {'payName': '合计', 'tranamt': '?'},
        ],
      },
    };
    final page = CardTurnover.parse(payload, 2);
    expect(page.lastPage, 3);
    expect(page.items.map((item) => item.cents), [350, 1500]);
    expect(page.items.map((item) => item.income), [false, true]);
    expect(() => CardTurnover.parse(payload, 1), throwsFormatException);
  });

  testWidgets('binding stays usable with large text on a small phone',
      (tester) async {
    SharedPreferences.setMockInitialValues({'user_remember_password': false});
    await tester.binding.setSurfaceSize(const Size(375, 650));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(MaterialApp(
      theme: ThemeData.dark(),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: const TextScaler.linear(1.5),
          disableAnimations: true,
        ),
        child: child!,
      ),
      home: const CampusWalletPage(showElectricity: true),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('绑定宿舍'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('绑定'));
    await tester.pumpAndSettle();
    expect(find.text('请输入有效房号'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.binding.setSurfaceSize(const Size(650, 375));
    await tester.pumpAndSettle();
    expect(find.text('房号'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
