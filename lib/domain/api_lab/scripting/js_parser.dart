/// Recursive-descent parser for the JavaScript subset understood by the DevFriend script sandbox.
/// Anything outside the subset is a [JsSyntaxError] with a line number.
library;

import 'dart:math' as math;

import 'js_ast.dart';
import 'js_lexer.dart';
import 'js_regexp.dart';
import 'js_values.dart' show numberToString;

/// Parses [source] into a [Program]. Throws [JsSyntaxError].
Program parseProgram(String source) => Parser(Lexer(source).tokenize()).parseProgram();

const Set<String> _assignOps = {
  '=', '+=', '-=', '*=', '/=', '%=', '**=', '<<=', '>>=', '>>>=', '&=', '|=', '^=', '&&=', '||=', '??=', //
};

const Map<String, int> _binPrecedence = {
  '??': 1, '||': 2, '&&': 3, '|': 4, '^': 5, '&': 6, '==': 7, '!=': 7, '===': 7, '!==': 7, //
  '<': 8, '>': 8, '<=': 8, '>=': 8, '<<': 9, '>>': 9, '>>>': 9, '+': 10, '-': 10, '*': 11, '/': 11, '%': 11,
  '**': 12,
};

class Parser {
  Parser(this.t, {List<Set<String>>? varScopes, int depth = 0})
      : _varScopes = varScopes ?? <Set<String>>[],
        _depth = depth;

  final List<Token> t;
  int i = 0;
  final List<Set<String>> _varScopes;
  int _depth;
  bool _noIn = false;

  /// Bound on syntactic nesting, so hostile input cannot exhaust the Dart stack while parsing.
  static const int maxNesting = 120;

  Token get peek => t[i];
  Token peekAt(int k) => t[math.min(i + k, t.length - 1)];

  Token next() {
    final tok = t[i];
    if (i < t.length - 1) i++;
    return tok;
  }

  Never error(String msg, [Token? tok]) => throw JsSyntaxError(msg, (tok ?? peek).line);

  Never unexpected([Token? tok]) {
    final k = tok ?? peek;
    error(k.type == TokType.eof ? 'Unexpected end of input' : 'Unexpected token ${k.describe()}', k);
  }

  bool eatPunct(String p) {
    if (peek.isPunct(p)) {
      next();
      return true;
    }
    return false;
  }

  void expectPunct(String p) {
    if (!eatPunct(p)) unexpected();
  }

  void expectKeyword(String k) {
    if (!peek.isKeyword(k)) unexpected();
    next();
  }

  void _enter() {
    if (++_depth > maxNesting) error('Script nesting is too deep');
  }

  void _leave() => _depth--;

  T _withIn<T>(T Function() f) {
    final saved = _noIn;
    _noIn = false;
    try {
      return f();
    } finally {
      _noIn = saved;
    }
  }

  // ------------------------------------------------------------ program & statements

  Program parseProgram() {
    _varScopes.add(<String>{});
    final body = <Stmt>[];
    while (peek.type != TokType.eof) {
      body.add(parseStatement());
    }
    return Program(body, _varScopes.removeLast(), lexOf(body));
  }

  Stmt parseStatement() {
    _enter();
    try {
      return _statement();
    } finally {
      _leave();
    }
  }

  void consumeSemi() {
    if (eatPunct(';')) return;
    if (peek.isPunct('}') || peek.type == TokType.eof || peek.nlBefore) return;
    unexpected();
  }

  bool _isLetDecl() {
    if (!peek.isIdent('let')) return false;
    final n = peekAt(1);
    return n.type == TokType.ident || n.isPunct('[') || n.isPunct('{');
  }

