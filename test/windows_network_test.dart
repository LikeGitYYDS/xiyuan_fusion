import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xiyuan_pocket/services/campus_network/campus_network_engine.dart';
import 'package:xiyuan_pocket/services/windows_network_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('xiyuan_pocket/desktop_shell');

  setUp(() {
    WindowsNetworkService.debugChannel = channel;
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    WindowsNetworkService.debugChannel = null;
  });

  void mockChannel(Future<Object?> Function(MethodCall call) handler) {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, handler);
  }

  test('枚举适配器解析名称/类型/地址/DNS', () async {
    mockChannel((call) async {
      expect(call.method, 'listNetworkAdapters');
      return <Object?>[
        <Object?, Object?>{
          'name': 'WLAN',
          'description': 'Intel Wi-Fi 6E AX211',
          'wireless': true,
          'up': true,
          'ipv4': '192.168.1.23',
          'gateway': '192.168.1.1',
          'dns': <Object?>['223.5.5.5'],
        },
        <Object?, Object?>{
          'name': '以太网',
          'description': 'Realtek PCIe GbE Family Controller',
          'wireless': false,
          'up': false,
          'ipv4': '',
          'gateway': '',
          'dns': <Object?>[],
        },
      ];
    });
    final adapters = await WindowsNetworkService.listAdapters();
    expect(adapters, hasLength(2));
    expect(adapters.first.name, 'WLAN');
    expect(adapters.first.wireless, isTrue);
    expect(adapters.first.up, isTrue);
    expect(adapters.first.typeLabel, '无线');
    expect(adapters.first.statusLabel, '已连接');
    expect(adapters.first.dns, ['223.5.5.5']);
    expect(adapters.last.wireless, isFalse);
    expect(adapters.last.statusLabel, '未连接');
  });

  test('静态 DNS 转发参数并返回服务端错误', () async {
    final calls = <MethodCall>[];
    mockChannel((call) async {
      calls.add(call);
      return <Object?, Object?>{'ok': false, 'message': 'netsh 设置 DNS 失败'};
    });
    final error = await WindowsNetworkService.setDns('WLAN', ['223.5.5.5', '119.29.29.29']);
    expect(error, 'netsh 设置 DNS 失败');
    expect(calls.single.method, 'setAdapterDns');
    final args = calls.single.arguments as Map<Object?, Object?>;
    expect(args['name'], 'WLAN');
    expect(args['servers'], ['223.5.5.5', '119.29.29.29']);
  });

  test('恢复 DHCP 成功返回 null', () async {
    mockChannel((call) async {
      expect(call.method, 'setAdapterDnsDhcp');
      return <Object?, Object?>{'ok': true};
    });
    expect(await WindowsNetworkService.setDnsDhcp('以太网'), isNull);
  });

  test('出站网卡偏好可持久化与清除', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    expect(CampusNetworkEngine.outboundAdapterIp, isNull);
    await CampusNetworkEngine.setOutboundAdapterIp('10.10.20.5');
    expect(CampusNetworkEngine.outboundAdapterIp, '10.10.20.5');
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('campus_outbound_adapter_ip'), '10.10.20.5');
    await CampusNetworkEngine.setOutboundAdapterIp(null);
    expect(CampusNetworkEngine.outboundAdapterIp, isNull);
    expect(prefs.getString('campus_outbound_adapter_ip'), isNull);
  });
}