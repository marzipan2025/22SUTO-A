import 'dart:io';
import 'dart:convert';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter_onnxruntime/flutter_onnxruntime.dart';
import 'package:logger/logger.dart';

/// 릴리스에서도 경고와 오류만은 남긴다.
///
/// logger 의 기본 필터([DevelopmentFilter])는 디버그 빌드에서만 찍는다.
/// 그래서 폰에 깔린 앱이 넘어져도 logcat 에 한 줄도 남지 않아, 무슨 일이
/// 있었는지 알 길이 없었다 — 모델을 세우다 넘어진 자리를 찾는 데 이것이
/// 가장 큰 걸림돌이었다.
///
/// 시시콜콜한 것(d·i)은 그대로 디버그에서만 본다. 릴리스에서 늘 찍으면
/// 문장마다 로그가 쌓여 정작 봐야 할 것이 묻힌다.
class _WarningsInRelease extends LogFilter {
  @override
  bool shouldLog(LogEvent event) =>
      kDebugMode || event.level.index >= Level.warning.index;
}

final logger = Logger(
  filter: _WarningsInRelease(),
  printer: PrettyPrinter(methodCount: 0, errorMethodCount: 5, lineLength: 80),
);

// Available languages for multilingual TTS
const List<String> availableLangs = ['en', 'ko', 'ja', 'ar', 'bg', 'cs', 'da', 'de', 'el', 'es', 'et', 'fi', 'fr', 'hi', 'hr', 'hu', 'id', 'it', 'lt', 'lv', 'nl', 'pl', 'pt', 'ro', 'ru', 'sk', 'sl', 'sv', 'tr', 'uk', 'vi', 'na'];

bool isValidLang(String lang) => availableLangs.contains(lang);

// Hangul Jamo constants for NFKD decomposition
const int _hangulSyllableBase = 0xAC00;
const int _hangulSyllableEnd = 0xD7A3;
const int _leadingJamoBase = 0x1100;
const int _vowelJamoBase = 0x1161;
const int _trailingJamoBase = 0x11A7;
const int _vowelCount = 21;
const int _trailingCount = 28;

/// Decompose a Hangul syllable into Jamo (NFKD-like decomposition)
List<int> _decomposeHangulSyllable(int codePoint) {
  if (codePoint < _hangulSyllableBase || codePoint > _hangulSyllableEnd) {
    return [codePoint];
  }

  final syllableIndex = codePoint - _hangulSyllableBase;
  final leadingIndex = syllableIndex ~/ (_vowelCount * _trailingCount);
  final vowelIndex =
      (syllableIndex % (_vowelCount * _trailingCount)) ~/ _trailingCount;
  final trailingIndex = syllableIndex % _trailingCount;

  final result = <int>[
    _leadingJamoBase + leadingIndex,
    _vowelJamoBase + vowelIndex,
  ];

  if (trailingIndex > 0) {
    result.add(_trailingJamoBase + trailingIndex);
  }

  return result;
}

