import 'package:flutter_test/flutter_test.dart';
import 'package:suto_a/helper.dart';

void main() {
  test('빠른 코어만 센다', () {
    // 빠른 것 둘 + 느린 것 여섯 (A142)
    expect(fastCores([...List.filled(6, 2000000), 2800000, 2800000]), 2);
    // 아주 빠른 것 하나 + 빠른 것 셋 + 느린 것 넷
    expect(
        fastCores([
          ...List.filled(4, 2000000),
          ...List.filled(3, 2800000),
          3200000,
        ]),
        4);
    // 아주 빠른 것 하나만 있어도 둘은 쓴다
    expect(fastCores([...List.filled(7, 1800000), 3000000]), 2);
    // 다 같으면 넷까지만
    expect(fastCores(List.filled(8, 2000000)), 4);
    expect(fastCores([]), 2);
  });
}
