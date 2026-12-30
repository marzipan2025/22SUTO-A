/// 쓰다가 앱이 죽어도 있던 파일이 깨지지 않게 쓴다.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

final Map<String, Future<void>> _queues = {};

/// [value] 를 JSON 으로 [path] 에 쓴다.
///
///  · 옆에 다 쓴 뒤 이름을 바꿔 끼운다 — 도중에 죽어도 옛것이 온전하다.
///  · 같은 파일에 쓰는 일은 줄을 세운다 — 겹쳐 쓰면 두 벌이 뒤섞인다.
///  · 딴 일꾼이 한다 — 글 목록은 본문을 통째로 담아 수 MB 까지 자라는데,
///    읽는 동안 문장마다 저장하므로 화면 그리는 스레드에서 하면 걸린다.
Future<void> writeJsonSafely(String path, Object? value) {
  final next = (_queues[path] ?? Future<void>.value())
      .then((_) => Isolate.run(() => _write(path, value)));
  _queues[path] = next.catchError((_) {});
  return next;
}

void _write(String path, Object? value) {
  final tmp = File('$path.tmp');
  tmp.writeAsStringSync(jsonEncode(value), flush: true);
  tmp.renameSync(path);
}
