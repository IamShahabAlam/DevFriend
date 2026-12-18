/// Tokenizer for the JavaScript subset understood by the DevFriend script sandbox.
library;

/// A syntax error in the supported subset, with a 1-based line number.
class JsSyntaxError implements Exception {
  JsSyntaxError(this.message, this.line);
  final String message;
  final int line;

  @override
  String toString() => 'SyntaxError: $message (line $line)';
}

enum TokType { ident, keyword, number, string, template, regex, punct, eof }

/// Cooked string parts and the token streams of the `${...}` expressions of a template literal.
class TemplateParts {
  TemplateParts(this.cooked, this.exprs);
  final List<String> cooked;
  final List<List<Token>> exprs;
}

class Token {
  Token(this.type, this.value, this.line, this.nlBefore, {this.number = 0, this.flags = '', this.template});
  final TokType type;

  /// Identifier / keyword / punctuator text, cooked string value, or regex pattern source.
  final String value;
  final int line;

  /// Whether a line terminator precedes this token (used for automatic semicolon insertion).
  final bool nlBefore;
  final double number;
  final String flags;
  final TemplateParts? template;

  bool isPunct(String p) => type == TokType.punct && value == p;
  bool isKeyword(String k) => type == TokType.keyword && value == k;
  bool isIdent(String n) => type == TokType.ident && value == n;

  String describe() {
    switch (type) {
      case TokType.eof:
        return 'end of input';
      case TokType.string:
        return 'string';
      case TokType.number:
        return 'number';
      case TokType.template:
        return 'template literal';
      case TokType.regex:
        return 'regular expression';
      default:
        return "'$value'";
    }
  }
}

const Set<String> jsKeywords = {
  'break', 'case', 'catch', 'class', 'const', 'continue', 'debugger', 'default', 'delete', 'do', 'else', //
  'export', 'extends', 'finally', 'for', 'function', 'if', 'import', 'in', 'instanceof', 'new', 'return',
  'super', 'switch', 'this', 'throw', 'try', 'typeof', 'var', 'void', 'while', 'with', 'null', 'true', 'false',
};

const List<String> _puncts = [
  '>>>=', '...', '===', '!==', '**=', '<<=', '>>=', '>>>', '&&=', '||=', '??=', //
  '=>', '==', '!=', '<=', '>=', '&&', '||', '??', '?.', '++', '--', '+=', '-=', '*=', '/=', '%=', '&=', '|=',
  '^=', '**', '<<', '>>',
  '{', '}', '(', ')', '[', ']', ';', ',', '<', '>', '+', '-', '*', '/', '%', '&', '|', '^', '!', '~', '?', ':',
  '=', '.', '@', '#',
];

class Lexer {
  Lexer(this.src);
  final String src;
  int pos = 0;
  int line = 1;

  List<Token> tokenize() => _lex(false);

  bool _isIdStart(int c) =>
      (c >= 0x61 && c <= 0x7a) || (c >= 0x41 && c <= 0x5a) || c == 0x24 || c == 0x5f || (c > 0x7f && !_isSpace(c) && !_isNl(c));
  bool _isIdPart(int c) => _isIdStart(c) || (c >= 0x30 && c <= 0x39);
  bool _isDigit(int c) => c >= 0x30 && c <= 0x39;
  bool _isNl(int c) => c == 0x0a || c == 0x0d || c == 0x2028 || c == 0x2029;
  bool _isSpace(int c) =>
      c == 0x20 || c == 0x09 || c == 0x0b || c == 0x0c || c == 0xa0 || c == 0xfeff || c == 0x1680 || (c >= 0x2000 && c <= 0x200a) ||
      c == 0x202f || c == 0x205f || c == 0x3000;

  /// Skips whitespace and comments; returns whether a line terminator was crossed.
  bool _skipTrivia() {
    var nl = false;
    while (pos < src.length) {
      final c = src.codeUnitAt(pos);
      if (_isSpace(c)) {
        pos++;
      } else if (_isNl(c)) {
        nl = true;
        if (c == 0x0d && pos + 1 < src.length && src.codeUnitAt(pos + 1) == 0x0a) pos++;
        pos++;
        line++;
      } else if (c == 0x2f && pos + 1 < src.length && src.codeUnitAt(pos + 1) == 0x2f) {
        while (pos < src.length && !_isNl(src.codeUnitAt(pos))) {
          pos++;
        }
      } else if (c == 0x2f && pos + 1 < src.length && src.codeUnitAt(pos + 1) == 0x2a) {
        final startLine = line;
        pos += 2;
        var closed = false;
        while (pos < src.length) {
          final d = src.codeUnitAt(pos);
          if (d == 0x2a && pos + 1 < src.length && src.codeUnitAt(pos + 1) == 0x2f) {
            pos += 2;
            closed = true;
            break;
          }
          if (_isNl(d)) {
            if (d == 0x0d && pos + 1 < src.length && src.codeUnitAt(pos + 1) == 0x0a) pos++;
            line++;
            nl = true;
          }
          pos++;
        }
        if (!closed) throw JsSyntaxError('Unterminated comment', startLine);
      } else {
        break;
      }
    }
    return nl;
  }