/// Common Latin character decompositions (NFKD) for es, pt, fr
const Map<int, List<int>> _latinDecompositions = {
  // Uppercase with acute accent
  0x00C1: [0x0041, 0x0301], // Á → A + ́
  0x00C9: [0x0045, 0x0301], // É → E + ́
  0x00CD: [0x0049, 0x0301], // Í → I + ́
  0x00D3: [0x004F, 0x0301], // Ó → O + ́
  0x00DA: [0x0055, 0x0301], // Ú → U + ́
  // Lowercase with acute accent
  0x00E1: [0x0061, 0x0301], // á → a + ́
  0x00E9: [0x0065, 0x0301], // é → e + ́
  0x00ED: [0x0069, 0x0301], // í → i + ́
  0x00F3: [0x006F, 0x0301], // ó → o + ́
  0x00FA: [0x0075, 0x0301], // ú → u + ́
  // Grave accent
  0x00C0: [0x0041, 0x0300], // À → A + ̀
  0x00C8: [0x0045, 0x0300], // È → E + ̀
  0x00CC: [0x0049, 0x0300], // Ì → I + ̀
  0x00D2: [0x004F, 0x0300], // Ò → O + ̀
  0x00D9: [0x0055, 0x0300], // Ù → U + ̀
  0x00E0: [0x0061, 0x0300], // à → a + ̀
  0x00E8: [0x0065, 0x0300], // è → e + ̀
  0x00EC: [0x0069, 0x0300], // ì → i + ̀
  0x00F2: [0x006F, 0x0300], // ò → o + ̀
  0x00F9: [0x0075, 0x0300], // ù → u + ̀
  // Circumflex
  0x00C2: [0x0041, 0x0302], // Â → A + ̂
  0x00CA: [0x0045, 0x0302], // Ê → E + ̂
  0x00CE: [0x0049, 0x0302], // Î → I + ̂
  0x00D4: [0x004F, 0x0302], // Ô → O + ̂
  0x00DB: [0x0055, 0x0302], // Û → U + ̂
  0x00E2: [0x0061, 0x0302], // â → a + ̂
  0x00EA: [0x0065, 0x0302], // ê → e + ̂
  0x00EE: [0x0069, 0x0302], // î → i + ̂
  0x00F4: [0x006F, 0x0302], // ô → o + ̂
  0x00FB: [0x0075, 0x0302], // û → u + ̂
  // Tilde
  0x00C3: [0x0041, 0x0303], // Ã → A + ̃
  0x00D1: [0x004E, 0x0303], // Ñ → N + ̃
  0x00D5: [0x004F, 0x0303], // Õ → O + ̃
  0x00E3: [0x0061, 0x0303], // ã → a + ̃
  0x00F1: [0x006E, 0x0303], // ñ → n + ̃
  0x00F5: [0x006F, 0x0303], // õ → o + ̃
  // Diaeresis/Umlaut
  0x00C4: [0x0041, 0x0308], // Ä → A + ̈
  0x00CB: [0x0045, 0x0308], // Ë → E + ̈
  0x00CF: [0x0049, 0x0308], // Ï → I + ̈
  0x00D6: [0x004F, 0x0308], // Ö → O + ̈
  0x00DC: [0x0055, 0x0308], // Ü → U + ̈
  0x00E4: [0x0061, 0x0308], // ä → a + ̈
  0x00EB: [0x0065, 0x0308], // ë → e + ̈
  0x00EF: [0x0069, 0x0308], // ï → i + ̈
  0x00F6: [0x006F, 0x0308], // ö → o + ̈
  0x00FC: [0x0075, 0x0308], // ü → u + ̈
  // Cedilla
  0x00C7: [0x0043, 0x0327], // Ç → C + ̧
  0x00E7: [0x0063, 0x0327], // ç → c + ̧
};

/// Apply NFKD-like decomposition (Hangul + Latin accented characters)
String _applyNfkdDecomposition(String text) {
  final result = <int>[];
  for (final codePoint in text.runes) {
    // Check Hangul first
    if (codePoint >= _hangulSyllableBase && codePoint <= _hangulSyllableEnd) {
      result.addAll(_decomposeHangulSyllable(codePoint));
    }
    // Check Latin decomposition
    else if (_latinDecompositions.containsKey(codePoint)) {
      result.addAll(_latinDecompositions[codePoint]!);
    }
    // Keep as-is
    else {
      result.add(codePoint);
    }
  }
  return String.fromCharCodes(result);
}