  Stmt _statement() {
    final tok = peek;
    final line = tok.line;
    if (tok.type == TokType.punct) {
      if (tok.value == '{') return parseBlock();
      if (tok.value == ';') {
        next();
        return EmptyStmt(line);
      }
    }
    if (tok.type == TokType.keyword) {
      switch (tok.value) {
        case 'var':
        case 'const':
          final d = _parseVarDecl();
          consumeSemi();
          return d;
        case 'function':
          return FuncDecl(line, _parseFunction(isDecl: true));
        case 'if':
          next();
          expectPunct('(');
          final test = _withIn(parseExpression);
          expectPunct(')');
          final cons = parseStatement();
          Stmt? alt;
          if (peek.isKeyword('else')) {
            next();
            alt = parseStatement();
          }
          return IfStmt(line, test, cons, alt);
        case 'for':
          return _parseFor();
        case 'while':
          next();
          expectPunct('(');
          final test = _withIn(parseExpression);
          expectPunct(')');
          return WhileStmt(line, test, parseStatement());
        case 'do':
          next();
          final body = parseStatement();
          expectKeyword('while');
          expectPunct('(');
          final test = _withIn(parseExpression);
          expectPunct(')');
          eatPunct(';');
          return DoWhileStmt(line, body, test);
        case 'return':
          next();
          Expr? arg;
          if (!peek.isPunct(';') && !peek.isPunct('}') && peek.type != TokType.eof && !peek.nlBefore) arg = parseExpression();
          consumeSemi();
          return ReturnStmt(line, arg);
        case 'break':
        case 'continue':
          next();
          String? label;
          if (peek.type == TokType.ident && !peek.nlBefore) label = next().value;
          consumeSemi();
          return tok.value == 'break' ? BreakStmt(line, label) : ContinueStmt(line, label);
        case 'throw':
          next();
          if (peek.nlBefore) error('Illegal newline after throw');
          final arg = parseExpression();
          consumeSemi();
          return ThrowStmt(line, arg);
        case 'try':
          return _parseTry();
        case 'switch':
          return _parseSwitch();
        case 'class':
          error('Class declarations are not supported in DevFriend scripts');
        case 'import':
        case 'export':
          error('Modules (import/export) are not supported in DevFriend scripts');
        case 'with':
          error("'with' statements are not supported");
        case 'debugger':
          next();
          consumeSemi();
          return EmptyStmt(line);
      }
    }
    if (tok.type == TokType.ident) {
      if (_isLetDecl()) {
        final d = _parseVarDecl();
        consumeSemi();
        return d;
      }
      if (tok.value == 'async' && peekAt(1).isKeyword('function') && !peekAt(1).nlBefore) {
        error('async functions are not supported (DevFriend scripts have no Promises or timers)');
      }
      if (peekAt(1).isPunct(':')) {
        next();
        next();
        return LabeledStmt(line, tok.value, parseStatement());
      }
    }
    final e = parseExpression();
    consumeSemi();
    return ExprStmt(line, e);
  }

  BlockStmt parseBlock() {
    final line = peek.line;
    expectPunct('{');
    final body = <Stmt>[];
    while (!eatPunct('}')) {
      if (peek.type == TokType.eof) unexpected();
      body.add(parseStatement());
    }
    final lex = lexOf(body);
    _hoistBlockFunctions(lex);
    return BlockStmt(line, body, lex);
  }

  /// Sloppy-mode (Annex B) semantics: a function declared in a block is also a `var` of the enclosing
  /// function, assigned when the block is entered.
  void _hoistBlockFunctions(LexInfo lex) {
    for (final f in lex.funcs) {
      _varScopes.last.add(f.fn.name!);
    }
  }

  VarDecl _parseVarDecl() {
    final line = peek.line;
    final kind = next().value;
    return _declRest(kind, parseBindingTarget(), line, noIn: false);
  }

  VarDecl _declRest(String kind, Pattern first, int line, {required bool noIn}) {
    final decls = <Declarator>[];
    var target = first;
    while (true) {
      Expr? init;
      if (eatPunct('=')) {
        final saved = _noIn;
        _noIn = noIn;
        init = parseAssign();
        _noIn = saved;
      } else if (kind == 'const') {
        error('Missing initializer in const declaration');
      } else if (target is! IdentPat) {
        error('Missing initializer in destructuring declaration');
      }
      if (kind == 'var') _addVarNames(target);
      decls.add(Declarator(target, init));
      if (!eatPunct(',')) break;
      target = parseBindingTarget();
    }
    return VarDecl(line, kind, decls);
  }