  bool _regexAllowed(Token? prev) {
    if (prev == null) return true;
    switch (prev.type) {
      case TokType.number:
      case TokType.string:
      case TokType.template:
      case TokType.regex:
      case TokType.ident:
        return false;
      case TokType.keyword:
        return !const {'this', 'super', 'null', 'true', 'false'}.contains(prev.value);
      case TokType.punct:
        return !const {')', ']', '}', '++', '--'}.contains(prev.value);
      case TokType.eof:
        return true;
    }
  }

  List<Token> _lex(bool untilBrace) {
    final out = <Token>[];
    var depth = 0;
    final startLine = line;
    while (true) {
      final nl = _skipTrivia();
      if (pos >= src.length) {
        if (untilBrace) throw JsSyntaxError('Unterminated template literal', startLine);
        out.add(Token(TokType.eof, '', line, true));
        return out;
      }
      final c = src.codeUnitAt(pos);
      final tokLine = line;
      if (untilBrace) {
        if (c == 0x7b) {
          depth++;
        } else if (c == 0x7d) {
          if (depth == 0) {
            pos++;
            out.add(Token(TokType.eof, '', line, nl));
            return out;
          }
          depth--;
        }
      }
      if (_isIdStart(c)) {
        final s = pos;
        while (pos < src.length && _isIdPart(src.codeUnitAt(pos))) {
          pos++;
        }
        final word = src.substring(s, pos);
        out.add(Token(jsKeywords.contains(word) ? TokType.keyword : TokType.ident, word, tokLine, nl));
      } else if (c == 0x5c) {
        throw JsSyntaxError('Unicode escapes in identifiers are not supported', tokLine);
      } else if (_isDigit(c) || (c == 0x2e && pos + 1 < src.length && _isDigit(src.codeUnitAt(pos + 1)))) {
        out.add(Token(TokType.number, '', tokLine, nl, number: _readNumber()));
      } else if (c == 0x22 || c == 0x27) {
        out.add(Token(TokType.string, _readString(c), tokLine, nl));
      } else if (c == 0x60) {
        out.add(Token(TokType.template, '', tokLine, nl, template: _readTemplate()));
      } else if (c == 0x2f && _regexAllowed(out.isEmpty ? null : out.last)) {
        final r = _readRegex();
        out.add(Token(TokType.regex, r.$1, tokLine, nl, flags: r.$2));
      } else {
        String? p;
        for (final cand in _puncts) {
          if (src.startsWith(cand, pos)) {
            if (cand == '?.' && pos + 2 < src.length && _isDigit(src.codeUnitAt(pos + 2))) continue;
            p = cand;
            break;
          }
        }
        if (p == null) throw JsSyntaxError("Invalid or unexpected token '${String.fromCharCode(c)}'", tokLine);
        pos += p.length;
        out.add(Token(TokType.punct, p, tokLine, nl));
      }
    }
  }

  double _readNumber() {
    final start = pos;
    final c = src.codeUnitAt(pos);
    double value;
    if (c == 0x30 && pos + 1 < src.length && 'xXoObB'.contains(src[pos + 1])) {
      final k = src[pos + 1].toLowerCase();
      final radix = k == 'x' ? 16 : (k == 'o' ? 8 : 2);
      pos += 2;
      final ds = pos;
      while (pos < src.length && (RegExp('[0-9a-zA-Z_]').hasMatch(src[pos]))) {
        pos++;
      }
      final digits = src.substring(ds, pos).replaceAll('_', '');
      final v = digits.isEmpty ? null : BigInt.tryParse(digits, radix: radix);
      if (v == null) throw JsSyntaxError('Invalid number literal', line);
      return v.toDouble();
    }
    while (pos < src.length && (_isDigit(src.codeUnitAt(pos)) || src.codeUnitAt(pos) == 0x5f)) {
      pos++;
    }
    var isInt = true;
    if (pos < src.length && src.codeUnitAt(pos) == 0x2e) {
      isInt = false;
      pos++;
      while (pos < src.length && (_isDigit(src.codeUnitAt(pos)) || src.codeUnitAt(pos) == 0x5f)) {
        pos++;
      }
    }
    if (pos < src.length && (src[pos] == 'e' || src[pos] == 'E')) {
      final save = pos;
      pos++;
      if (pos < src.length && (src[pos] == '+' || src[pos] == '-')) pos++;
      if (pos < src.length && _isDigit(src.codeUnitAt(pos))) {
        isInt = false;
        while (pos < src.length && _isDigit(src.codeUnitAt(pos))) {
          pos++;
        }
      } else {
        pos = save;
        throw JsSyntaxError('Invalid number literal', line);
      }
    }
    if (pos < src.length && _isIdStart(src.codeUnitAt(pos))) {
      if (src[pos] == 'n') throw JsSyntaxError('BigInt literals are not supported', line);
      throw JsSyntaxError('Invalid or unexpected token', line);
    }
    var text = src.substring(start, pos).replaceAll('_', '');
    if (isInt && text.length > 1 && text.startsWith('0') && RegExp(r'^[0-7]+$').hasMatch(text)) {
      return BigInt.parse(text, radix: 8).toDouble();
    }
    if (text.endsWith('.')) text = '${text}0';
    if (text.startsWith('.')) text = '0$text';
    value = double.parse(text);
    return value;
  }