String preprocessText(String text, String lang) {
  // Apply NFKD-like decomposition (especially for Hangul syllables → Jamo)
  text = _applyNfkdDecomposition(text);

  // Remove emojis
  text = text.replaceAll(
      RegExp(
        r'[\u{1F600}-\u{1F64F}]|[\u{1F300}-\u{1F5FF}]|[\u{1F680}-\u{1F6FF}]|'
        r'[\u{1F700}-\u{1F77F}]|[\u{1F780}-\u{1F7FF}]|[\u{1F800}-\u{1F8FF}]|'
        r'[\u{1F900}-\u{1F9FF}]|[\u{1FA00}-\u{1FA6F}]|[\u{1FA70}-\u{1FAFF}]|'
        r'[\u{2600}-\u{26FF}]|[\u{2700}-\u{27BF}]|[\u{1F1E6}-\u{1F1FF}]',
        unicode: true,
      ),
      '');

  // Replace various dashes and symbols
  const replacements = {
    '–': '-',
    '‑': '-',
    '—': '-',
    '_': ' ',
    '\u201C': '"',
    '\u201D': '"',
    '\u2018': "'",
    '\u2019': "'",
    '´': "'",
    '`': "'",
    '[': ' ',
    ']': ' ',
    '|': ' ',
    '/': ' ',
    '#': ' ',
    '→': ' ',
    '←': ' ',
  };
  for (final entry in replacements.entries) {
    text = text.replaceAll(entry.key, entry.value);
  }

  // Remove special symbols
  text = text.replaceAll(RegExp(r'[♥☆♡©\\]'), '');

  // Replace known expressions
  text = text.replaceAll('@', ' at ');
  text = text.replaceAll('e.g.,', 'for example, ');
  text = text.replaceAll('i.e.,', 'that is, ');

  // Fix spacing around punctuation
  text = text.replaceAll(' ,', ',');
  text = text.replaceAll(' .', '.');
  text = text.replaceAll(' !', '!');
  text = text.replaceAll(' ?', '?');
  text = text.replaceAll(' ;', ';');
  text = text.replaceAll(' :', ':');
  text = text.replaceAll(" '", "'");

  // Remove duplicate quotes
  while (text.contains('""')) text = text.replaceAll('""', '"');
  while (text.contains("''")) text = text.replaceAll("''", "'");
  while (text.contains('``')) text = text.replaceAll('``', '`');

  // Remove extra spaces
  text = text.replaceAll(RegExp(r'\s+'), ' ').trim();

  // Add period if needed
  if (text.isNotEmpty &&
      !RegExp(r'[.!?;:,\x27\x22\u2018\u2019)\]}…。」』】〉》›»]$').hasMatch(text)) {
    text += '.';
  }

  // Validate language
  if (!isValidLang(lang)) {
    throw ArgumentError(
        'Invalid language: $lang. Available: ${availableLangs.join(", ")}');
  }

  // Wrap text with language tags
  text = '<$lang>$text</$lang>';

  return text;
}

class UnicodeProcessor {
  final Map<int, int> indexer;

  UnicodeProcessor._(this.indexer);

  static Future<UnicodeProcessor> load(String path) async {
    final json = jsonDecode(await File(path).readAsString());

    final indexer = json is List
        ? {
            for (var i = 0; i < json.length; i++)
              if (json[i] is int && json[i] >= 0) i: json[i] as int
          }
        : (json as Map<String, dynamic>)
            .map((k, v) => MapEntry(int.parse(k), v as int));

    return UnicodeProcessor._(indexer);
  }

  Map<String, dynamic> call(List<String> textList, List<String> langList) {
    // Preprocess texts with language tags
    final processedTexts = <String>[];
    for (var i = 0; i < textList.length; i++) {
      processedTexts.add(preprocessText(textList[i], langList[i]));
    }

    final lengths = processedTexts.map((t) => t.runes.length).toList();
    final maxLen = lengths.reduce(math.max);

    final textIds = processedTexts.map((text) {
      final row = List<int>.filled(maxLen, 0);
      final runes = text.runes.toList();
      for (var i = 0; i < runes.length; i++) {
        row[i] = indexer[runes[i]] ?? 0;
      }
      return row;
    }).toList();

    return {'textIds': textIds, 'textMask': _lengthToMask(lengths)};
  }

  List<List<List<double>>> _lengthToMask(List<int> lengths, [int? maxLen]) {
    maxLen ??= lengths.reduce(math.max);
    return lengths
        .map((len) => [List.generate(maxLen!, (i) => i < len ? 1.0 : 0.0)])
        .toList();
  }
}

class Style {
  final OrtValue ttl, dp;
  final List<int> ttlShape, dpShape;
  Style(this.ttl, this.dp, this.ttlShape, this.dpShape);
}

/// 만들던 문장이 더는 필요 없어져 중간에 그만뒀다.
class SynthCancelled implements Exception {
  const SynthCancelled();
  @override
  String toString() => 'Synthesis cancelled';
}

class TextToSpeech {
  final Map<String, dynamic> cfgs;
  final UnicodeProcessor textProcessor;
  final OrtSession dpOrt, textEncOrt, vectorEstOrt, vocoderOrt;
  final int sampleRate, baseChunkSize, chunkCompressFactor, ldim;

  TextToSpeech(this.cfgs, this.textProcessor, this.dpOrt, this.textEncOrt,
      this.vectorEstOrt, this.vocoderOrt)
      : sampleRate = cfgs['ae']['sample_rate'],
        baseChunkSize = cfgs['ae']['base_chunk_size'],
        chunkCompressFactor = cfgs['ttl']['chunk_compress_factor'],
        ldim = cfgs['ttl']['latent_dim'];

