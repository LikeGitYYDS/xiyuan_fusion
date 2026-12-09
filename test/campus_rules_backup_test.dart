import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xiyuan_pocket/services/campus_network/campus_monitor_rules.dart';
import 'package:xiyuan_pocket/services/campus_network/campus_monitor_windows.dart';
import 'package:xiyuan_pocket/services/campus_network/campus_rules_backup.dart';
import 'package:xiyuan_pocket/services/campus_network/campus_schedule.dart';

void main() {
  const rule = CampusScheduleRule(
    id: 'example_1',
    action: CampusScheduleAction.login,
    hour: 7,
    minute: 22,
    weekdays: {1, 4},
    operator: '@cmcc',
  );

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    CampusScheduleService.resetForTest();
  });

  test('round trips the portable schedule fields', () {
    final imported = CampusRulesBackup.decode(CampusRulesBackup.encode([rule]));
    expect(imported.single.toJson(), rule.toJson());
  });

  test('maps CampusLogin midnight and skips the disabled sentinel', () {
    final imported = CampusRulesBackup.decode('''
      {"type":"campus-login-config","config":{
        "scheduledLoginMinutes":0,
        "scheduledLogoutMinutes":1440,
        "operator":"@telecom",
        "user":"local-account",
        "password":"test-secret"
      }}
    ''');
    expect(imported.single.hour, 0);
    expect(imported.single.minute, 0);
    expect(imported.single.operator, '@telecom');
    expect(imported.single.enabled, isFalse);
    final portable = CampusRulesBackup.encode(imported);
    expect(portable, isNot(contains('local-account')));
    expect(portable, isNot(contains('test-secret')));
  });

  test('adds rules once and waits for user to enable them', () async {
    expect(await CampusRulesBackup.addDisabledRules([rule]), 1);
    expect(await CampusRulesBackup.addDisabledRules([rule]), 0);
    final saved = await CampusScheduleService.load();
    expect(saved.single.toJson(), rule.copyWith(enabled: false).toJson());
  });

  test('migrates independent CampusLogin weekday windows without credentials',
      () {
    const source = '''
      {"type":"campus-login-config","config":{
        "campusCheckWindows":[{"weekdays":[1,2],"start":470,"end":1380},
                              {"weekdays":[5],"start":0,"end":1380}],
        "password":"test-secret"
      }}
    ''';
    final windows = CampusRulesBackup.decodeWindows(source)!;
    expect(CampusRulesBackup.decode(source), isEmpty);
    expect(windows.first.weekdays, {1, 2});
    expect(windows.last.end, 1440);
    final output = CampusRulesBackup.encode([], windows: windows);
    expect(output, isNot(contains('test-secret')));
    expect(CampusRulesBackup.decodeWindows(output)!.first.start, 470);
  });

  test('rejects invalid weekday and reversed local windows', () {
    expect(
        () => CampusMonitorWindows.parse([
              {
                'weekdays': [7],
                'start': 1,
                'end': 2
              },
            ]),
        throwsFormatException);
    expect(
        () => CampusMonitorWindows.parse([
              {
                'weekdays': [1],
                'start': 1380,
                'end': 470
              },
            ]),
        throwsFormatException);
  });

  test('imports CampusLogin Wi-Fi allowlist without enabling automatic actions',
      () {
    const source = '''
      {"type":"campus-login-config","config":{
        "wifiCurfewAllowed":["Home Wi-Fi"],
        "wifiCurfewExcluded":["*"],
        "wifiCurfewWeakRssi":-75, "nightRestoreMinutes":460,
        "enableWifiCurfew":true, "enableNightOperatorSwitch":true,
        "password":"fixture-secret"
      }}
    ''';
    expect(CampusRulesBackup.decode(source), isEmpty);
    final rules = CampusRulesBackup.decodeMonitorRules(source)!;
    expect(rules.allow, ['Home Wi-Fi']);
    expect(rules.block, isEmpty);
    expect(rules.restoreMinute, 460);
    expect(rules.weakRssi, -75);
    expect(rules.wifiEnabled, isFalse);
    expect(rules.carrierEnabled, isFalse);

    final output = CampusRulesBackup.encode([], monitorRules: rules);
    expect(output, isNot(contains('fixture-secret')));
    expect(
        CampusRulesBackup.decodeMonitorRules(output)!.toJson(), rules.toJson());
  });

  test('restores saved rules while portable backups require explicit enable',
      () async {
    const active = CampusMonitorRules(carrierEnabled: true, wifiEnabled: true);
    await active.save();
    expect((await CampusMonitorRules.load()).wifiEnabled, isTrue);
    final output = CampusRulesBackup.encode([], monitorRules: active);
    expect(CampusRulesBackup.decodeMonitorRules(output)!.wifiEnabled, isFalse);
    expect(
        CampusRulesBackup.decodeMonitorRules(output)!.carrierEnabled, isFalse);
  });
}