  Stmt _parseFor() {
    final line = next().line;
    if (peek.isIdent('await')) error('for await is not supported');
    expectPunct('(');
    Stmt? init;
    if (eatPunct(';')) {
      // no init
    } else if (peek.isKeyword('var') || peek.isKeyword('const') || _isLetDecl()) {
      final dl = peek.line;
      final kind = next().value;
      final target = parseBindingTarget();
      if (peek.isIdent('of') || peek.isKeyword('in')) {
        final isOf = next().value == 'of';
        final right = isOf ? _withIn(parseAssign) : _withIn(parseExpression);
        expectPunct(')');
        if (kind == 'var') _addVarNames(target);
        return ForInOfStmt(line, declKind: kind, target: target, right: right, body: parseStatement(), isOf: isOf);
      }
      init = _declRest(kind, target, dl, noIn: true);
      expectPunct(';');
    } else {
      final saved = _noIn;
      _noIn = true;
      final e = parseExpression();
      _noIn = saved;
      if (peek.isIdent('of') || peek.isKeyword('in')) {
        final isOf = next().value == 'of';
        final target = _toPattern(e);
        final right = isOf ? _withIn(parseAssign) : _withIn(parseExpression);
        expectPunct(')');
        return ForInOfStmt(line, declKind: null, target: target, right: right, body: parseStatement(), isOf: isOf);
      }
      init = ExprStmt(e.line, e);
      expectPunct(';');
    }
    final test = peek.isPunct(';') ? null : _withIn(parseExpression);
    expectPunct(';');
    final update = peek.isPunct(')') ? null : _withIn(parseExpression);
    expectPunct(')');
    return ForStmt(line, init, test, update, parseStatement());
  }

  Stmt _parseTry() {
    final line = next().line;
    final block = parseBlock();
    Pattern? param;
    BlockStmt? handler;
    BlockStmt? fin;
    if (peek.isKeyword('catch')) {
      next();
      if (eatPunct('(')) {
        param = parseBindingTarget();
        expectPunct(')');
      }
      handler = parseBlock();
    }
    if (peek.isKeyword('finally')) {
      next();
      fin = parseBlock();
    }
    if (handler == null && fin == null) error('Missing catch or finally after try');
    return TryStmt(line, block, param, handler, fin);
  }

  Stmt _parseSwitch() {
    final line = next().line;
    expectPunct('(');
    final disc = _withIn(parseExpression);
    expectPunct(')');
    expectPunct('{');
    final cases = <SwitchCase>[];
    var sawDefault = false;
    while (!eatPunct('}')) {
      Expr? test;
      if (peek.isKeyword('case')) {
        next();
        test = _withIn(parseExpression);
      } else if (peek.isKeyword('default')) {
        if (sawDefault) error('More than one default clause in switch statement');
        sawDefault = true;
        next();
      } else {
        unexpected();
      }
      expectPunct(':');
      final body = <Stmt>[];
      while (!peek.isKeyword('case') && !peek.isKeyword('default') && !peek.isPunct('}')) {
        if (peek.type == TokType.eof) unexpected();
        body.add(parseStatement());
      }
      cases.add(SwitchCase(test, body));
    }
    final lex = lexOf([for (final c in cases) ...c.body]);
    _hoistBlockFunctions(lex);
    return SwitchStmt(line, disc, cases, lex);
  }

  // ------------------------------------------------------------ patterns