  /// [cancelled] 가 참이 되면 다음 확산 단계에서 [SynthCancelled] 를 던진다.
  /// 한 문장이 몇 초씩 걸리므로, 자리를 옮겼는데도 옛 문장을 끝까지 만들고
  /// 있으면 그만큼 새 자리가 늦게 들린다.
  Future<({Float32List wav, double duration})> call(
      String text, String lang, Style style, int totalStep,
      {double speed = 1.05,
      double silenceDuration = 0.3,
      bool Function()? cancelled}) async {
    final maxLen = (lang == 'ko' || lang == 'ja') ? 120 : 300;
    final chunks = _chunkText(text, maxLen: maxLen);

    // 조각마다 만든 소리를 모았다가 마지막에 한 번만 잇는다.
    // 조각이 늘 때마다 앞의 것을 통째로 새로 베끼면, 긴 문장에서
    // 수십만 개짜리 배열을 몇 번이고 다시 만들게 된다.
    final parts = <Float32List>[];
    double durCat = 0;
    for (var i = 0; i < chunks.length; i++) {
      final result = await _infer([chunks[i]], [lang], style, totalStep,
          speed: speed, cancelled: cancelled);
      parts.add(result.wav);
      durCat += result.duration + (i > 0 ? silenceDuration : 0);
    }

    final gap = (silenceDuration * sampleRate).floor();
    final total = parts.fold<int>(0, (n, p) => n + p.length) +
        gap * (parts.length - 1);
    final wav = Float32List(total); // 사이의 쉼은 처음부터 0 이다
    var at = 0;
    for (var i = 0; i < parts.length; i++) {
      if (i > 0) at += gap;
      wav.setAll(at, parts[i]);
      at += parts[i].length;
    }

    return (wav: wav, duration: durCat);
  }

  /// 한 조각을 만든다.
  ///
  /// **여기서 만든 텐서는 모두 여기서 돌려준다.** 플러그인은 텐서를 네이티브
  /// 쪽 표에 넣어 두고 dispose 를 불러야만 꺼낸다. 전에는 확산 단계의 것만
  /// 돌려주고 나머지 일곱(text_ids 둘, 마스크 둘, 단계 수, 길이 예측과
  /// 텍스트 인코딩의 출력)은 버려 두어, 문장마다 네이티브 메모리가 쌓였다.
  /// 목소리 텐서([Style])는 두고두고 쓰므로 건드리지 않는다.
  Future<({Float32List wav, double duration})> _infer(
      List<String> textList, List<String> langList, Style style, int totalStep,
      {double speed = 1.05, bool Function()? cancelled}) async {
    final owned = <OrtValue>[];
    try {
      return await _inferOwned(
          textList, langList, style, totalStep, speed, owned, cancelled);
    } finally {
      for (final v in owned) {
        try {
          await v.dispose();
        } catch (_) {}
      }
    }
  }

