// SPDX-License-Identifier: GPL-3.0-or-later
// Optional parser. No grammar handles, TSNodes or borrowed strings cross
// the FFI. The most recent tree in each language supports incremental edits.
#include <cstddef>
#include <cstdint>
#ifdef CHEZ_TREESITTER
#include <tree_sitter/api.h>
#include <cstring>
#ifdef _WIN32
#include "chez-win.h"
#include <filesystem>
#else
#include <dlfcn.h>
#endif
#include <map>
#include <memory>
#include <new>
#include <string>
#include <string_view>
#include <vector>

namespace {
using namespace std::literals;
using Bytes = std::string_view;
constexpr size_t span_size = 3 * sizeof (uint32_t);

TSPoint
position (Bytes s, size_t n)
{
  TSPoint p {};
  for (size_t i = 0; i < n; ++i)
    if (s[i] == '\n')
      ++p.row, p.column = 0;
    else
      ++p.column;
  return p;
}

int
base_kind (Bytes t, bool anonymous)
{
  if (t == "ERROR") return 6;
  if (t.find ("comment") != t.npos) return 3;
  if (t == "preproc_directive" || (anonymous && t.size () > 1 && t.front () == '#'
                                   && t[1] >= 'a' && t[1] <= 'z')) return 1;
  if (t == "system_lib_string") return 2;
  if (t == "primitive_type" || t == "sized_type_specifier") return 1;
  if (t == "string" || t == "string_literal" || t == "template_string"
      || t == "raw_string_literal" || t == "character_literal" || t == "char_literal"
      || t == "line_str_text" || t == "multi_line_str_text") return 2;
  if (t == "number" || t == "integer" || t == "float" || t == "number_literal"
      || t == "integer_literal" || t == "real_literal" || t == "boolean_literal"
      || t == "hex_literal" || t == "oct_literal" || t == "bin_literal"
      || t == "true" || t == "false" || t == "null" || t == "none" || t == "nil") return 4;
  if (t == "identifier" || t == "type_identifier" || t == "property_identifier"
      || t == "field_identifier" || t == "variable_name" || t == "namespace_identifier"
      || t == "simple_identifier" || t == "constant" || t == "instance_variable"
      || t == "class_variable" || t == "global_variable")
    return 7;
  return anonymous && !t.empty () && t.front () >= 'a' && t.front () <= 'z';
}

struct Symbol
{
  Bytes name;
  int kind;
};

bool
definition (const TSTreeCursor &cursor, const std::vector<Bytes> &parents)
{
  auto field = ts_tree_cursor_current_field_name (&cursor);
  if (!field || parents.empty ()) return false;
  Bytes parent = parents.back ();
  if ("declarator"sv == field && parent == "function_declarator") return true;
  if ("name"sv == field && (parent.ends_with ("_definition") || parent.ends_with ("_declaration")
                            || parent == "variable_declarator" || parent == "type_spec"
                            || parent == "method" || parent == "singleton_method"
                            || parent == "class" || parent == "module"
                            || parent == "class_specifier" || parent == "struct_specifier"
                            || parent == "union_specifier" || parent == "enum_specifier"))
    return true;
  if (parents.size () < 2) return false;
  Bytes outer = parents[parents.size () - 2];
  return (outer == "property_declaration" || outer == "function_declarator")
         && (("bound_identifier"sv == field && parent == "pattern")
             || ("name"sv == field && parent == "qualified_identifier"));
}

struct Grammar
{
  std::vector<Symbol> symbols;
#ifdef _WIN32
  HMODULE library = nullptr;
#else
  void *library = nullptr;
#endif
  TSParser *parser = nullptr;
  TSTree *tree = nullptr;
  const std::string directory;
  std::string previous;
  // One packed result per live grammar, limited to the Scheme caller's
  // maximum (1.5 MiB). Never hold the caller's borrowed output pointer.
  std::unique_ptr<unsigned char[]> spans;
  size_t allocated = 0;
  int cached = -1;
  explicit Grammar (const char *dir) : directory (dir) {}
  Grammar (const Grammar &) = delete;
  Grammar &operator= (const Grammar &) = delete;
  ~Grammar ()
  {
    if (tree) ts_tree_delete (tree);
    if (parser) ts_parser_delete (parser);
#ifdef _WIN32
    if (library) FreeLibrary (library);
#else
    if (library) dlclose (library);
#endif
  }

  bool open (const std::string &name)
  {
    using Factory = const TSLanguage *(*) ();
    auto symbol = "tree_sitter_" + name;
#ifdef _WIN32
    std::filesystem::path root (rev::win::wide (directory));
    if (!root.is_absolute ()) return false;
    auto file = root / rev::win::wide ("libtree-sitter-" + name + ".dll");
    // A project directory on PATH must never supply a grammar dependency.
    library = LoadLibraryExW (file.c_str (), nullptr,
                              LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR | LOAD_LIBRARY_SEARCH_SYSTEM32);
    if (!library) return false;
    auto language = reinterpret_cast<Factory> (GetProcAddress (library, symbol.c_str ()));
#else
    if (directory.front () != '/') return false;
    auto file = directory + "/libtree-sitter-" + name;
#ifdef __APPLE__
    file += ".dylib";
#else
    file += ".so";
#endif
    library = dlopen (file.c_str (), RTLD_LOCAL | RTLD_NOW);
    if (!library) return false;
    auto language = reinterpret_cast<Factory> (dlsym (library, symbol.c_str ()));
#endif
    if (!language) return false;
    auto p = ts_parser_new ();
    if (!p || !ts_parser_set_language (p, language ()))
      {
        if (p) ts_parser_delete (p);
        return false;
      }
    parser = p;
    // Resolve the static part of a style once per grammar symbol. Aliases
    // have their own public symbol, just as they do in ts_node_type.
    auto lang = ts_parser_language (p);
    auto count = ts_language_symbol_count (lang);
    symbols.reserve (count);
    for (uint32_t i = 0; i < count; ++i)
      {
        auto key = TSSymbol (i);
        auto value = ts_language_symbol_name (lang, key);
        Bytes type = value ? value : "";
        bool anonymous = ts_language_symbol_type (lang, key) == TSSymbolTypeAnonymous;
        symbols.push_back ({type, base_kind (type, anonymous)});
      }
    return true;
  }