  Pattern parseBindingTarget() {
    final tok = peek;
    if (tok.type == TokType.ident) {
      next();
      return IdentPat(tok.line, tok.value);
    }
    if (tok.isPunct('[')) {
      next();
      final elems = <Pattern?>[];
      Pattern? rest;
      while (!eatPunct(']')) {
        if (eatPunct(',')) {
          elems.add(null);
          continue;
        }
        if (eatPunct('...')) {
          rest = parseBindingTarget();
          eatPunct(',');
          expectPunct(']');
          break;
        }
        elems.add(_bindingElement());
        if (!peek.isPunct(']')) expectPunct(',');
      }
      return ArrPat(tok.line, elems, rest);
    }
    if (tok.isPunct('{')) {
      next();
      final props = <ObjPatProp>[];
      Pattern? rest;
      while (!eatPunct('}')) {
        if (eatPunct('...')) {
          final r = next();
          if (r.type != TokType.ident) unexpected(r);
          rest = IdentPat(r.line, r.value);
          eatPunct(',');
          expectPunct('}');
          break;
        }
        final kt = peek;
        String? key;
        Expr? ck;
        if (eatPunct('[')) {
          ck = _withIn(parseAssign);
          expectPunct(']');
        } else {
          key = _propertyKey();
        }
        Pattern value;
        if (eatPunct(':')) {
          value = _bindingElement();
        } else {
          if (kt.type != TokType.ident) unexpected(kt);
          value = IdentPat(kt.line, key!);
          if (eatPunct('=')) value = DefaultPat(kt.line, value, _withIn(parseAssign));
        }
        props.add(ObjPatProp(key: key, computedKey: ck, value: value));
        if (!peek.isPunct('}')) expectPunct(',');
      }
      return ObjPat(tok.line, props, rest);
    }
    unexpected();
  }

  Pattern _bindingElement() {
    final p = parseBindingTarget();
    if (eatPunct('=')) return DefaultPat(p.line, p, _withIn(parseAssign));
    return p;
  }

  String _propertyKey() {
    final tok = next();
    switch (tok.type) {
      case TokType.ident:
      case TokType.keyword:
      case TokType.string:
        return tok.value;
      case TokType.number:
        return numberToString(tok.number);
      default:
        if (tok.isPunct('#')) error('Private class members are not supported', tok);
        unexpected(tok);
    }
  }

  void _addVarNames(Pattern p) => _varScopes.last.addAll(patternNames(p));

  Pattern _toPattern(Expr e) {
    switch (e) {
      case Ident():
        return IdentPat(e.line, e.name);
      case MemberExpr():
        if (e.optional) break;
        return MemberPat(e.line, e);
      case AssignExpr():
        if (e.op != '=') break;
        return DefaultPat(e.line, e.target, e.value);
      case ArrayLit():
        final elems = <Pattern?>[];
        Pattern? rest;
        for (var k = 0; k < e.elements.length; k++) {
          final el = e.elements[k];
          if (el is SpreadExpr) {
            if (k != e.elements.length - 1) error('Rest element must be last element', null);
            rest = _toPattern(el.arg);
          } else {
            elems.add(el == null ? null : _toPattern(el));
          }
        }
        return ArrPat(e.line, elems, rest);
      case ObjectLit():
        final props = <ObjPatProp>[];
        Pattern? rest;
        for (final p in e.props) {
          if (p.kind == PropKind.spread) {
            rest = _toPattern(p.value);
            continue;
          }
          Pattern v;
          if (p.shorthand) {
            v = IdentPat(e.line, p.key!);
            if (p.shorthandDefault != null) v = DefaultPat(e.line, v, p.shorthandDefault!);
          } else {
            v = _toPattern(p.value);
          }
          props.add(ObjPatProp(key: p.key, computedKey: p.computedKey, value: v));
        }
        return ObjPat(e.line, props, rest);
      default:
        break;
    }
    throw JsSyntaxError('Invalid destructuring assignment target', e.line);
  }

  // ------------------------------------------------------------ functions

