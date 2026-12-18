/// Static compatibility analysis of a script (no execution): parse errors, used `pm` APIs and APIs outside
/// the supported subset, found by walking identifiers and member chains in the AST with lexical scopes, so
/// a script's own `data`, `_` or `require` binding is not mistaken for the unsupported global of that name.
library;

import 'js_ast.dart';
import 'js_builtins.dart' show unsupportedGlobalNames;
import 'js_lexer.dart';
import 'js_parser.dart';
import 'script_api.dart';
import 'script_catalog.dart';

final RegExp _mutating = RegExp(r'^pm\.(environment|globals|collectionVariables|variables)\.(set|unset|clear)$');

const Set<String> _writableScopes = {'environment', 'globals', 'collectionVariables', 'variables'};

ScriptAnalysis analyzeScript(String source) {
  Program program;
  try {
    program = parseProgram(source);
  } on JsSyntaxError catch (e) {
    return ScriptAnalysis(parses: false, syntaxError: 'Line ${e.line}: ${e.message}');
  }
  final w = _Walker()..program(program);
  final used = w.used.toList();
  return ScriptAnalysis(
    parses: true,
    unsupportedApis: w.unsupported.toList(),
    usedApis: used,
    mutatesVariables: used.any(_mutating.hasMatch) || w.dynamicPmAccess,
  );
}

Iterable<String> _lexNames(LexInfo lex) => [...lex.lets, ...lex.consts, for (final f in lex.funcs) f.fn.name!];

class _Walker {
  final List<Set<String>> _scopes = [];
  final Set<String> used = {};
  final Set<String> unsupported = {};

  /// The script reaches `pm` (or a writable variable scope) in a way whose effect cannot be read statically.
  bool dynamicPmAccess = false;

  bool _declared(String name) {
    for (var i = _scopes.length - 1; i >= 0; i--) {
      if (_scopes[i].contains(name)) return true;
    }
    return false;
  }

  void _scoped(Iterable<String> names, void Function() body) {
    _scopes.add({...names});
    try {
      body();
    } finally {
      _scopes.removeLast();
    }
  }

  // ------------------------------------------------------------------ statements

  void program(Program p) => _scoped([...p.varNames, ..._lexNames(p.lex)], () => p.body.forEach(stmt));

  void function(FunctionNode fn) {
    final names = <String>[
      if (fn.name != null) fn.name!,
      for (final p in fn.params) ...patternNames(p),
      if (fn.rest != null) ...patternNames(fn.rest!),
      if (!fn.isArrow) 'arguments',
      ...fn.varNames,
      ..._lexNames(fn.lex),
    ];
    _scoped(names, () {
      for (final p in fn.params) {
        _patternExprs(p);
      }
      if (fn.rest != null) _patternExprs(fn.rest!);
      fn.body?.forEach(stmt);
      if (fn.exprBody != null) expr(fn.exprBody!);
    });
  }

  void stmt(Stmt s) {
    switch (s) {
      case VarDecl():
        for (final d in s.decls) {
          _patternExprs(d.target);
          if (d.init != null) expr(d.init!);
        }
      case FuncDecl():
        function(s.fn);
      case ExprStmt():
        expr(s.expr);
      case ReturnStmt():
        if (s.arg != null) expr(s.arg!);
      case ThrowStmt():
        expr(s.arg);
      case IfStmt():
        expr(s.test);
        stmt(s.cons);
        if (s.alt != null) stmt(s.alt!);
      case BlockStmt():
        _scoped(_lexNames(s.lex), () => s.body.forEach(stmt));
      case ForStmt():
        final init = s.init;
        final names = init is VarDecl && init.kind != 'var' ? [for (final d in init.decls) ...patternNames(d.target)] : const <String>[];
        _scoped(names, () {
          if (init != null) stmt(init);
          if (s.test != null) expr(s.test!);
          if (s.update != null) expr(s.update!);
          stmt(s.body);
        });
      case ForInOfStmt():
        expr(s.right);
        final kind = s.declKind;
        _scoped(kind == 'let' || kind == 'const' ? patternNames(s.target) : const [], () {
          _patternExprs(s.target);
          stmt(s.body);
        });
      case WhileStmt():
        expr(s.test);
        stmt(s.body);
      case DoWhileStmt():
        stmt(s.body);
        expr(s.test);
      case TryStmt():
        stmt(s.block);
        final handler = s.handler;
        if (handler != null) {
          final param = s.param;
          _scoped(param == null ? const [] : patternNames(param), () {
            if (param != null) _patternExprs(param);
            stmt(handler);
          });
        }
        if (s.finalizer != null) stmt(s.finalizer!);
      case SwitchStmt():
        expr(s.disc);
        _scoped(_lexNames(s.lex), () {
          for (final c in s.cases) {
            if (c.test != null) expr(c.test!);
            c.body.forEach(stmt);
          }
        });
      case LabeledStmt():
        stmt(s.body);
      case BreakStmt():
      case ContinueStmt():
      case EmptyStmt():
        break;
    }
  }

  /// Expressions inside a pattern (defaults, computed keys, member targets).
  void _patternExprs(Pattern p) {
    switch (p) {
      case IdentPat():
        break;
      case MemberPat():
        expr(p.member);
      case ObjPat():
        for (final x in p.props) {
          if (x.computedKey != null) expr(x.computedKey!);
          _patternExprs(x.value);
        }
        if (p.rest != null) _patternExprs(p.rest!);
      case ArrPat():
        for (final x in p.elements) {
          if (x != null) _patternExprs(x);
        }
        if (p.rest != null) _patternExprs(p.rest!);
      case DefaultPat():
        _patternExprs(p.target);
        expr(p.defaultValue);
    }
  }

