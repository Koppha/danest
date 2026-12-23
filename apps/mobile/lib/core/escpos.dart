import 'dart:convert';

/// A tiny ESC/POS encoder — just what a text receipt needs (alignment, bold,
/// double size, feed, cut). Every common 58/80 mm Bluetooth thermal printer
/// speaks this command set, so no printer-specific library is needed.
///
/// Text goes out as plain ASCII: thermal printers' default code pages
/// disagree on everything above 0x7F, so accented letters are folded to
/// their base letter and anything else becomes '?', rather than printing as
/// garbage on some models.
class EscPos {
  final int columns;
  final _bytes = <int>[];

  EscPos({required this.columns}) {
    _bytes.addAll([0x1B, 0x40]); // ESC @ — reset
  }

  List<int> get bytes => List.unmodifiable(_bytes);

  static const _fold = {
    'á': 'a', 'à': 'a', 'â': 'a', 'ä': 'a', 'ã': 'a', 'é': 'e', 'è': 'e', 'ê': 'e', 'ë': 'e',
    'í': 'i', 'ì': 'i', 'î': 'i', 'ï': 'i', 'ó': 'o', 'ò': 'o', 'ô': 'o', 'ö': 'o', 'õ': 'o',
    'ú': 'u', 'ù': 'u', 'û': 'u', 'ü': 'u', 'ç': 'c', 'ñ': 'n',
    'Á': 'A', 'À': 'A', 'Â': 'A', 'Ä': 'A', 'É': 'E', 'È': 'E', 'Ê': 'E', 'Í': 'I', 'Ó': 'O',
    'Ö': 'O', 'Ú': 'U', 'Ü': 'U', 'Ç': 'C', 'Ñ': 'N',
    // Sesotho spelling (Lesotho orthography): Ntšoana, Tšepo, Moshoeshoe.
    'š': 's', 'Š': 'S', 'ž': 'z', 'Ž': 'Z', 'č': 'c', 'Č': 'C',
    '—': '-', '–': '-', '‘': "'", '’': "'", '“': '"', '”': '"', '…': '...', '·': '-', '×': 'x',
  };

  static String toAscii(String s) {
    final out = StringBuffer();
    for (final ch in s.characters) {
      final code = ch.codeUnitAt(0);
      if (ch.length == 1 && code >= 0x20 && code < 0x7F) {
        out.write(ch);
      } else {
        out.write(_fold[ch] ?? '?');
      }
    }
    return out.toString();
  }

  void _align(int n) => _bytes.addAll([0x1B, 0x61, n]); // ESC a n
  void _bold(bool on) => _bytes.addAll([0x1B, 0x45, on ? 1 : 0]); // ESC E n
  void _size({bool doubleWidth = false, bool doubleHeight = false}) =>
      _bytes.addAll([0x1D, 0x21, (doubleWidth ? 0x10 : 0) | (doubleHeight ? 0x01 : 0)]); // GS ! n

  /// One line of text, word-wrapped to the paper width.
  void text(String s, {bool center = false, bool bold = false, bool large = false}) {
    final width = large ? columns ~/ 2 : columns;
    _align(center ? 1 : 0);
    if (bold) _bold(true);
    if (large) _size(doubleWidth: true, doubleHeight: true);
    for (final line in wrap(toAscii(s), width)) {
      _bytes.addAll(ascii.encode(line));
      _bytes.add(0x0A);
    }
    if (large) _size();
    if (bold) _bold(false);
    _align(0);
  }

  /// "Label ........ value" on one line, the value right-aligned. A label
  /// too long to fit wraps onto lines of its own above the value.
  void row(String left, String right, {bool bold = false}) {
    final l = toAscii(left);
    final r = toAscii(right);
    if (bold) _bold(true);
    if (l.length + 1 + r.length <= columns) {
      _bytes.addAll(ascii.encode(l + ' ' * (columns - l.length - r.length) + r));
      _bytes.add(0x0A);
    } else {
      final lines = wrap(l, columns);
      final last = lines.removeLast();
      for (final line in lines) {
        _bytes.addAll(ascii.encode(line));
        _bytes.add(0x0A);
      }
      if (last.length + 1 + r.length <= columns) {
        _bytes.addAll(ascii.encode(last + ' ' * (columns - last.length - r.length) + r));
      } else {
        _bytes.addAll(ascii.encode(last));
        _bytes.add(0x0A);
        _bytes.addAll(ascii.encode(r.padLeft(columns)));
      }
      _bytes.add(0x0A);
    }
    if (bold) _bold(false);
  }

  void divider([String ch = '-']) {
    _bytes.addAll(ascii.encode(ch * columns));
    _bytes.add(0x0A);
  }

  void feed([int lines = 1]) => _bytes.addAll([0x1B, 0x64, lines]); // ESC d n

  /// Feeds past the tear bar, then a partial cut — printers without a
  /// cutter ignore the cut command.
  void cut() {
    feed(4);
    _bytes.addAll([0x1D, 0x56, 0x01]); // GS V 1
  }

  /// Greedy word wrap; words longer than [width] are split.
  static List<String> wrap(String s, int width) {
    final lines = <String>[];
    var current = '';
    for (var word in s.split(' ')) {
      while (word.length > width) {
        if (current.isNotEmpty) {
          lines.add(current);
          current = '';
        }
        lines.add(word.substring(0, width));
        word = word.substring(width);
      }
      if (current.isEmpty) {
        current = word;
      } else if (current.length + 1 + word.length <= width) {
        current = '$current $word';
      } else {
        lines.add(current);
        current = word;
      }
    }
    lines.add(current);
    return lines;
  }
}

extension on String {
  /// Splits into user-perceived characters closely enough for folding:
  /// code points, with surrogate pairs kept together.
  Iterable<String> get characters => runes.map(String.fromCharCode);
}
