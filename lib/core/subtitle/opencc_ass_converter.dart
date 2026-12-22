import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

/// 标准 OpenCC 繁转简引擎（加载官方 TSCharacters.txt + TSPhrases.txt）
/// 核心特性：对 ASS/SSA 字幕仅转换 [Events] 中 Dialogue 的可见文本，
/// 100% 完整保留 [Script Info]、[V4+ Styles]、[Fonts] 以及所有 {\pos\fad\fn...} 特效标签与 \N/\n/\h 转义符。
class OpenCcAssConverter {
  OpenCcAssConverter._(
    this._charMap,
    this._phraseMap,
    this._maxPhraseLength,
  );

  final Map<String, String> _charMap;
  final Map<String, String> _phraseMap;
  final int _maxPhraseLength;

  static OpenCcAssConverter? _cached;

  /// 从 Flutter assets 加载官方 OpenCC 繁转简词典
  static Future<OpenCcAssConverter> loadFromAssets() async {
    if (_cached != null) return _cached!;
    final charsRaw =
        await rootBundle.loadString('assets/opencc/TSCharacters.txt');
    final phrasesRaw =
        await rootBundle.loadString('assets/opencc/TSPhrases.txt');
    _cached = OpenCcAssConverter.fromDictionaryStrings(
      tsCharactersContent: charsRaw,
      tsPhrasesContent: phrasesRaw,
    );
    return _cached!;
  }

  /// 直接从字符串构建（便于纯 Dart 单元测试或非 Flutter 环境调用）
  factory OpenCcAssConverter.fromDictionaryStrings({
    required String tsCharactersContent,
    required String tsPhrasesContent,
  }) {
    final charMap = <String, String>{};
    final phraseMap = <String, String>{};
    int maxLen = 1;

    void parseInto(String raw, Map<String, String> target, {bool trackMax = false}) {
      for (final line in const LineSplitter().convert(raw)) {
        final trimmed = line.trim();
        if (trimmed.isEmpty || trimmed.startsWith('#')) continue;
        final tabIdx = trimmed.indexOf('\t');
        if (tabIdx <= 0) continue;
        final key = trimmed.substring(0, tabIdx);
        final valPart = trimmed.substring(tabIdx + 1).trim();
        if (valPart.isEmpty) continue;
        // OpenCC 词典中同一词条多个候选以空格分隔，取首选标准简体
        final firstVal = valPart.split(' ').first;
        target[key] = firstVal;
        if (trackMax && key.length > maxLen) {
          maxLen = key.length;
        }
      }
    }

    parseInto(tsCharactersContent, charMap);
    parseInto(tsPhrasesContent, phraseMap, trackMax: true);

    return OpenCcAssConverter._(charMap, phraseMap, maxLen);
  }

  int get characterEntryCount => _charMap.length;
  int get phraseEntryCount => _phraseMap.length;

  /// 纯文本繁转简（词组最长匹配优先 + 单字映射）
  String convertPlainText(String input) {
    if (input.isEmpty) return input;
    final out = StringBuffer();
    final len = input.length;
    int i = 0;

    while (i < len) {
      bool matchedPhrase = false;
      final upper = (len - i) < _maxPhraseLength ? (len - i) : _maxPhraseLength;

      for (int span = upper; span >= 2; span--) {
        final sub = input.substring(i, i + span);
        final replacement = _phraseMap[sub];
        if (replacement != null) {
          out.write(replacement);
          i += span;
          matchedPhrase = true;
          break;
        }
      }

      if (!matchedPhrase) {
        final ch = input[i];
        out.write(_charMap[ch] ?? ch);
        i++;
      }
    }

    return out.toString();
  }

  /// ASS / SSA 保留特效繁转简：
  /// 仅转换 [Events] 中 `Dialogue:` 行的 Text 列，且跳过所有 `{...}` 特效块和 `\N` `\n` `\h` 转义符。
  String convertAssPreservingEffects(String assContent) {
    final lineBreak = assContent.contains('\r\n') ? '\r\n' : '\n';
    final lines = const LineSplitter().convert(assContent);
    final outLines = <String>[];

    bool inEventsSection = false;
    int textFieldIndex = 9; // 标准 ASS Format 共 10 列，Text 位于索引 9

    for (final line in lines) {
      final trimmed = line.trim();
      if (trimmed.startsWith('[') && trimmed.endsWith(']')) {
        inEventsSection = trimmed.toLowerCase() == '[events]';
        outLines.add(line);
        continue;
      }

      if (!inEventsSection) {
        outLines.add(line);
        continue;
      }

      if (trimmed.toLowerCase().startsWith('format:')) {
        final fields = trimmed
            .substring(7)
            .split(',')
            .map((e) => e.trim().toLowerCase())
            .toList();
        final idx = fields.indexOf('text');
        if (idx >= 0) {
          textFieldIndex = idx;
        }
        outLines.add(line);
        continue;
      }

      if (trimmed.startsWith('Dialogue:')) {
        final colonIdx = line.indexOf(':');
        final prefix = line.substring(0, colonIdx + 1);
        final body = line.substring(colonIdx + 1);

        // 找到第 textFieldIndex 个逗号，其后全部属于 Text 列（正文可能包含逗号）
        int commaCount = 0;
        int splitPos = -1;
        for (int i = 0; i < body.length; i++) {
          if (body[i] == ',') {
            commaCount++;
            if (commaCount == textFieldIndex) {
              splitPos = i;
              break;
            }
          }
        }

        if (splitPos < 0) {
          outLines.add(line);
          continue;
        }

        final metaPart = body.substring(0, splitPos + 1);
        final textPart = body.substring(splitPos + 1);
        final convertedText = _convertAssDialogueText(textPart);
        outLines.add('$prefix$metaPart$convertedText');
      } else {
        outLines.add(line);
      }
    }

    return outLines.join(lineBreak);
  }