  Future<({Float32List wav, double duration})> _inferOwned(
      List<String> textList,
      List<String> langList,
      Style style,
      int totalStep,
      double speed,
      List<OrtValue> owned,
      bool Function()? cancelled) async {
    Future<OrtValue> keep(Future<OrtValue> v) async {
      final t = await v;
      owned.add(t);
      return t;
    }

    Future<void> drop(OrtValue v) async {
      owned.remove(v);
      await v.dispose();
    }

    void checkCancelled() {
      if (cancelled?.call() ?? false) throw const SynthCancelled();
    }

    checkCancelled();
    final bsz = textList.length;
    final result = textProcessor.call(textList, langList);

    final textIdsRaw = result['textIds'];
    final textIds = textIdsRaw is List<List<int>>
        ? textIdsRaw
        : (textIdsRaw as List).map((row) => (row as List).cast<int>()).toList();

    final textMaskRaw = result['textMask'];
    final textMask = textMaskRaw is List<List<List<double>>>
        ? textMaskRaw
        : (textMaskRaw as List)
            .map((batch) => (batch as List)
                .map((row) => (row as List).cast<double>())
                .toList())
            .toList();

    final textIdsShape = [bsz, textIds[0].length];
    final textMaskShape = [bsz, 1, textMask[0][0].length];
    final textMaskTensor = await keep(_toTensor(textMask, textMaskShape));

    // 확산 루프 앞의 준비 단계(길이 예측 + 텍스트 인코딩)가 전체 시간에서
    // 차지하는 비중을 직접 재본다 — 유닛을 합쳐서 얻을 수 있는 이득의 상한이다.
    final prepStart = DateTime.now();
    final textIdsTensor = await keep(_intToTensor(textIds, textIdsShape));
    final dpResult = await dpOrt.run({
      'text_ids': textIdsTensor,
      'style_dp': style.dp,
      'text_mask': textMaskTensor,
    });
    owned.addAll(dpResult.values);
    final durOnnx = _safeCast<double>(await dpResult.values.first.asList());
    final scaledDur = durOnnx.map((d) => d / speed).toList();

    final textEncResult = await textEncOrt.run({
      'text_ids': textIdsTensor,
      'style_ttl': style.ttl,
      'text_mask': textMaskTensor,
    });
    owned.addAll(textEncResult.values);
    final prepMs = DateTime.now().difference(prepStart).inMilliseconds;

    final latentData = _sampleNoisyLatent(scaledDur);
    final noisyLatentRaw = latentData['noisyLatent'];
    var noisyLatent = noisyLatentRaw is List<List<List<double>>>
        ? noisyLatentRaw
        : (noisyLatentRaw as List)
            .map((batch) => (batch as List)
                .map((row) => (row as List).cast<double>())
                .toList())
            .toList();

    final latentMaskRaw = latentData['latentMask'];
    final latentMask = latentMaskRaw is List<List<List<double>>>
        ? latentMaskRaw
        : (latentMaskRaw as List)
            .map((batch) => (batch as List)
                .map((row) => (row as List).cast<double>())
                .toList())
            .toList();

    final latentShape = [bsz, noisyLatent[0].length, noisyLatent[0][0].length];
    final latentMaskTensor =
        await keep(_toTensor(latentMask, [bsz, 1, latentMask[0][0].length]));

    final totalStepTensor = await keep(
        _scalarToTensor(List.filled(bsz, totalStep.toDouble()), [bsz]));

    // 잠재값은 처음 한 번만 네이티브로 보내고, 그 뒤로는 **네이티브에 둔 채**
    // 앞 단계의 출력을 다음 단계의 입력으로 그대로 물린다.
    //
    // 전에는 단계마다 값을 다트로 가져왔다가 똑같은 것을 도로 보냈다.
    // 다트에서는 아무것도 하지 않으므로 오가는 값이 통째로 헛것이었다.
    final latentFlat = Float32List.fromList(_flattenList<double>(noisyLatent));
    var latent = await keep(OrtValue.fromList(latentFlat, latentShape));

    // Denoising loop
    final loopStart = DateTime.now();
    for (var step = 0; step < totalStep; step++) {
      checkCancelled();
      final stepTensor = await keep(
          _scalarToTensor(List.filled(bsz, step.toDouble()), [bsz]));

      final result = await vectorEstOrt.run({
        'noisy_latent': latent,
        'text_emb': textEncResult.values.first,
        'style_ttl': style.ttl,
        'text_mask': textMaskTensor,
        'latent_mask': latentMaskTensor,
        'total_step': totalStepTensor,
        'current_step': stepTensor,
      });
      owned.addAll(result.values);

      // 네이티브 메모리를 바로 돌려준다 (단계마다 쌓이면 부담이 커진다)
      await drop(latent);
      await drop(stepTensor);
      latent = result.values.first;
    }

    final loopMs = DateTime.now().difference(loopStart).inMilliseconds;

    checkCancelled();
    final vocStart = DateTime.now();
    final vocoderResult = await vocoderOrt.run({'latent': latent});
    owned.addAll(vocoderResult.values);
    final wavRaw = await vocoderResult.values.first.asFlattenedList();
    // 플러그인은 이미 평탄한 배열로 넘겨준다. 그때는 베끼지 않는다 —
    // 수십만 개를 화면 그리는 스레드에서 하나씩 옮길 까닭이 없다.
    final wav = wavRaw is Float32List
        ? wavRaw
        : Float32List.fromList(
            [for (final v in wavRaw) (v as num).toDouble()]);
    final vocMs = DateTime.now().difference(vocStart).inMilliseconds;

    logger.i('  · 잠재값 ${latentFlat.length}개 · 준비 ${prepMs}ms · 확산 $totalStep단계 ${loopMs}ms '
        '(단계당 ${loopMs ~/ totalStep}ms) · 보코더 ${vocMs}ms');

    return (wav: wav, duration: scaledDur[0]);
  }

