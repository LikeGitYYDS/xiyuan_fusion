import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xiyuan_pocket/services/countdown_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('倒数日支持置顶、重载、更新和删除', () async {
    SharedPreferences.setMockInitialValues({});
    final store = CountdownStore.instance;
    final now = DateTime(2026, 12, 7);
    await store.load();
    final exam =
        CountdownItem(id: 'exam', title: '考试', date: DateTime(2026, 12, 9));
    final trip =
        CountdownItem(id: 'trip', title: '出发', date: DateTime(2026, 12, 8));
    expect(await store.add(exam), isTrue);
    expect(await store.add(trip), isTrue);
    expect(store.sorted(now).first.id, 'trip');
    expect(await store.update(exam.copyWith(pinned: true)), isTrue);
    await store.load();
    expect(store.sorted(now).first.id, 'exam');
    expect(store.sorted(now).first.daysFrom(now), 2);
    await store.remove('exam');
    await store.load();
    expect(store.items.single.id, 'trip');
  });
}