  /// 仅转换 ASS Dialogue 正文中 `{...}` 之外且非 `\N`/`\n`/`\h` 的文本
  String _convertAssDialogueText(String text) {
    final result = StringBuffer();
    final plainBuf = StringBuffer();
    int i = 0;
    bool inOverrideTag = false;

    void flushPlain() {
      if (plainBuf.isNotEmpty) {
        result.write(convertPlainText(plainBuf.toString()));
        plainBuf.clear();
      }
    }

    while (i < text.length) {
      final ch = text[i];

      if (!inOverrideTag && ch == '{') {
        flushPlain();
        inOverrideTag = true;
        result.write(ch);
        i++;
        continue;
      }

      if (inOverrideTag) {
        result.write(ch);
        if (ch == '}') {
          inOverrideTag = false;
        }
        i++;
        continue;
      }

      // 保留 ASS 行内转义：\N, \n, \h
      if (ch == r'\' && i + 1 < text.length) {
        final next = text[i + 1];
        if (next == 'N' || next == 'n' || next == 'h') {
          flushPlain();
          result.write(r'\');
          result.write(next);
          i += 2;
          continue;
        }
      }

      plainBuf.write(ch);
      i++;
    }

    flushPlain();
    return result.toString();
  }

  /// SRT / VTT 字幕繁转简（保留时间轴、编号与基础 HTML/ASS 行内标签）
  String convertSrtOrVtt(String content) {
    final lineBreak = content.contains('\r\n') ? '\r\n' : '\n';
    final lines = const LineSplitter().convert(content);
    final timePattern = RegExp(r'-->');
    final indexPattern = RegExp(r'^\d+$');

    final out = lines.map((line) {
      final trimmed = line.trim();
      if (trimmed.isEmpty ||
          trimmed == 'WEBVTT' ||
          indexPattern.hasMatch(trimmed) ||
          timePattern.hasMatch(trimmed)) {
        return line;
      }
      return _convertInlineTagSafe(line);
    });

    return out.join(lineBreak);
  }

  String _convertInlineTagSafe(String line) {
    final out = StringBuffer();
    final plain = StringBuffer();
    bool inAngle = false;
    bool inBrace = false;

    void flush() {
      if (plain.isNotEmpty) {
        out.write(convertPlainText(plain.toString()));
        plain.clear();
      }
    }

    for (int i = 0; i < line.length; i++) {
      final ch = line[i];
      if (!inAngle && !inBrace && (ch == '<' || ch == '{')) {
        flush();
        if (ch == '<') inAngle = true;
        if (ch == '{') inBrace = true;
        out.write(ch);
      } else if (inAngle) {
        out.write(ch);
        if (ch == '>') inAngle = false;
      } else if (inBrace) {
        out.write(ch);
        if (ch == '}') inBrace = false;
      } else {
        plain.write(ch);
      }
    }
    flush();
    return out.toString();
  }

  /// 根据文件扩展名自动选择 ASS 或 SRT/VTT 转换策略，并安全解码 UTF-8 / UTF-16
  Future<String> convertSubtitleFile(File file) async {
    final bytes = await file.readAsBytes();
    final content = decodeSubtitleBytes(bytes);
    final lower = file.path.toLowerCase();
    if (lower.endsWith('.ass') || lower.endsWith('.ssa')) {
      return convertAssPreservingEffects(content);
    }
    return convertSrtOrVtt(content);
  }

  static String decodeSubtitleBytes(Uint8List bytes) {
    if (bytes.length >= 2 && bytes[0] == 0xFF && bytes[1] == 0xFE) {
      // UTF-16 LE BOM
      final units = <int>[];
      for (int i = 2; i + 1 < bytes.length; i += 2) {
        units.add(bytes[i] | (bytes[i + 1] << 8));
      }
      return String.fromCharCodes(units);
    }
    if (bytes.length >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF) {
      // UTF-16 BE BOM
      final units = <int>[];
      for (int i = 2; i + 1 < bytes.length; i += 2) {
        units.add((bytes[i] << 8) | bytes[i + 1]);
      }
      return String.fromCharCodes(units);
    }
    if (bytes.length >= 3 &&
        bytes[0] == 0xEF &&
        bytes[1] == 0xBB &&
        bytes[2] == 0xBF) {
      return utf8.decode(bytes.sublist(3), allowMalformed: true);
    }
    return utf8.decode(bytes, allowMalformed: true);
  }
}