  Map<String, dynamic> _sampleNoisyLatent(List<double> duration) {
    final wavLenMax = duration.reduce(math.max) * sampleRate;
    final wavLengths = duration.map((d) => (d * sampleRate).floor()).toList();
    final chunkSize = baseChunkSize * chunkCompressFactor;
    final latentLen = ((wavLenMax + chunkSize - 1) / chunkSize).floor();
    final latentDim = ldim * chunkCompressFactor;

    final random = math.Random();
    final noisyLatent = List.generate(
      duration.length,
      (_) => List.generate(
        latentDim,
        (_) => List.generate(latentLen, (_) {
          final u1 = math.max(1e-10, random.nextDouble());
          final u2 = random.nextDouble();
          return math.sqrt(-2.0 * math.log(u1)) * math.cos(2.0 * math.pi * u2);
        }),
      ),
    );

    final latentMask = _getLatentMask(wavLengths);

    for (var b = 0; b < noisyLatent.length; b++) {
      for (var d = 0; d < noisyLatent[b].length; d++) {
        for (var t = 0; t < noisyLatent[b][d].length; t++) {
          noisyLatent[b][d][t] *= latentMask[b][0][t];
        }
      }
    }

    return {'noisyLatent': noisyLatent, 'latentMask': latentMask};
  }

  List<List<List<double>>> _getLatentMask(List<int> wavLengths) {
    final latentSize = baseChunkSize * chunkCompressFactor;
    final latentLengths = wavLengths
        .map((len) => ((len + latentSize - 1) / latentSize).floor())
        .toList();
    final maxLen = latentLengths.reduce(math.max);
    return latentLengths
        .map((len) => [List.generate(maxLen, (i) => i < len ? 1.0 : 0.0)])
        .toList();
  }

  List<String> _chunkText(String text, {int maxLen = 300}) {
    final paragraphs = text
        .trim()
        .split(RegExp(r'\n\s*\n+'))
        .where((p) => p.trim().isNotEmpty)
        .toList();

    final chunks = <String>[];
    for (var paragraph in paragraphs) {
      paragraph = paragraph.trim();
      if (paragraph.isEmpty) continue;

      final sentences = paragraph.split(RegExp(
          r'(?<!Mr\.|Mrs\.|Ms\.|Dr\.|Prof\.)(?<!\b[A-Z]\.)(?<=[.!?])\s+'));

      var currentChunk = '';
      for (final sentence in sentences) {
        if (currentChunk.length + sentence.length + 1 <= maxLen) {
          currentChunk += (currentChunk.isNotEmpty ? ' ' : '') + sentence;
        } else {
          if (currentChunk.isNotEmpty) chunks.add(currentChunk.trim());
          currentChunk = sentence;
        }
      }
      if (currentChunk.isNotEmpty) chunks.add(currentChunk.trim());
    }

    return chunks;
  }

  List<T> _safeCast<T>(dynamic raw) {
    if (raw is List<T>) return raw;
    if (raw is List) {
      if (raw.isNotEmpty && raw.first is List) {
        return _flattenList<T>(raw);
      }
      if (T == double) {
        return raw
            .map((e) => e is num ? e.toDouble() : double.parse(e.toString()))
            .toList() as List<T>;
      }
      return raw.cast<T>();
    }
    throw Exception('Cannot convert $raw to List<$T>');
  }

  List<T> _flattenList<T>(dynamic list) {
    if (list is List) {
      return list.expand((e) => _flattenList<T>(e)).toList();
    }
    if (T == double && list is num) {
      return [list.toDouble()] as List<T>;
    }
    return [list as T];
  }

  Future<OrtValue> _toTensor(dynamic array, List<int> dims) async {
    final flat = _flattenList<double>(array);
    return await OrtValue.fromList(Float32List.fromList(flat), dims);
  }

  Future<OrtValue> _scalarToTensor(List<double> array, List<int> dims) async {
    return await OrtValue.fromList(Float32List.fromList(array), dims);
  }

