import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:suto_a/helper.dart';
import 'package:suto_a/safe_write.dart';
import 'package:suto_a/sentence_splitter.dart';

/// 소스가 어디서 왔는지
enum SourceKind {
  clipboard, // 붙여넣기 · 다른 앱에서 공유받은 글
  file, // 문서 파일에서 뽑아낸 글
}

/// 입력 화면 목록에 쌓이는 항목 하나.
///
/// 파일은 경로가 아니라 **뽑아낸 텍스트를 그대로 들고 있는다**.
/// 원본이 지워지거나 옮겨져도, 앱을 다시 켜서 접근 권한이 풀려도
/// 목록이 깨지지 않게 하기 위해서다.
class SourceItem {
  SourceItem({
    required this.id,
    required this.kind,
    required this.text,
    this.fileName,
    required this.addedAt,
    this.lastIndex = 0,
    this.lastFilePath,
    this.loading = false,
    this.uri,
    this.sourceModified = 0,
    this.sourceSize = 0,
  });

  final String id;
  final SourceKind kind;
  final String text;
  final String? fileName; // kind == file 일 때만 채운다
  final DateTime addedAt;

  /// 마지막으로 재생하던 문장 번호. 앱을 꺼도 남는다.
  int lastIndex;

  /// 그 문장의 음성 파일 경로.
  /// 앱을 다시 켰을 때 이 한 개만 남기고 나머지 대기열은 지운다.
  String? lastFilePath;

  /// 이 글을 가져온 원본을 가리키는 자리표.
  ///
  /// 글은 통째로 들고 있지만(원본이 사라져도 읽을 수 있게), 이 자리표를 함께
  /// 두면 나중에 "원본이 바뀌었나" 물을 수 있다. 고를 때 지속 권한을 붙여
  /// 두므로 앱을 껐다 켜도 살아 있다. 붙이지 못했으면 null 이고, 그때는
  /// 갱신 단추가 뜨지 않는다.
  final String? uri;

  /// 가져올 때 원본이 밝힌 '마지막으로 고친 때'와 크기.
  /// 다시 물어 이 둘과 견주는 것으로 바뀌었는지 안다 — 글을 받아 볼 것 없이.
  final int sourceModified;
  final int sourceSize;

  /// 글은 아직 오는 중이고 이름만 아는 상태.
  ///
  /// 구글 문서는 드라이브에서 받아 뽑아내는 데 몇 초가 걸린다. 그동안 화면이
  /// 아무 일도 없는 것처럼 보이지 않도록, 고른 즉시 이름만 단 칸을 세워 두고
  /// 글이 오면 채운다. **저장하지 않는다** — 받다 만 칸이 다음에 켰을 때
  /// 남아 있으면 안 된다.
  final bool loading;

