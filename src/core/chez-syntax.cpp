// SPDX-License-Identifier: GPL-3.0-or-later
// Optional parser. No grammar handles, TSNodes or borrowed strings cross
// the FFI. The most recent tree in each language supports incremental edits.
#include <cstddef>
#include <cstdint>
#ifdef CHEZ_TREESITTER
#include <tree_sitter/api.h>
#include <cstring>
#include <dlfcn.h>
#include <map>
#include <string>
#include <vector>

namespace {
using namespace std::literals;
using Bytes = std::string_view;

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

struct Grammar
{
  void *library = nullptr;
  TSParser *parser = nullptr;
  TSTree *tree = nullptr;
  std::string previous;
  ~Grammar ()
  {
    if (tree) ts_tree_delete (tree);
    if (parser) ts_parser_delete (parser);
    if (library) dlclose (library);
  }

  bool open (const std::string &name, const char *dir)
  {
    if (parser) return true;
    if (!dir || *dir != '/' || name.empty () || name.size () > 40
        || name.find_first_not_of ("abcdefghijklmnopqrstuvwxyz_") != name.npos)
      return false;
    auto file = std::string (dir) + "/libtree-sitter-" + name;
#ifdef __APPLE__
    file += ".dylib";
#else
    file += ".so";
#endif
    if (!library)
      library = dlopen (file.c_str (), RTLD_LOCAL | RTLD_NOW);
    if (!library) return false;
    using Factory = const TSLanguage *(*) ();
    auto language = reinterpret_cast<Factory> (dlsym (library, ("tree_sitter_" + name).c_str ()));
    if (!language) return false;
    auto p = ts_parser_new ();
    if (!p || !ts_parser_set_language (p, language ()))
      {
        if (p) ts_parser_delete (p);
        return false;
      }
    parser = p;
    return true;
  }

  bool parse (Bytes text)
  {
    if (tree && previous == text) return true;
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
    previous = text;
    return tree;
  }
};

int
kind (TSNode node, const char *field)
{
  Bytes t = ts_node_type (node);
  if (ts_node_is_missing (node) || t == "ERROR") return 6;
  if (t.find ("comment") != t.npos) return 3;
  if (t == "string" || t == "string_literal" || t == "template_string"
      || t == "raw_string_literal" || t == "character_literal") return 2;
  if (t == "number" || t == "integer" || t == "float" || t == "number_literal"
      || t == "true" || t == "false" || t == "null" || t == "none") return 4;
  if (t == "identifier" || t == "type_identifier" || t == "property_identifier"
      || t == "field_identifier" || t == "variable_name")
    {
      if (field)
        {
          Bytes parent = ts_node_type (ts_node_parent (node));
          if (("name"sv == field && (parent.ends_with ("_definition") || parent.ends_with ("_declaration")
                                     || parent == "variable_declarator" || parent == "type_spec"))
              || ("declarator"sv == field && parent == "function_declarator"))
            return 5;
        }
      return 7;
    }
  return !ts_node_is_named (node) && !t.empty () && t.front () >= 'a' && t.front () <= 'z';
}
}
#endif

// Spans are (scalar start, scalar end, class), in source order.
extern "C" int
cf_parse_source (const char *dir, const char *language, const char *bytes,
                 std::size_t length, unsigned char *out, std::size_t capacity) noexcept
#ifdef CHEZ_TREESITTER
try
  {
    static std::map<std::string, Grammar> grammars;
    if (length > 512 * 1024) return -1;
    auto &grammar = grammars[language];
    if (!grammar.open (language, dir) || !grammar.parse ({bytes, length})) return -1;
    std::vector<uint32_t> offsets (length + 1);
    for (size_t i = 0; i < length; ++i)
      offsets[i + 1] = offsets[i] + ((bytes[i] & 0xc0) != 0x80);
    auto cursor = ts_tree_cursor_new (ts_tree_root_node (grammar.tree));
    int count = 0;
    for (;;)
      {
        TSNode node = ts_tree_cursor_current_node (&cursor);
        int k = kind (node, ts_tree_cursor_current_field_name (&cursor));
        if (k)
          {
            if (size_t (count) >= capacity)
              {
                count = -1;
                break;
              }
            uint32_t row[] = {offsets[ts_node_start_byte (node)],
                              offsets[ts_node_end_byte (node)], uint32_t (k)};
            std::memcpy (out + count++ * sizeof row, row, sizeof row);
          }
        if (!k && ts_tree_cursor_goto_first_child (&cursor)) continue;
        while (!ts_tree_cursor_goto_next_sibling (&cursor))
          if (!ts_tree_cursor_goto_parent (&cursor))
            {
              ts_tree_cursor_delete (&cursor);
              return count;
            }
      }
    ts_tree_cursor_delete (&cursor);
    return count;
  }
catch (...) { return -1; }
#else
{ return -1; }
#endif
