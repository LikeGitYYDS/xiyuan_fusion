// 原生 FFI 联调探针（不属于默认测试套件：文件名不以 _test.dart 结尾，
// 只有显式 `flutter test test/native_ffi_probe.dart` 才会执行）。
//
// 作用：在真实 Windows 进程里加载 rust/target/release/campus_network_ffi.dll，
// 验证 C ABI 契约（version / detect）与 Dart 侧 JSON 解析是否对齐。
import 'package:flutter_test/flutter_test.dart';
import 'package:xiyuan_pocket/services/campus_network/campus_network_bridge.dart';
import 'package:xiyuan_pocket/services/campus_network/campus_network_engine.dart';
import 'package:xiyuan_pocket/services/campus_network/campus_network_types.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('原生 DLL 可加载并返回版本号', () async {
    final bridge = CampusNetworkBridge.instance;
    final available = await bridge.isAvailable();
    // ignore: avoid_print
    print('nativeAvailable=$available lib=${bridge.libPath} '
        'loadError=${bridge.loadError} version=${bridge.version}');
    expect(available, isTrue,
        reason: '需要先构建 rust/target/release/campus_network_ffi.dll');
    expect(bridge.version, isNotNull);
    expect(bridge.version, isNotEmpty);
  });

  test('原生 detect 返回可解析的 PortalStatus', () async {
    await CampusNetworkEngine.init();
    // ignore: avoid_print
    print('engine.nativeAvailable=${CampusNetworkEngine.nativeAvailable} '
        'nativeError=${CampusNetworkEngine.nativeError}');
    expect(CampusNetworkEngine.nativeAvailable, isTrue);

    final snapshot = await CampusNetworkEngine.detect();
    // ignore: avoid_print
    print('status=${snapshot.status.name} fromNative=${snapshot.fromNative} '
        'reachable=${snapshot.reachable} loginAvailable=${snapshot.loginAvailable} '
        'online=${snapshot.online} errorKind=${snapshot.errorKind} '
        'message=${snapshot.message}');
    expect(snapshot.fromNative, isTrue);
    expect(snapshot.status, isNot(CampusNetStatus.unknown));
  }, timeout: const Timeout(Duration(minutes: 2)));
}