  /// 셀에 보여줄 문구 — 파일은 파일명, 붙여넣기는 본문 앞부분
  String get label {
    if (kind == SourceKind.file && (fileName?.isNotEmpty ?? false)) {
      return fileName!;
    }
    // 줄바꿈이 많으면 미리보기가 들쭉날쭉해지므로 공백 한 칸으로 눌러준다
    return text.replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  Map<String, Object?> toJson() => {
        'id': id,
        'kind': kind.name,
        'text': text,
        'fileName': fileName,
        'addedAt': addedAt.toIso8601String(),
        'lastIndex': lastIndex,
        'lastFilePath': lastFilePath,
        'uri': uri,
        'sourceModified': sourceModified,
        'sourceSize': sourceSize,
      };

  static SourceItem? fromJson(Map<String, Object?> j) {
    final text = j['text']?.toString();
    if (text == null || text.isEmpty) return null;
    return SourceItem(
      id: j['id']?.toString() ?? DateTime.now().microsecondsSinceEpoch.toString(),
      kind: j['kind']?.toString() == 'file' ? SourceKind.file : SourceKind.clipboard,
      text: text,
      fileName: j['fileName']?.toString(),
      addedAt:
          DateTime.tryParse(j['addedAt']?.toString() ?? '') ?? DateTime.now(),
      lastIndex: (j['lastIndex'] as num?)?.toInt() ?? 0,
      lastFilePath: j['lastFilePath']?.toString(),
      uri: j['uri']?.toString(),
      sourceModified: (j['sourceModified'] as num?)?.toInt() ?? 0,
      sourceSize: (j['sourceSize'] as num?)?.toInt() ?? 0,
    );
  }

  static String newId() =>
      DateTime.now().microsecondsSinceEpoch.toRadixString(36);
}

Future<File> _storeFile() async {
  final dir = await getApplicationDocumentsDirectory();
  return File('${dir.path}/sources.json');
}

/// 저장해 둔 목록을 불러온다. 파일이 없으면 빈 목록, **깨졌으면 null.**
///
/// 둘을 가려야 한다. 켤 때 '목록에 없는 글의 음성' 을 치우는데, 못 읽은 것을
/// 빈 목록으로 알면 만들어둔 음성을 통째로 지운다.
Future<List<SourceItem>?> loadSources() async {
  File? broken;
  try {
    final f = await _storeFile();
    if (!await f.exists()) return [];
    broken = f;
    final raw = jsonDecode(await f.readAsString());
    if (raw is! List) throw const FormatException('목록이 아니다');
    return raw
        .whereType<Map>()
        .map((m) => SourceItem.fromJson(m.map((k, v) => MapEntry('$k', v))))
        .whereType<SourceItem>()
        .toList();
  } catch (e, st) {
    logger.e('소스 목록 불러오기 실패', error: e, stackTrace: st);
    // 다음 저장이 덮어쓰기 전에 옆에 치워 둔다. 글은 건져 볼 수 있다.
    try {
      await broken?.rename('${broken.path}.broken');
    } catch (_) {}
    return null;
  }
}

/// 깨져서 치워 둔 옛 목록이 남아 있나.
///
/// 그동안은 '목록에 없는 글의 음성' 을 지우지 않는다. 다음에 켤 때는 목록이
/// 멀쩡히 비어 있는 것으로 보여, 그때 옛 글의 음성이 모두 지워진다.
Future<bool> hasBrokenSources() async =>
    File('${(await _storeFile()).path}.broken').exists();

Future<void> saveSources(List<SourceItem> items) async {
  try {
    final f = await _storeFile();
    await writeJsonSafely(f.path, [
      // 받다 만 칸은 남기지 않는다
      for (final e in items)
        if (!e.loading) e.toJson(),
    ]);
  } catch (e, st) {
    logger.e('소스 목록 저장 실패', error: e, stackTrace: st);
  }
}

/// 원본이 바뀐 뒤, 읽던 자리를 새 글에서 다시 찾는다.
///
/// 문장 번호는 글이 조금만 바뀌어도 밀린다. 그대로 두면 엉뚱한 데서 이어
/// 읽으므로 **읽고 있던 그 문장**을 새 목록에서 찾아 그리로 옮긴다.
///
/// 뒤에만 덧붙은 글(챕터가 늘어나는 글)은 앞이 그대로라 번호도 그대로다 —
/// 가장 흔한 경우가 가장 값싸게 끝난다.
int relocateIndex({
  required String oldText,
  required String newText,
  required int lastIndex,
  required String langChoice,
}) {
  final newUnits = unitsOf(newText, langChoice);
  if (newUnits.isEmpty) return 0;
  if (lastIndex <= 0) return 0;

  final oldUnits = unitsOf(oldText, langChoice);
  var common = 0;
  while (common < oldUnits.length &&
      common < newUnits.length &&
      oldUnits[common] == newUnits[common]) {
    common++;
  }
  // 바뀐 데보다 앞에 있었으면 번호가 그대로다
  if (lastIndex < common) return lastIndex;

  // 읽고 있던 문장이 새 글 어딘가에 그대로 있으면 그 자리로
  if (lastIndex < oldUnits.length) {
    final found = newUnits.indexOf(oldUnits[lastIndex], common);
    if (found >= 0) return found;
  }
  // 못 찾으면 바뀌기 시작한 자리에서 다시 듣는다
  return common.clamp(0, newUnits.length - 1);
}

/// 재생기와 **같은 방식으로** 문장을 나눈다.
/// 다르게 나누면 여기서 찾은 번호가 재생기에서 어긋난다.
List<String> unitsOf(String text, String langChoice) {
  final cleaned = cleanText(text).trim();
  if (cleaned.isEmpty) return const [];
  final lang = (langChoice == 'auto' || langChoice == 'na')
      ? detectLang(cleaned)
      : langChoice;
  return splitUnits(cleaned, lang);
}