  // ------------------------------------------------------------------ expressions

  /// Static dotted name of a member chain rooted at an identifier, or null.
  List<String>? _chain(Expr e) {
    if (e is Ident) return [e.name];
    if (e is OptionalChain) return _chain(e.expr);
    if (e is MemberExpr) {
      final base = _chain(e.object);
      if (base == null) return null;
      final name = e.name ?? (e.prop is StrLit ? (e.prop as StrLit).value : null);
      if (name == null) {
        if (base.first == 'pm' && !_declared('pm')) dynamicPmAccess = true;
        return null;
      }
      return [...base, name];
    }
    return null;
  }

  void _recordChain(List<String> chain) {
    final root = chain.first;
    if (_declared(root)) return;
    final dotted = chain.join('.');
    if (root == 'pm' || root == 'console' || root == 'postman') {
      used.add(dotted);
      if (root == 'postman') {
        unsupported.add(chain.length > 1 ? 'postman.${chain[1]}' : 'postman');
        return;
      }
      if (root == 'pm' && chain.length == 2 && _writableScopes.contains(chain[1])) dynamicPmAccess = true;
      for (final p in unsupportedPmPaths) {
        if (dotted == p || dotted.startsWith('$p.')) unsupported.add(p);
      }
    } else if (unsupportedGlobalNames.contains(root)) {
      unsupported.add(root);
    }
  }

  /// Chai chain words after `pm.expect(…)` or `pm.response.to`, with the root label.
  (String, List<String>)? _chaiWords(Expr e) {
    final words = <String>[];
    var cur = e;
    while (true) {
      if (cur is OptionalChain) {
        cur = cur.expr;
        continue;
      }
      if (cur is MemberExpr) {
        final c = _chain(cur);
        if (c != null && c.join('.') == 'pm.response.to') return ('pm.response.to', words.reversed.toList());
        final name = cur.name ?? (cur.prop is StrLit ? (cur.prop as StrLit).value : null);
        if (name == null) return null;
        words.add(name);
        cur = cur.object;
        continue;
      }
      if (cur is CallExpr) {
        final c = _chain(cur.callee);
        if (c != null && c.join('.') == 'pm.expect') return ('pm.expect(…)', words.reversed.toList());
        cur = cur.callee;
        continue;
      }
      return null;
    }
  }

  void _checkChai(Expr e) {
    if (_declared('pm')) return;
    final r = _chaiWords(e);
    if (r == null || r.$2.isEmpty) return;
    final (root, words) = r;
    for (var i = 0; i < words.length; i++) {
      final w = words[i];
      final ok = chaiLanguageChains.contains(w) || chaiAssertionWords.contains(w) || chaiResponseWords.contains(w);
      if (!ok) {
        unsupported.add('$root.${words.sublist(0, i + 1).join('.')}');
        return;
      }
    }
  }

  void expr(Expr e) {
    switch (e) {
      case Ident():
        if (_declared(e.name)) return;
        if (e.name == 'postman') {
          used.add('postman');
          unsupported.add('postman');
        } else if (e.name == 'pm') {
          // `pm` passed around as a value: its use cannot be followed statically.
          dynamicPmAccess = true;
        } else if (unsupportedGlobalNames.contains(e.name)) {
          unsupported.add(e.name);
        }
      case MemberExpr():
        _checkChai(e);
        final c = _chain(e);
        if (c == null) {
          expr(e.object);
          if (e.prop != null) expr(e.prop!);
          return;
        }
        _recordChain(c);
        // Visit computed keys only; the root identifier was handled as part of the chain.
        Expr cur = e;
        while (cur is MemberExpr || cur is OptionalChain) {
          if (cur is OptionalChain) {
            cur = cur.expr;
            continue;
          }
          final m = cur as MemberExpr;
          if (m.prop != null) expr(m.prop!);
          cur = m.object;
        }
      case TemplateLit():
        e.exprs.forEach(expr);
      case SpreadExpr():
        expr(e.arg);
      case ArrayLit():
        for (final x in e.elements) {
          if (x != null) expr(x);
        }
      case ObjectLit():
        for (final p in e.props) {
          if (p.computedKey != null) expr(p.computedKey!);
          expr(p.value);
          if (p.shorthandDefault != null) expr(p.shorthandDefault!);
        }
      case FuncExpr():
        function(e.fn);
      case UnaryExpr():
        expr(e.arg);
      case UpdateExpr():
        expr(e.target);
      case BinaryExpr():
        expr(e.left);
        expr(e.right);
      case LogicalExpr():
        expr(e.left);
        expr(e.right);
      case CondExpr():
        expr(e.test);
        expr(e.cons);
        expr(e.alt);
      case AssignExpr():
        _patternExprs(e.target);
        expr(e.value);
      case SeqExpr():
        e.exprs.forEach(expr);
      case CallExpr():
        expr(e.callee);
        e.args.forEach(expr);
      case NewExpr():
        expr(e.callee);
        e.args.forEach(expr);
      case OptionalChain():
        expr(e.expr);
      case NumLit():
      case StrLit():
      case BoolLit():
      case NullLit():
      case RegexLit():
      case ThisExpr():
        break;
    }
  }
}