  bool parse (Bytes text)
  {
    if (tree && previous == text) return true;
    // Keep the tree and source in sync even on allocation failure.
    std::string source (text);
    cached = -1;
    if (tree)
      {
        size_t start = 0, a = previous.size (), b = text.size ();
        while (start < a && start < b && previous[start] == text[start]) ++start;
        while (start && start < b && (text[start] & 0xc0) == 0x80) --start;
        while (a > start && b > start && previous[a - 1] == text[b - 1]) --a, --b;
        while (b < text.size () && (text[b] & 0xc0) == 0x80) ++a, ++b;
        TSInputEdit edit {uint32_t (start), uint32_t (a), uint32_t (b),
                          position (text, start), position (previous, a), position (text, b)};
        ts_tree_edit (tree, &edit);
      }
    auto next = ts_parser_parse_string (parser, tree, text.data (), text.size ());
    if (tree) ts_tree_delete (tree);
    tree = next;
    previous.swap (source);
    return tree;
  }

  void remember (const unsigned char *data, int count)
  {
    if (count > 131072) return;
    if (size_t (count) > allocated)
      {
        auto buffer = new (std::nothrow) unsigned char[count * span_size];
        if (!buffer) return;
        spans.reset (buffer);
        allocated = count;
      }
    if (count) std::memcpy (spans.get (), data, count * span_size);
    cached = count;
  }
};

Grammar *
grammar_for (const char *dir, const char *language)
{
  if (!dir || !*dir || !language) return nullptr;
  Bytes name (language);
  if (name.empty () || name.size () > 40
      || name.find_first_not_of ("abcdefghijklmnopqrstuvwxyz_") != name.npos)
    return nullptr;
  // A live profile may change the trusted directory. Never reuse a
  // parser from a different one, even when the replacement fails to load.
  // Keep only successful loads and one tree per language per thread.
  static thread_local std::map<std::string, std::unique_ptr<Grammar>> grammars;
  auto it = grammars.find (language);
  if (it != grammars.end () && it->second->directory == dir)
    return it->second.get ();
  auto candidate = std::make_unique<Grammar> (dir);
  if (!candidate->open (language)) return nullptr;
  return (grammars[language] = std::move (candidate)).get ();
}

}
#endif

extern "C" int
cf_tree_sitter_enabled () noexcept
{
#ifdef CHEZ_TREESITTER
  return 1;
#else
  return 0;
#endif
}

// Spans are (scalar start, scalar end, class), in source order.
extern "C" int
cf_parse_source (const char *dir, const char *language, const char *bytes,
                 std::size_t length, unsigned char *out, std::size_t capacity) noexcept
#ifdef CHEZ_TREESITTER
try
  {
    if (length > 512 * 1024 || !bytes || (!out && capacity)) return -1;
    auto grammar = grammar_for (dir, language);
    if (!grammar || !grammar->parse ({bytes, length})) return -1;
    if (grammar->cached >= 0)
      {
        auto count = size_t (grammar->cached);
        if (count > capacity) return -1;
        if (count) std::memcpy (out, grammar->spans.get (), count * span_size);
        return grammar->cached;
      }
    // Emitted subtrees do not overlap. Convert their ordered boundaries
    // in one pass without allocating an offset table for every byte.
    uint32_t byte = 0, scalar = 0;
    auto offset = [&] (uint32_t end) {
      while (byte < end) scalar += (bytes[byte++] & 0xc0) != 0x80;
      return scalar;
    };
    // The cursor visits public parents in order. Remember them while
    // descending so each identifier does not need a fresh root search.
    std::vector<Bytes> parents;
    auto cursor = ts_tree_cursor_new (ts_tree_root_node (grammar->tree));
    std::unique_ptr<TSTreeCursor, decltype (&ts_tree_cursor_delete)> cleanup (
      &cursor, ts_tree_cursor_delete);
    int count = 0;
    for (;;)
      {
        TSNode node = ts_tree_cursor_current_node (&cursor);
        auto id = ts_node_symbol (node);
        int k = id >= grammar->symbols.size () || ts_node_is_missing (node)
                  ? 6 : grammar->symbols[id].kind;
        if (k == 7 && definition (cursor, parents)) k = 5;
        if (k)
          {
            auto a = ts_node_start_byte (node), b = ts_node_end_byte (node);
            if (size_t (count) >= capacity || a < byte || a > b || b > length) return -1;
            uint32_t row[] = {offset (a), offset (b), uint32_t (k)};
            std::memcpy (out + count++ * sizeof row, row, sizeof row);
          }
        else if (ts_tree_cursor_goto_first_child (&cursor))
          {
            parents.push_back (grammar->symbols[id].name);
            continue;
          }
        while (!ts_tree_cursor_goto_next_sibling (&cursor))
          {
            if (!ts_tree_cursor_goto_parent (&cursor))
              {
                grammar->remember (out, count);
                return count;
              }
            parents.pop_back ();
          }
      }
  }
catch (...) { return -1; }
#else
{ return -1; }
#endif