  FunctionNode _parseFunction({required bool isDecl}) {
    final line = next().line; // 'function'
    if (peek.isPunct('*')) error('Generator functions are not supported');
    String? name;
    if (peek.type == TokType.ident) {
      name = next().value;
    } else if (isDecl) {
      unexpected();
    }
    expectPunct('(');
    final (params, rest) = _params();
    return _functionBody(line, name, params, rest, isArrow: false);
  }

  (List<Pattern>, Pattern?) _params() {
    final params = <Pattern>[];
    Pattern? rest;
    while (!eatPunct(')')) {
      if (eatPunct('...')) {
        rest = parseBindingTarget();
        expectPunct(')');
        break;
      }
      params.add(_bindingElement());
      if (!peek.isPunct(')')) expectPunct(',');
    }
    return (params, rest);
  }

  FunctionNode _functionBody(int line, String? name, List<Pattern> params, Pattern? rest, {required bool isArrow}) {
    expectPunct('{');
    _varScopes.add(<String>{});
    final saved = _noIn;
    _noIn = false;
    final body = <Stmt>[];
    while (!eatPunct('}')) {
      if (peek.type == TokType.eof) unexpected();
      body.add(parseStatement());
    }
    _noIn = saved;
    final vars = _varScopes.removeLast();
    return FunctionNode(
      line: line,
      name: name,
      params: params,
      rest: rest,
      isArrow: isArrow,
      body: body,
      varNames: vars,
      lex: lexOf(body),
    );
  }

  Expr _arrow(int line, List<Pattern> params, Pattern? rest) {
    final arrowTok = peek;
    if (!arrowTok.isPunct('=>')) unexpected();
    if (arrowTok.nlBefore) error("Line terminator not permitted before '=>'");
    next();
    if (peek.isPunct('{')) {
      return FuncExpr(line, _functionBody(line, null, params, rest, isArrow: true));
    }
    final body = parseAssign();
    return FuncExpr(
      line,
      FunctionNode(
        line: line,
        name: null,
        params: params,
        rest: rest,
        isArrow: true,
        exprBody: body,
        varNames: const {},
        lex: LexInfo.empty,
      ),
    );
  }

  bool _isArrowAt(int k) {
    if (!t[k].isPunct('(')) return false;
    var depth = 0;
    for (var j = k; j < t.length; j++) {
      final tok = t[j];
      if (tok.type == TokType.eof) return false;
      if (tok.type != TokType.punct) continue;
      switch (tok.value) {
        case '(':
        case '[':
        case '{':
          depth++;
        case ')':
        case ']':
        case '}':
          depth--;
          if (depth == 0) {
            final n = j + 1 < t.length ? t[j + 1] : t.last;
            return tok.value == ')' && n.isPunct('=>') && !n.nlBefore;
          }
      }
    }
    return false;
  }

  // ------------------------------------------------------------ expressions

  Expr parseExpression() {
    final first = parseAssign();
    if (!peek.isPunct(',')) return first;
    final list = <Expr>[first];
    while (eatPunct(',')) {
      list.add(parseAssign());
    }
    return SeqExpr(first.line, list);
  }

  Expr parseAssign() {
    _enter();
    try {
      return _assign();
    } finally {
      _leave();
    }
  }

  Expr _assign() {
    final tok = peek;
    if (tok.type == TokType.ident) {
      final n = peekAt(1);
      if (n.isPunct('=>') && !n.nlBefore) {
        next();
        return _arrow(tok.line, [IdentPat(tok.line, tok.value)], null);
      }
      if (tok.value == 'async' &&
          !n.nlBefore &&
          (n.type == TokType.ident || n.isKeyword('function') || (n.isPunct('(') && _isArrowAt(i + 1)))) {
        error('async functions are not supported (DevFriend scripts have no Promises or timers)');
      }
    }
    if (tok.isPunct('(') && _isArrowAt(i)) {
      next();
      final (params, rest) = _params();
      return _arrow(tok.line, params, rest);
    }
    final lhs = _conditional();
    final op = peek;
    if (op.type == TokType.punct && _assignOps.contains(op.value)) {
      next();
      Pattern target;
      if (op.value == '=' && (lhs is ArrayLit || lhs is ObjectLit)) {
        target = _toPattern(lhs);
      } else if (lhs is Ident) {
        target = IdentPat(lhs.line, lhs.name);
      } else if (lhs is MemberExpr && !lhs.optional) {
        target = MemberPat(lhs.line, lhs);
      } else {
        error('Invalid left-hand side in assignment', op);
      }
      final value = parseAssign();
      return AssignExpr(op.line, op.value, target, value);
    }
    return lhs;
  }