  void _readEscape(StringBuffer b) {
    pos++; // backslash
    if (pos >= src.length) throw JsSyntaxError('Invalid or unexpected token', line);
    final c = src[pos];
    pos++;
    switch (c) {
      case 'n':
        b.write('\n');
      case 't':
        b.write('\t');
      case 'r':
        b.write('\r');
      case 'b':
        b.write('\b');
      case 'f':
        b.write('\f');
      case 'v':
        b.write('\v');
      case '0':
        b.write('\u0000');
      case 'x':
        b.writeCharCode(_hex(2));
      case 'u':
        if (pos < src.length && src[pos] == '{') {
          final end = src.indexOf('}', pos);
          if (end < 0) throw JsSyntaxError('Invalid Unicode escape sequence', line);
          final v = int.tryParse(src.substring(pos + 1, end), radix: 16);
          if (v == null || v > 0x10ffff) throw JsSyntaxError('Invalid Unicode escape sequence', line);
          b.writeCharCode(v);
          pos = end + 1;
        } else {
          b.writeCharCode(_hex(4));
        }
      case '\r':
        if (pos < src.length && src[pos] == '\n') pos++;
        line++;
      case '\n':
      case ' ':
      case ' ':
        line++;
      default:
        b.write(c);
    }
  }

  int _hex(int n) {
    if (pos + n > src.length) throw JsSyntaxError('Invalid hexadecimal escape sequence', line);
    final v = int.tryParse(src.substring(pos, pos + n), radix: 16);
    if (v == null || src.substring(pos, pos + n).contains(RegExp('[^0-9a-fA-F]'))) {
      throw JsSyntaxError('Invalid hexadecimal escape sequence', line);
    }
    pos += n;
    return v;
  }

  String _readString(int quote) {
    final startLine = line;
    pos++;
    final b = StringBuffer();
    while (true) {
      if (pos >= src.length) throw JsSyntaxError('Unterminated string literal', startLine);
      final c = src.codeUnitAt(pos);
      if (c == quote) {
        pos++;
        return b.toString();
      }
      if (c == 0x0a || c == 0x0d) throw JsSyntaxError('Unterminated string literal', startLine);
      if (c == 0x5c) {
        _readEscape(b);
      } else {
        b.writeCharCode(c);
        pos++;
      }
    }
  }

  TemplateParts _readTemplate() {
    final startLine = line;
    pos++;
    final cooked = <String>[];
    final exprs = <List<Token>>[];
    var b = StringBuffer();
    while (true) {
      if (pos >= src.length) throw JsSyntaxError('Unterminated template literal', startLine);
      final c = src.codeUnitAt(pos);
      if (c == 0x60) {
        pos++;
        cooked.add(b.toString());
        return TemplateParts(cooked, exprs);
      }
      if (c == 0x5c) {
        _readEscape(b);
      } else if (c == 0x24 && pos + 1 < src.length && src.codeUnitAt(pos + 1) == 0x7b) {
        pos += 2;
        cooked.add(b.toString());
        b = StringBuffer();
        exprs.add(_lex(true));
      } else if (c == 0x0d) {
        pos++;
        if (pos < src.length && src.codeUnitAt(pos) == 0x0a) pos++;
        line++;
        b.write('\n');
      } else {
        if (c == 0x0a) line++;
        b.writeCharCode(c);
        pos++;
      }
    }
  }

  (String, String) _readRegex() {
    final startLine = line;
    pos++;
    final b = StringBuffer();
    var inClass = false;
    while (true) {
      if (pos >= src.length || _isNl(src.codeUnitAt(pos))) {
        throw JsSyntaxError('Invalid regular expression: missing /', startLine);
      }
      final c = src[pos];
      if (c == '\\') {
        if (pos + 1 >= src.length || _isNl(src.codeUnitAt(pos + 1))) {
          throw JsSyntaxError('Invalid regular expression: missing /', startLine);
        }
        b.write(src.substring(pos, pos + 2));
        pos += 2;
        continue;
      }
      if (c == '[') inClass = true;
      if (c == ']') inClass = false;
      if (c == '/' && !inClass) {
        pos++;
        break;
      }
      b.write(c);
      pos++;
    }
    final fs = pos;
    while (pos < src.length && _isIdPart(src.codeUnitAt(pos))) {
      pos++;
    }
    return (b.toString(), src.substring(fs, pos));
  }
}
