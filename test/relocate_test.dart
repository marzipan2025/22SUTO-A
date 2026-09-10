import 'package:flutter_test/flutter_test.dart';
import 'package:suto_a/source_store.dart';

/// 원본이 바뀐 뒤 읽던 자리를 어디로 옮기는지.
///
/// 문장 번호는 글이 조금만 바뀌어도 밀린다. 이 규칙이 틀리면 갱신한 순간
/// 엉뚱한 데서 이어 읽는다 — 조용히 틀리는 자리라 여기서 잡는다.
///
/// 문장은 넉넉히 길게 쓴다. 짧은 조각은 문장 나누기가 한 덩어리로 합치므로
/// (한국어 기준 40~120자), 짧게 쓰면 한 줄이 한 칸이라는 전제가 깨진다.
void main() {
  const lang = 'auto';

  const a = '도서관 근처의 호젓한 카페 구석 자리에 앉아 따뜻한 차 한 잔을 사이에 두고 노인과 마주 앉았다.';
  const b = '화장실에서의 어수선했던 소동이 조금씩 가라앉는 듯했고 나는 김이 피어오르는 찻잔을 앞으로 밀어놓았다.';
  const c = '할아버지 아까 열람실에서 소동이 있었을 때 저도 모르게 주머니를 뒤졌고 명함을 보고 크게 놀랐습니다.';
  const d = '노인은 한참을 말없이 창밖을 바라보다가 천천히 고개를 끄덕이며 옛일을 들려주기 시작했습니다.';
  const e = '그 이야기는 이십 년 전의 유산과 한 노병의 고백으로 이어졌고 나는 숨을 죽인 채 오래 들었다.';

  String glue(List<String> lines) => lines.join('\n');

  test('다섯 줄이 다섯 칸이 된다 (아래 시험들의 전제)', () {
    expect(unitsOf(glue([a, b, c, d, e]), lang).length, 5);
  });

  test('뒤에만 덧붙으면 번호가 그대로다', () {
    expect(
      relocateIndex(
        oldText: glue([a, b, c, d, e]),
        newText: glue([a, b, c, d, e, '여섯째 문장이 새로 붙었고 이야기는 조금 더 이어지며 다음 장면으로 천천히 넘어가고 있었다.']),
        lastIndex: 2,
        langChoice: lang,
      ),
      2,
    );
  });

  test('앞에 끼어들면 읽던 문장을 따라 번호가 밀린다', () {
    expect(
      relocateIndex(
        oldText: glue([a, b, c, d, e]),
        newText: glue(['이 글은 나중에 앞에 덧붙인 머리말이며 그 자체로 한 덩어리를 이루기에 넉넉한 길이를 가진다.', a, b, c, d, e]),
        lastIndex: 2,
        langChoice: lang,
      ),
      3,
    );
  });

  test('앞이 지워지면 번호가 당겨진다', () {
    expect(
      relocateIndex(
        oldText: glue([a, b, c, d, e]),
        newText: glue([c, d, e]),
        lastIndex: 3,
        langChoice: lang,
      ),
      1,
    );
  });

  test('읽던 문장이 사라지면 바뀌기 시작한 자리로 간다', () {
    expect(
      relocateIndex(
        oldText: glue([a, b, c, d, e]),
        newText: glue([a, b, '셋째 자리의 이야기가 통째로 다시 쓰였고 이제는 전혀 다른 장면이 그 자리를 차지하고 있다.']),
        lastIndex: 2,
        langChoice: lang,
      ),
      2,
    );
  });

  test('새 글이 짧아도 범위를 넘지 않는다', () {
    final now = '아주 짧아진 글이며 이제 한 덩어리만 남아 있고 더 읽을 것이 없다는 뜻이 되겠다.';
    final at = relocateIndex(
      oldText: glue([a, b, c, d, e]),
      newText: now,
      lastIndex: 4,
      langChoice: lang,
    );
    expect(at, greaterThanOrEqualTo(0));
    expect(at, lessThan(unitsOf(now, lang).length));
  });

  test('처음부터 듣던 글은 그대로 처음이다', () {
    expect(
      relocateIndex(
        oldText: glue([a, b, c]),
        newText: glue([a, b, c, d]),
        lastIndex: 0,
        langChoice: lang,
      ),
      0,
    );
  });

  test('새 글이 비면 처음으로 돌아간다', () {
    expect(
      relocateIndex(
        oldText: glue([a, b, c]),
        newText: '   ',
        lastIndex: 2,
        langChoice: lang,
      ),
      0,
    );
  });
}
