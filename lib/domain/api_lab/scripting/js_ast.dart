/// AST of the JavaScript subset understood by the DevFriend script sandbox.
library;

// ---------------------------------------------------------------- expressions

sealed class Expr {
  Expr(this.line);
  final int line;
}

class NumLit extends Expr {
  NumLit(super.line, this.value);
  final double value;
}

class StrLit extends Expr {
  StrLit(super.line, this.value);
  final String value;
}

class BoolLit extends Expr {
  BoolLit(super.line, this.value);
  final bool value;
}

class NullLit extends Expr {
  NullLit(super.line);
}

class TemplateLit extends Expr {
  TemplateLit(super.line, this.quasis, this.exprs);
  final List<String> quasis;
  final List<Expr> exprs;
}

class RegexLit extends Expr {
  RegexLit(super.line, this.pattern, this.flags);
  final String pattern;
  final String flags;
}

class Ident extends Expr {
  Ident(super.line, this.name);
  final String name;
}

class ThisExpr extends Expr {
  ThisExpr(super.line);
}

class SpreadExpr extends Expr {
  SpreadExpr(super.line, this.arg);
  final Expr arg;
}

class ArrayLit extends Expr {
  ArrayLit(super.line, this.elements);

  /// `null` entries are holes.
  final List<Expr?> elements;
}

enum PropKind { init, spread }

class PropDef {
  PropDef({required this.kind, this.key, this.computedKey, required this.value, this.shorthand = false, this.shorthandDefault});
  final PropKind kind;
  final String? key;
  final Expr? computedKey;
  final Expr value;
  final bool shorthand;

  /// `{a = 1}` cover grammar; only valid once converted to a destructuring pattern.
  final Expr? shorthandDefault;
}

class ObjectLit extends Expr {
  ObjectLit(super.line, this.props);
  final List<PropDef> props;
}

class FuncExpr extends Expr {
  FuncExpr(super.line, this.fn);
  final FunctionNode fn;
}

class UnaryExpr extends Expr {
  UnaryExpr(super.line, this.op, this.arg);
  final String op;
  final Expr arg;
}

class UpdateExpr extends Expr {
  UpdateExpr(super.line, this.op, this.prefix, this.target);
  final String op;
  final bool prefix;
  final Expr target; // Ident or Member
}

class BinaryExpr extends Expr {
  BinaryExpr(super.line, this.op, this.left, this.right);
  final String op;
  final Expr left;
  final Expr right;
}

class LogicalExpr extends Expr {
  LogicalExpr(super.line, this.op, this.left, this.right);
  final String op;
  final Expr left;
  final Expr right;
}

class CondExpr extends Expr {
  CondExpr(super.line, this.test, this.cons, this.alt);
  final Expr test;
  final Expr cons;
  final Expr alt;
}

class AssignExpr extends Expr {
  AssignExpr(super.line, this.op, this.target, this.value);
  final String op;
  final Pattern target;
  final Expr value;
}

class SeqExpr extends Expr {
  SeqExpr(super.line, this.exprs);
  final List<Expr> exprs;
}

class MemberExpr extends Expr {
  MemberExpr(super.line, this.object, {this.name, this.prop, this.optional = false});
  final Expr object;

  /// Static property name (`a.b`), or null when [prop] is computed (`a[b]`).
  final String? name;
  final Expr? prop;
  final bool optional;
}

class CallExpr extends Expr {
  CallExpr(super.line, this.callee, this.args, {this.optional = false});
  final Expr callee;
  final List<Expr> args;
  final bool optional;
}

class NewExpr extends Expr {
  NewExpr(super.line, this.callee, this.args);
  final Expr callee;
  final List<Expr> args;
}

/// Boundary of an optional chain (`a?.b.c`): a short-circuit anywhere inside yields `undefined`.
class OptionalChain extends Expr {
  OptionalChain(super.line, this.expr);
  final Expr expr;
}

// ---------------------------------------------------------------- patterns

sealed class Pattern {
  Pattern(this.line);
  final int line;
}

class IdentPat extends Pattern {
  IdentPat(super.line, this.name);
  final String name;
}

class MemberPat extends Pattern {
  MemberPat(super.line, this.member);
  final MemberExpr member;
}

class ObjPatProp {
  ObjPatProp({this.key, this.computedKey, required this.value});
  final String? key;
  final Expr? computedKey;
  final Pattern value;
}

class ObjPat extends Pattern {
  ObjPat(super.line, this.props, this.rest);
  final List<ObjPatProp> props;
  final Pattern? rest;
}