  Future<OrtValue> _intToTensor(List<List<int>> array, List<int> dims) async {
    final flat = array.expand((row) => row).toList();
    return await OrtValue.fromList(Int64List.fromList(flat), dims);
  }
}

Future<TextToSpeech> loadTextToSpeech(String onnxDir) async {
  logger.i('Loading TTS models from $onnxDir');

  final cfgs = await _loadCfgs(onnxDir);
  final sessions = await _loadOnnxAll(onnxDir);
  final textProcessor =
      await UnicodeProcessor.load('$onnxDir/unicode_indexer.json');

  logger.i('TTS models loaded successfully');

  return TextToSpeech(
    cfgs,
    textProcessor,
    sessions['dpOrt']!,
    sessions['textEncOrt']!,
    sessions['vectorEstOrt']!,
    sessions['vocoderOrt']!,
  );
}

Future<Style> loadVoiceStyle(List<String> paths) async {
  final bsz = paths.length;

  final firstJson = jsonDecode(await File(paths[0]).readAsString());

  final ttlDims = List<int>.from(firstJson['style_ttl']['dims']);
  final dpDims = List<int>.from(firstJson['style_dp']['dims']);

  final ttlFlat = Float32List(bsz * ttlDims[1] * ttlDims[2]);
  final dpFlat = Float32List(bsz * dpDims[1] * dpDims[2]);

  for (var i = 0; i < bsz; i++) {
    final json = i == 0
        ? firstJson
        : jsonDecode(await File(paths[i]).readAsString());

    final ttlData = _flattenToDouble(json['style_ttl']['data']);
    final dpData = _flattenToDouble(json['style_dp']['data']);

    ttlFlat.setRange(i * ttlDims[1] * ttlDims[2],
        (i + 1) * ttlDims[1] * ttlDims[2], ttlData);
    dpFlat.setRange(
        i * dpDims[1] * dpDims[2], (i + 1) * dpDims[1] * dpDims[2], dpData);
  }

  final ttlShape = [bsz, ttlDims[1], ttlDims[2]];
  final dpShape = [bsz, dpDims[1], dpDims[2]];

  return Style(
    await OrtValue.fromList(ttlFlat, ttlShape),
    await OrtValue.fromList(dpFlat, dpShape),
    ttlShape,
    dpShape,
  );
}

Future<Map<String, dynamic>> _loadCfgs(String onnxDir) async {
  final path = '$onnxDir/tts.json';
  final json = jsonDecode(await File(path).readAsString());
  return json as Map<String, dynamic>;
}

/// 빠른 코어가 몇 개인지 — 코어마다의 최고 속도(kHz)를 보고 센다.
///
/// 제일 빠른 것의 80% 를 넘으면 빠른 코어로 친다. 하나뿐이어도 둘은 쓰고,
/// 넷을 넘기지는 않는다(열). 알 수 없으면 둘.
int fastCores(List<int> maxFreqs) {
  if (maxFreqs.isEmpty) return 2;
  final top = maxFreqs.reduce(math.max);
  return maxFreqs.where((f) => f >= top * 0.8).length.clamp(2, 4);
}

List<int> _cpuMaxFreqs() {
  final out = <int>[];
  for (var i = 0; i < Platform.numberOfProcessors; i++) {
    try {
      final f = File('/sys/devices/system/cpu/cpu$i/cpufreq/cpuinfo_max_freq');
      out.add(int.parse(f.readAsStringSync().trim()));
    } catch (_) {} // 막아 둔 기기도 있다
  }
  return out;
}

/// 이 기기에서 가장 빠른 실행 설정을 고른다.
///
/// **빠른 코어 수만큼만 돌린다.** 한 연산을 코어들이 똑같이 나눠 갖고 모두
/// 끝나야 다음으로 가므로, 느린 코어가 끼면 빠른 코어가 그것을 기다린다.
///
/// 10초짜리 문장을 6단계로 만드는 데 걸린 시간
/// (Nothing A142 — 빠른 코어 2 + 느린 코어 6, 2026-12-30):
///
///   XNNPACK + 6스레드   8.4초   ← 전에 쓰던 것
///   CPU 6스레드         7.6초
///   CPU 3스레드         6.4초
///   XNNPACK + 2스레드   6.4초
///   CPU 2스레드         5.9초   ← 지금
///
/// XNNPACK 은 어느 쪽에서도 느려서 쓰지 않는다.
OrtSessionOptions _bestSessionOptions() {
  final threads = fastCores(_cpuMaxFreqs());
  logger.i('스레드 $threads개');
  return OrtSessionOptions(
    intraOpNumThreads: threads,
    interOpNumThreads: 1,
    providers: [OrtProvider.CPU],
    useArena: true,
  );
}