  Expr _conditional() {
    final test = _binary(0);
    if (!peek.isPunct('?')) return test;
    next();
    final cons = _withIn(parseAssign);
    expectPunct(':');
    final alt = parseAssign();
    return CondExpr(test.line, test, cons, alt);
  }

  int _precOf(Token tok) {
    if (tok.type == TokType.punct) return _binPrecedence[tok.value] ?? -1;
    if (tok.type == TokType.keyword) {
      if (tok.value == 'instanceof') return 8;
      if (tok.value == 'in') return _noIn ? -1 : 8;
    }
    return -1;
  }

  Expr _binary(int minPrec) {
    var left = _unary();
    while (true) {
      final tok = peek;
      final prec = _precOf(tok);
      if (prec < 0 || prec < minPrec) break;
      next();
      _enter();
      final right = tok.value == '**' ? _binary(prec) : _binary(prec + 1);
      _leave();
      left = (tok.value == '&&' || tok.value == '||' || tok.value == '??')
          ? LogicalExpr(tok.line, tok.value, left, right)
          : BinaryExpr(tok.line, tok.value, left, right);
    }
    return left;
  }

  Expr _checkUpdateTarget(Expr e, Token tok) {
    if (e is Ident || (e is MemberExpr && !e.optional)) return e;
    error('Invalid left-hand side expression in ${tok.value} operation', tok);
  }

  Expr _unary() {
    final tok = peek;
    if (tok.type == TokType.punct && const {'!', '-', '+', '~'}.contains(tok.value)) {
      next();
      _enter();
      final arg = _unary();
      _leave();
      return UnaryExpr(tok.line, tok.value, arg);
    }
    if (tok.isPunct('++') || tok.isPunct('--')) {
      next();
      _enter();
      final target = _checkUpdateTarget(_unary(), tok);
      _leave();
      return UpdateExpr(tok.line, tok.value, true, target);
    }
    if (tok.type == TokType.keyword && const {'typeof', 'void', 'delete'}.contains(tok.value)) {
      next();
      _enter();
      final arg = _unary();
      _leave();
      return UnaryExpr(tok.line, tok.value, arg);
    }
    if (tok.isIdent('await')) {
      final n = peekAt(1);
      if (!n.nlBefore &&
          (n.type == TokType.ident ||
              n.type == TokType.number ||
              n.type == TokType.string ||
              n.type == TokType.template ||
              (n.type == TokType.keyword && const {'this', 'new', 'function', 'null', 'true', 'false'}.contains(n.value)))) {
        error('await is not supported (DevFriend scripts have no Promises or timers)');
      }
    }
    final e = _callMember();
    final p = peek;
    if ((p.isPunct('++') || p.isPunct('--')) && !p.nlBefore) {
      _checkUpdateTarget(e, p);
      next();
      return UpdateExpr(p.line, p.value, false, e);
    }
    return e;
  }

  String _memberName() {
    final tok = next();
    if (tok.type == TokType.ident || tok.type == TokType.keyword) return tok.value;
    if (tok.isPunct('#')) error('Private class members are not supported', tok);
    unexpected(tok);
  }

  List<Expr> _args() => _withIn(() {
        final args = <Expr>[];
        while (!eatPunct(')')) {
          if (peek.isPunct('...')) {
            final s = next();
            args.add(SpreadExpr(s.line, parseAssign()));
          } else {
            args.add(parseAssign());
          }
          if (!peek.isPunct(')')) expectPunct(',');
        }
        return args;
      });

