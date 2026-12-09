import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xiyuan_pocket/providers/user_config_provider.dart';
import 'package:xiyuan_pocket/pages/tools/campus_wallet_page.dart';
import 'package:xiyuan_pocket/services/campus/campus_wallet.dart';
import 'package:xiyuan_pocket/services/storage_service.dart';
import 'package:xiyuan_pocket/widgets/balance_cards.dart';

void main() {
  tearDown(() {
    BalanceCardsSection.debugFetchCard = null;
    BalanceCardsSection.debugFetchElectricity = null;
    DormRoom.current.value = null;
  });

  testWidgets('卡片进入消费明细，右上角独立刷新一卡通与电费', (tester) async {
    SharedPreferences.setMockInitialValues({'user_username': 'student-a'});
    FlutterSecureStorage.setMockInitialValues({});
    final room = DormRoom(CampusWallet.buildings[4], '301');
    final card = Completer<Map<String, dynamic>>();
    final requests = <String>[];
    BalanceCardsSection.debugFetchCard = () {
      requests.add('card');
      return card.future;
    };
    BalanceCardsSection.debugFetchElectricity = (room) async {
      requests.add('electric');
      return const DormElectricity(yuan: 12.25, kwh: null);
    };
    await tester.runAsync(() async {
      await StorageService.saveCardBalanceCache(9.5);
      await room.save();
      await CampusWallet.saveElectricityCache(
          room, const DormElectricity(yuan: 8, kwh: null));
    });
    await tester.pumpWidget(const ProviderScope(
      child: MaterialApp(home: Scaffold(body: BalanceCardsSection())),
    ));
    await tester.pumpAndSettle();
    expect(find.text('李一 301'), findsOneWidget);
    expect(find.text('¥ 8.00'), findsOneWidget);
    await tester.tap(find.text('¥ 9.50'));
    await tester.pumpAndSettle();
    expect(
        tester
            .widget<CampusWalletPage>(find.byType(CampusWalletPage))
            .showElectricity,
        isFalse);
    expect(find.text('官方充值'), findsOneWidget);
    Navigator.of(tester.element(find.byType(CampusWalletPage))).pop();
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('刷新一卡通与电费余额'));
    await tester.pump();
    expect(requests, ['card']);
    card.complete({
      'data': {'balance': 11.5}
    });
    await tester.pumpAndSettle();
    expect(requests, ['card', 'electric']);
    expect(find.text('¥ 11.50'), findsOneWidget);
    expect(find.text('¥ 12.25'), findsOneWidget);
    expect(find.byType(CampusWalletPage), findsNothing);
  });

  testWidgets('重新绑定时清掉旧余额，读取新宿舍缓存', (tester) async {
    SharedPreferences.setMockInitialValues({'user_username': 'student-a'});
    FlutterSecureStorage.setMockInitialValues({});
    final oldRoom = DormRoom(CampusWallet.buildings.first, '201');
    final newRoom = DormRoom(CampusWallet.buildings[4], '301');
    await tester.runAsync(() async {
      await StorageService.saveCardBalanceCache(9);
      await oldRoom.save();
      await CampusWallet.saveElectricityCache(
          oldRoom, const DormElectricity(yuan: 3, kwh: null));
      await CampusWallet.saveElectricityCache(
          newRoom, const DormElectricity(yuan: 18.5, kwh: null));
    });
    await tester.pumpWidget(const ProviderScope(
      child: MaterialApp(home: Scaffold(body: BalanceCardsSection())),
    ));
    await tester.pumpAndSettle();
    expect(find.text('¥ 3.00'), findsOneWidget);
    await tester.runAsync(() async {
      await newRoom.save();
      await Future<void>.delayed(Duration.zero);
    });
    await tester.pumpAndSettle();
    expect(find.text('李一 301'), findsOneWidget);
    expect(find.text('¥ 18.50'), findsOneWidget);
    expect(find.text('¥ 3.00'), findsNothing);
  });

  testWidgets('账号变化时，仍挂载的余额卡只显示当前用户的余额', (tester) async {
    SharedPreferences.setMockInitialValues({'user_username': 'student-a'});
    FlutterSecureStorage.setMockInitialValues({});
    final container = ProviderContainer();
    addTearDown(container.dispose);

    await tester.runAsync(() => StorageService.saveCardBalanceCache(42.5));
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: const MaterialApp(
        home: Scaffold(body: BalanceCardsSection()),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('¥ 42.50'), findsOneWidget);

    await tester.runAsync(() async {
      final prefs = await SharedPreferences.getInstance();
      await StorageService.clearCardBalanceCache();
      await prefs.remove('user_username');
      await container.read(userConfigProvider.notifier).reload();
    });
    await tester.pumpAndSettle();
    expect(find.text('¥ 42.50'), findsNothing);
    expect(find.text('登录后查看'), findsOneWidget);

    await tester.runAsync(() async {
      await StorageService.saveCardBalanceCache(7);
      await container.read(userConfigProvider.notifier).update(
            const UserConfig(username: 'student-b'),
          );
    });
    await tester.pumpAndSettle();
    expect(find.text('¥ 7.00'), findsOneWidget);
    expect(find.text('¥ 42.50'), findsNothing);
  });
}
