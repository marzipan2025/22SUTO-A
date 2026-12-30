import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suto_a/source_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late File store;

  setUp(() {
    root = Directory.systemTemp.createTempSync('suto_store');
    store = File('${root.path}/sources.json');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            (_) async => root.path);
  });
  tearDown(() => root.deleteSync(recursive: true));

  SourceItem item(String id, String text, {bool loading = false}) => SourceItem(
      id: id,
      kind: SourceKind.clipboard,
      text: text,
      addedAt: DateTime(2026),
      loading: loading);

  test('겹쳐 저장해도 마지막 것이 온전히 남는다', () async {
    await Future.wait([
      for (var i = 1; i <= 20; i++)
        saveSources([item('a', '가' * (20000 - i * 900)), item('b', '$i')]),
    ]);
    final back = await loadSources();
    expect(back!.last.text, '20');
    expect(root.listSync().length, 1);
  });

  test('목록이 없는 것과 깨진 것을 가린다', () async {
    expect(await loadSources(), isEmpty);
    final half = jsonEncode([item('a', '글').toJson()]);
    store.writeAsStringSync(half.substring(0, half.length ~/ 2));
    expect(await loadSources(), isNull);
    // 덮어쓰이기 전에 치워 둔다
    expect(File('${store.path}.broken').existsSync(), isTrue);
    // 다음에 켜면 빈 목록으로 보이지만, 옛 음성을 치우면 안 되는 줄은 안다
    expect(await loadSources(), isEmpty);
    expect(await hasBrokenSources(), isTrue);
  });

  test('받다 만 칸은 저장하지 않는다', () async {
    await saveSources([item('a', '글'), item('b', '', loading: true)]);
    expect(jsonDecode(store.readAsStringSync()), hasLength(1));
  });
}
