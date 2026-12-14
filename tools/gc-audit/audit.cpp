// SPDX-License-Identifier: GPL-3.0-or-later
#include "clang/AST/ASTConsumer.h"
#include "clang/AST/ASTContext.h"
#include "clang/AST/DeclObjC.h"
#include "clang/AST/Expr.h"
#include "clang/Analysis/CFG.h"
#include "clang/Frontend/FrontendPluginRegistry.h"
#include "llvm/ADT/DenseMap.h"
#include "llvm/ADT/DenseSet.h"
#include "llvm/ADT/SmallVector.h"
#include "llvm/ADT/StringSwitch.h"

namespace
{
using namespace clang;

// A join may carry both bits: some paths refreshed the pointer, others
// still hold a pre-safepoint address.  Only definite writes kill old facts.
enum { fresh = 1, stale = 2 };
using State = llvm::DenseMap<const VarDecl *, unsigned>;

const VarDecl *
local (const Expr *expr)
{
  auto ref = dyn_cast<DeclRefExpr> (expr->IgnoreParenImpCasts ());
  auto var = ref ? dyn_cast<VarDecl> (ref->getDecl ()) : nullptr;
  return var && var->hasLocalStorage () && var->getType ()->isPointerType ()
           ? var : nullptr;
}

llvm::StringRef
callee (const CallExpr *call)
{
  auto fn = call->getDirectCallee ();
  return fn && fn->getIdentifier () ? fn->getName () : llvm::StringRef {};
}

// Direct calls only.  Extend this list as more callback boundaries are
// reviewed.  It is deliberately separate from recognition of raw pointers.
bool
safepoint (llvm::StringRef name)
{
  return llvm::StringSwitch<bool> (name)
    .Cases ("Fgarbage_collect", "maybe_gc", "Ffuncall", "Feval", true)
    .Cases ("call0", "call1", "call2", "call3", "calln", true)
    .Cases ("run_hook", "run_hook_with_args", "Frun_hook_with_args_until_failure", true)
    .Cases ("Fkill_buffer", "Fother_buffer", "replace_buffer_in_windows", true)
    .Cases ("kill_buffer_processes", "frames_discard_buffer", true)
    .Default (false);
}

void
assign (State &state, const VarDecl *var, const Expr *rhs)
{
  if (!var || !var->hasLocalStorage () || !var->getType ()->isPointerType ())
    return;
  unsigned bits = 0;
  if (rhs)
    {
      if (auto source = local (rhs))
        bits = state.lookup (source);
      else if (auto call = dyn_cast<CallExpr> (rhs->IgnoreParenImpCasts ()))
        {
          auto name = callee (call);
          if (name == "XBUFFER" || name == "XSTRING" || name == "XCONS"
              || name == "XVECTOR" || name == "XWINDOW"
              || name == "XFRAME" || name == "XPROCESS")
            bits = fresh;
        }
    }
  if (bits)
    state[var] = bits;
  else
    state.erase (var);
}

void
audit (Decl *fn, ASTContext &context, bool strict)
{
  CFG::BuildOptions options;
  options.setAlwaysAdd (Stmt::MemberExprClass)
         .setAlwaysAdd (Stmt::UnaryOperatorClass)
         .setAlwaysAdd (Stmt::ArraySubscriptExprClass)
         .setAlwaysAdd (Stmt::CallExprClass);
  auto cfg = CFG::buildCFG (fn, fn->getBody (), &context, options);
  if (!cfg)
    return;

  auto &diagnostics = context.getDiagnostics ();
  auto warning = diagnostics.getCustomDiagID (
    strict ? DiagnosticsEngine::Error : DiagnosticsEngine::Warning,
    "GC audit: %0 may be stale after a safepoint");
  llvm::DenseMap<const CFGBlock *, State> incoming;
  llvm::DenseSet<const Expr *> reported;
  llvm::SmallVector<const CFGBlock *> work {&cfg->getEntry ()};
  incoming.try_emplace (&cfg->getEntry ());
  while (!work.empty ())
    {
      auto block = work.pop_back_val ();
      State state = incoming.lookup (block);
      for (auto element : *block)
        {
          auto node = element.getAs<CFGStmt> ();
          if (!node)
            continue;
          auto stmt = node->getStmt ();
          const Expr *base = nullptr;
          if (auto decl = dyn_cast<DeclStmt> (stmt))
            {
              for (auto d : decl->decls ())
                if (auto var = dyn_cast<VarDecl> (d))
                  assign (state, var, var->getInit ());
            }
          else if (auto op = dyn_cast<BinaryOperator> (stmt); op && op->getOpcode () == BO_Assign)
            assign (state, local (op->getLHS ()), op->getRHS ());
          else if (auto call = dyn_cast<CallExpr> (stmt))
            {
              if (safepoint (callee (call)))
                for (auto &entry : state)
                  entry.second = stale;
            }
          else if (auto member = dyn_cast<MemberExpr> (stmt); member && member->isArrow ())
            base = member->getBase ();
          else if (auto unary = dyn_cast<UnaryOperator> (stmt); unary && unary->getOpcode () == UO_Deref)
            base = unary->getSubExpr ();
          else if (auto subscript = dyn_cast<ArraySubscriptExpr> (stmt))
            base = subscript->getBase ();

          if (base)
            if (auto var = local (base); var && (state.lookup (var) & stale)
                && reported.insert (base).second)
              diagnostics.Report (base->getExprLoc (), warning) << var;
        }

      for (const CFGBlock *next : block->succs ())
        if (next)
          {
            auto [it, changed] = incoming.try_emplace (next);
            for (auto [var, bits] : state)
              {
                auto &old = it->second[var];
                changed |= (old | bits) != old;
                old |= bits;
              }
            if (changed)
              work.push_back (next);
          }
    }
}

class Consumer : public ASTConsumer
{
  bool strict_;

public:
  explicit Consumer (bool strict) : strict_ (strict) {}

  void HandleTranslationUnit (ASTContext &context) override
  {
    auto &source = context.getSourceManager ();
    for (auto decl : context.getTranslationUnitDecl ()->decls ())
      {
        if (!source.isWrittenInMainFile (source.getExpansionLoc (decl->getLocation ())))
          continue;
        if (auto fn = dyn_cast<FunctionDecl> (decl); fn && fn->doesThisDeclarationHaveABody ())
          audit (fn, context, strict_);
        else if (auto impl = dyn_cast<ObjCImplDecl> (decl))
          for (auto method : impl->methods ())
            if (method->hasBody ())
              audit (method, context, strict_);
      }
  }
};

class Action : public PluginASTAction
{
  bool strict_ = false;

  bool ParseArgs (const CompilerInstance &, const std::vector<std::string> &args) override
  {
    strict_ = args.size () == 1 && args[0] == "strict";
    return args.empty () || strict_;
  }

  std::unique_ptr<ASTConsumer>
  CreateASTConsumer (CompilerInstance &, llvm::StringRef) override
  { return std::make_unique<Consumer> (strict_); }

  ActionType getActionType () override { return AddAfterMainAction; }
};

FrontendPluginRegistry::Add<Action> plugin ("emacs-gc", "audit GC pointer lifetimes");
}