  Expr _callMember() {
    Expr e = peek.isKeyword('new') ? _new() : _primary();
    var chain = false;
    while (true) {
      final tok = peek;
      if (tok.isPunct('.')) {
        next();
        e = MemberExpr(tok.line, e, name: _memberName());
      } else if (tok.isPunct('?.')) {
        next();
        chain = true;
        if (eatPunct('(')) {
          e = CallExpr(tok.line, e, _args(), optional: true);
        } else if (eatPunct('[')) {
          final p = _withIn(parseExpression);
          expectPunct(']');
          e = MemberExpr(tok.line, e, prop: p, optional: true);
        } else {
          e = MemberExpr(tok.line, e, name: _memberName(), optional: true);
        }
      } else if (tok.isPunct('[')) {
        next();
        final p = _withIn(parseExpression);
        expectPunct(']');
        e = MemberExpr(tok.line, e, prop: p);
      } else if (tok.isPunct('(')) {
        next();
        e = CallExpr(tok.line, e, _args());
      } else if (tok.type == TokType.template) {
        error('Tagged template literals are not supported', tok);
      } else {
        break;
      }
    }
    return chain ? OptionalChain(e.line, e) : e;
  }

  Expr _new() {
    final line = next().line;
    if (peek.isPunct('.')) error('new.target is not supported');
    _enter();
    Expr callee = peek.isKeyword('new') ? _new() : _primary();
    _leave();
    while (true) {
      final tok = peek;
      if (tok.isPunct('.')) {
        next();
        callee = MemberExpr(tok.line, callee, name: _memberName());
      } else if (tok.isPunct('[')) {
        next();
        final p = _withIn(parseExpression);
        expectPunct(']');
        callee = MemberExpr(tok.line, callee, prop: p);
      } else {
        break;
      }
    }
    final args = eatPunct('(') ? _args() : <Expr>[];
    return NewExpr(line, callee, args);
  }

  Expr _subParse(List<Token> toks) {
    final p = Parser(toks, varScopes: _varScopes, depth: _depth);
    final e = p.parseExpression();
    if (p.peek.type != TokType.eof) p.unexpected();
    return e;
  }

  Expr _primary() {
    final tok = peek;
    switch (tok.type) {
      case TokType.number:
        next();
        return NumLit(tok.line, tok.number);
      case TokType.string:
        next();
        return StrLit(tok.line, tok.value);
      case TokType.template:
        next();
        final parts = tok.template!;
        return TemplateLit(tok.line, parts.cooked, [for (final x in parts.exprs) _subParse(x)]);
      case TokType.regex:
        next();
        try {
          compileJsRegExp(tok.value, tok.flags);
        } on FormatException catch (e) {
          error(e.message, tok);
        }
        return RegexLit(tok.line, tok.value, tok.flags);
      case TokType.ident:
        next();
        return Ident(tok.line, tok.value);
      case TokType.keyword:
        switch (tok.value) {
          case 'this':
            next();
            return ThisExpr(tok.line);
          case 'null':
            next();
            return NullLit(tok.line);
          case 'true':
            next();
            return BoolLit(tok.line, true);
          case 'false':
            next();
            return BoolLit(tok.line, false);
          case 'function':
            return FuncExpr(tok.line, _parseFunction(isDecl: false));
          case 'class':
            error('Class expressions are not supported in DevFriend scripts');
          case 'super':
            error("'super' is not supported");
          case 'import':
            error('Dynamic import() is not supported');
        }
        unexpected();
      case TokType.punct:
        if (tok.value == '(') {
          next();
          final e = _withIn(parseExpression);
          expectPunct(')');
          return e;
        }
        if (tok.value == '[') return _arrayLiteral();
        if (tok.value == '{') return _objectLiteral();
        if (tok.value == '#') error('Private class members are not supported');
        unexpected();
      case TokType.eof:
        unexpected();
    }
  }