Future<Map<String, OrtSession>> _loadOnnxAll(String dir) async {
  final ort = OnnxRuntime();
  final models = [
    'duration_predictor',
    'text_encoder',
    'vector_estimator',
    'vocoder'
  ];

  final options = _bestSessionOptions();

  final sessions = await Future.wait(models.map((name) async {
    // 파일을 여는 [OnnxRuntime.createSession] 이라야 한다.
    // createSessionFromAsset 은 이름 그대로 인자를 **애셋 이름**으로 알아듣고
    // rootBundle 에 물으러 간다. 모델을 APK 밖으로 뺀 v0.5.0 이후로는
    // 여기에 절대경로가 들어오므로 "Unable to load asset" 으로 넘어진다.
    final path = '$dir/$name.onnx';
    logger.d('Loading $name.onnx');
    try {
      return await ort.createSession(path, options: options);
    } catch (e) {
      // 이 설정을 못 받는 기기라면 기본 설정으로 되돌린다
      logger.w('실행 설정 실패 → 기본 설정으로 재시도: $e');
      return await ort.createSession(path);
    }
  }));

  return {
    'dpOrt': sessions[0],
    'textEncOrt': sessions[1],
    'vectorEstOrt': sessions[2],
    'vocoderOrt': sessions[3],
  };
}

List<double> _flattenToDouble(dynamic list) {
  if (list is List) return list.expand((e) => _flattenToDouble(e)).toList();
  return [list is num ? list.toDouble() : double.parse(list.toString())];
}

/// 소리를 16bit 모노 WAV 로 쓴다.
///
/// 수십만 개를 하나씩 옮기는 일이라 화면 그리는 스레드에서 하면 문장마다
/// 화면이 한 번씩 걸린다. 딴 일꾼에게 맡긴다.
Future<void> writeWavFile(
        String filename, Float32List audioData, int sampleRate) =>
    Isolate.run(() => _writeWav(filename, audioData, sampleRate));

/// **다 쓴 뒤에 제 이름을 붙인다.** 엔진은 이름만 보고 '만들어 둔 음성' 으로
/// 되찾아 쓴다. 쓰다가 앱이 죽어 반쪽만 남은 파일이 제 이름을 달고 있으면,
/// 그 문장은 다시 만들어지지 않고 영영 잘린 채로 읽힌다.
void _writeWav(String filename, Float32List audioData, int sampleRate) {
  final part = File('$filename.part');
  part.writeAsBytesSync(wavBytes(audioData, sampleRate));
  part.renameSync(filename);
}

/// 16bit 모노 WAV 한 벌
Uint8List wavBytes(Float32List audioData, int sampleRate) {
  const numChannels = 1;
  const bitsPerSample = 16;
  final dataSize = audioData.length * 2;

  final bytes = Uint8List(44 + dataSize);
  final header = ByteData.sublistView(bytes, 0, 44);
  void tag(int at, String s) => bytes.setAll(at, ascii.encode(s));

  tag(0, 'RIFF');
  header.setUint32(4, 36 + dataSize, Endian.little);
  tag(8, 'WAVE');
  tag(12, 'fmt ');
  header.setUint32(16, 16, Endian.little);
  header.setUint16(20, 1, Endian.little); // PCM
  header.setUint16(22, numChannels, Endian.little);
  header.setUint32(24, sampleRate, Endian.little);
  header.setUint32(28, sampleRate * numChannels * 2, Endian.little);
  header.setUint16(32, numChannels * 2, Endian.little);
  header.setUint16(34, bitsPerSample, Endian.little);
  tag(36, 'data');
  header.setUint32(40, dataSize, Endian.little);

  final samples = ByteData.sublistView(bytes, 44);
  for (var i = 0; i < audioData.length; i++) {
    final sample = (audioData[i].clamp(-1.0, 1.0) * 32767).round();
    samples.setInt16(i * 2, sample, Endian.little);
  }

  return bytes;
}