class ArrPat extends Pattern {
  ArrPat(super.line, this.elements, this.rest);
  final List<Pattern?> elements;
  final Pattern? rest;
}

class DefaultPat extends Pattern {
  DefaultPat(super.line, this.target, this.defaultValue);
  final Pattern target;
  final Expr defaultValue;
}

// ---------------------------------------------------------------- functions

class FunctionNode {
  FunctionNode({
    required this.line,
    required this.name,
    required this.params,
    required this.rest,
    required this.isArrow,
    this.body,
    this.exprBody,
    required this.varNames,
    required this.lex,
  });
  final int line;
  final String? name;
  final List<Pattern> params;
  final Pattern? rest;
  final bool isArrow;
  final List<Stmt>? body;
  final Expr? exprBody;

  /// `var` names hoisted to the function scope.
  final Set<String> varNames;

  /// Lexical declarations of the top-level statement list of the body.
  final LexInfo lex;

  int get arity {
    var n = 0;
    for (final p in params) {
      if (p is DefaultPat) break;
      n++;
    }
    return n;
  }
}

/// Lexically scoped names declared directly in a statement list.
class LexInfo {
  LexInfo(this.lets, this.consts, this.funcs);
  final List<String> lets;
  final List<String> consts;
  final List<FuncDecl> funcs;

  bool get isEmpty => lets.isEmpty && consts.isEmpty && funcs.isEmpty;

  static final LexInfo empty = LexInfo(const [], const [], const []);
}

// ---------------------------------------------------------------- statements

sealed class Stmt {
  Stmt(this.line);
  final int line;
}

class ExprStmt extends Stmt {
  ExprStmt(super.line, this.expr);
  final Expr expr;
}

class Declarator {
  Declarator(this.target, this.init);
  final Pattern target;
  final Expr? init;
}

class VarDecl extends Stmt {
  VarDecl(super.line, this.kind, this.decls);
  final String kind; // var | let | const
  final List<Declarator> decls;
}

class FuncDecl extends Stmt {
  FuncDecl(super.line, this.fn);
  final FunctionNode fn;
}

class ReturnStmt extends Stmt {
  ReturnStmt(super.line, this.arg);
  final Expr? arg;
}

class IfStmt extends Stmt {
  IfStmt(super.line, this.test, this.cons, this.alt);
  final Expr test;
  final Stmt cons;
  final Stmt? alt;
}

class BlockStmt extends Stmt {
  BlockStmt(super.line, this.body, this.lex);
  final List<Stmt> body;
  final LexInfo lex;
}

class ForStmt extends Stmt {
  ForStmt(super.line, this.init, this.test, this.update, this.body);
  final Stmt? init; // VarDecl or ExprStmt
  final Expr? test;
  final Expr? update;
  final Stmt body;
}

class ForInOfStmt extends Stmt {
  ForInOfStmt(super.line, {required this.declKind, required this.target, required this.right, required this.body, required this.isOf});
  final String? declKind; // var | let | const, or null for an assignment target
  final Pattern target;
  final Expr right;
  final Stmt body;
  final bool isOf;
}

class WhileStmt extends Stmt {
  WhileStmt(super.line, this.test, this.body);
  final Expr test;
  final Stmt body;
}

class DoWhileStmt extends Stmt {
  DoWhileStmt(super.line, this.body, this.test);
  final Stmt body;
  final Expr test;
}

class BreakStmt extends Stmt {
  BreakStmt(super.line, this.label);
  final String? label;
}

class ContinueStmt extends Stmt {
  ContinueStmt(super.line, this.label);
  final String? label;
}

class ThrowStmt extends Stmt {
  ThrowStmt(super.line, this.arg);
  final Expr arg;
}

class TryStmt extends Stmt {
  TryStmt(super.line, this.block, this.param, this.handler, this.finalizer);
  final BlockStmt block;
  final Pattern? param;
  final BlockStmt? handler;
  final BlockStmt? finalizer;
}

class SwitchCase {
  SwitchCase(this.test, this.body);
  final Expr? test; // null = default
  final List<Stmt> body;
}

class SwitchStmt extends Stmt {
  SwitchStmt(super.line, this.disc, this.cases, this.lex);
  final Expr disc;
  final List<SwitchCase> cases;
  final LexInfo lex;
}

class LabeledStmt extends Stmt {
  LabeledStmt(super.line, this.label, this.body);
  final String label;
  final Stmt body;
}

class EmptyStmt extends Stmt {
  EmptyStmt(super.line);
}

class Program {
  Program(this.body, this.varNames, this.lex);
  final List<Stmt> body;
  final Set<String> varNames;
  final LexInfo lex;
}