  Expr _arrayLiteral() {
    final line = next().line;
    return _withIn(() {
      final els = <Expr?>[];
      while (!eatPunct(']')) {
        if (eatPunct(',')) {
          els.add(null);
          continue;
        }
        if (peek.isPunct('...')) {
          final s = next();
          els.add(SpreadExpr(s.line, parseAssign()));
        } else {
          els.add(parseAssign());
        }
        if (!peek.isPunct(']')) expectPunct(',');
      }
      return ArrayLit(line, els);
    });
  }

  Expr _objectLiteral() {
    final line = next().line;
    return _withIn(() {
      final props = <PropDef>[];
      while (!eatPunct('}')) {
        if (eatPunct('...')) {
          props.add(PropDef(kind: PropKind.spread, value: parseAssign()));
        } else {
          final tok = peek;
          final n = peekAt(1);
          final plainNext = n.isPunct(':') || n.isPunct('(') || n.isPunct(',') || n.isPunct('}') || n.isPunct('=');
          if ((tok.isIdent('get') || tok.isIdent('set')) && !plainNext) {
            error('Getters and setters are not supported in DevFriend scripts');
          }
          if (tok.isIdent('async') && !plainNext) error('async methods are not supported');
          if (tok.isPunct('*')) error('Generator methods are not supported');
          String? key;
          Expr? ck;
          if (eatPunct('[')) {
            ck = parseAssign();
            expectPunct(']');
          } else {
            key = _propertyKey();
          }
          if (eatPunct(':')) {
            props.add(PropDef(kind: PropKind.init, key: key, computedKey: ck, value: parseAssign()));
          } else if (peek.isPunct('(')) {
            next();
            final (params, rest) = _params();
            final fn = _functionBody(tok.line, key, params, rest, isArrow: false);
            props.add(PropDef(kind: PropKind.init, key: key, computedKey: ck, value: FuncExpr(tok.line, fn)));
          } else if (tok.type == TokType.ident && (peek.isPunct(',') || peek.isPunct('}'))) {
            props.add(PropDef(kind: PropKind.init, key: key, value: Ident(tok.line, key!), shorthand: true));
          } else if (tok.type == TokType.ident && peek.isPunct('=')) {
            next();
            final def = parseAssign();
            props.add(PropDef(kind: PropKind.init, key: key, value: Ident(tok.line, key!), shorthand: true, shorthandDefault: def));
          } else {
            unexpected();
          }
        }
        if (!peek.isPunct('}')) expectPunct(',');
      }
      return ObjectLit(line, props);
    });
  }
}

/// Names bound by a pattern.
List<String> patternNames(Pattern p) {
  final out = <String>[];
  void walk(Pattern q) {
    switch (q) {
      case IdentPat():
        out.add(q.name);
      case MemberPat():
        break;
      case ObjPat():
        for (final x in q.props) {
          walk(x.value);
        }
        if (q.rest != null) walk(q.rest!);
      case ArrPat():
        for (final x in q.elements) {
          if (x != null) walk(x);
        }
        if (q.rest != null) walk(q.rest!);
      case DefaultPat():
        walk(q.target);
    }
  }

  walk(p);
  return out;
}

/// Lexical (block-scoped) declarations directly inside [body].
LexInfo lexOf(List<Stmt> body) {
  final lets = <String>[];
  final consts = <String>[];
  final funcs = <FuncDecl>[];
  for (final s in body) {
    if (s is VarDecl && s.kind != 'var') {
      for (final d in s.decls) {
        (s.kind == 'const' ? consts : lets).addAll(patternNames(d.target));
      }
    } else if (s is FuncDecl) {
      funcs.add(s);
    }
  }
  if (lets.isEmpty && consts.isEmpty && funcs.isEmpty) return LexInfo.empty;
  return LexInfo(lets, consts, funcs);
}
