// SPDX-License-Identifier: GPL-3.0-or-later
#undef NDEBUG
#include "treesit-worker.h"
#include <algorithm>
#include <array>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <cassert>
#include <chrono>
#include <dlfcn.h>
#include <string>
#include <thread>
#include <unistd.h>
#include <fcntl.h>
#include <cerrno>

#ifdef EMACS_TREESIT_WORKER
static void
compare (TSTree *actual, TSTree *expected)
{
  assert (actual && expected && !ts_node_has_error (ts_tree_root_node (expected)));
  auto a = ts_tree_cursor_new (ts_tree_root_node (actual));
  auto b = ts_tree_cursor_new (ts_tree_root_node (expected));
  for (;;)
    {
      auto x = ts_tree_cursor_current_node (&a), y = ts_tree_cursor_current_node (&b);
      assert (ts_node_symbol (x) == ts_node_symbol (y)
              && ts_node_is_missing (x) == ts_node_is_missing (y)
              && ts_tree_cursor_current_field_id (&a) == ts_tree_cursor_current_field_id (&b)
              && ts_node_start_byte (x) == ts_node_start_byte (y)
              && ts_node_end_byte (x) == ts_node_end_byte (y));
      for (auto position : {ts_node_start_point, ts_node_end_point})
        {
          TSPoint p = position (x), q = position (y);
          assert (p.row == q.row && p.column == q.column);
        }
      if (ts_tree_cursor_goto_first_child (&a))
        {
          assert (ts_tree_cursor_goto_first_child (&b));
          continue;
        }
      assert (!ts_tree_cursor_goto_first_child (&b));
      while (!ts_tree_cursor_goto_next_sibling (&a))
        {
          assert (!ts_tree_cursor_goto_next_sibling (&b));
          if (!ts_tree_cursor_goto_parent (&a))
            {
              assert (!ts_tree_cursor_goto_parent (&b));
              ts_tree_cursor_delete (&a);
              ts_tree_cursor_delete (&b);
              return;
            }
          assert (ts_tree_cursor_goto_parent (&b));
        }
      assert (ts_tree_cursor_goto_next_sibling (&b));
    }
}

// Independent incremental parses share the old tree and Rope.  The main
// thread reparses from scratch while one worker is cancelled.
static void
exercise (const char *directory, const char *name, std::string text)
{
#ifdef __APPLE__
  const char *suffix = ".dylib";
#else
  const char *suffix = ".so";
#endif
  auto path = std::string (directory) + "/libtree-sitter-" + name + suffix;
  auto lib = dlopen (path.c_str (), RTLD_NOW | RTLD_LOCAL);
  if (!lib)
    std::fprintf (stderr, "%s\n", dlerror ());
  assert (lib);
  auto grammar = reinterpret_cast<const TSLanguage *(*) ()> (
    dlsym (lib, (std::string ("tree_sitter_") + name).c_str ()));
  auto parser = ts_parser_new ();
  assert (grammar && ts_parser_set_language (parser, grammar ()));
  auto tree = ts_parser_parse_string (parser, nullptr, text.data (), text.size ());
  assert (tree && !ts_node_has_error (ts_tree_root_node (tree)));
  for (unsigned i = 0; i < 12; ++i)
    {
      std::string old = i % 2 ? "中文🙂" : "alpha";
      std::string replacement = i % 2 ? "alpha" : "中文🙂";
      size_t pos = text.find (old);
      assert (pos != std::string::npos);
      auto point = [&] (size_t at) {
        return TSPoint {uint32_t (std::count (text.begin (), text.begin () + at, '\n')),
                        uint32_t (at - (text.rfind ('\n', at) + 1))};
      };
      TSInputEdit edit {uint32_t (pos), uint32_t (pos + old.size ()),
                        uint32_t (pos + replacement.size ()), point (pos),
                        point (pos + old.size ()), {}};
      text.replace (pos, old.size (), replacement);
      edit.new_end_point = point (edit.new_end_byte);
      ts_tree_edit (tree, &edit);
      size_t bytes;
      auto root = emacs_rope_from_utf8 (
        reinterpret_cast<const unsigned char *> (text.data ()), text.size (), &bytes);
      std::array<treesit_job *, 4> jobs;
      for (auto &job : jobs)
        {
          job = treesit_launch (parser, tree, root, i, 0, text.size (), {});
          assert (job);
        }
      emacs_rope_release (root);
      ts_tree_delete (tree);
      treesit_cancel (jobs[0]);
      tree = ts_parser_parse_string (parser, nullptr, text.data (), text.size ());
      for (size_t j = 0; j < jobs.size (); ++j)
        {
          auto job = jobs[j];
          auto deadline = std::chrono::steady_clock::now () + std::chrono::seconds (5);
          while (!treesit_finished (job))
            {
              assert (std::chrono::steady_clock::now () < deadline);
              std::this_thread::yield ();
            }
          auto result = treesit_take (job);
          if (j == 0)
            assert (!result);
          else
            {
              assert (treesit_matches (job, i, 0, text.size ()));
              compare (result, tree);
              ts_tree_delete (result);
            }
          treesit_dispose (job);
        }
    }
  ts_tree_delete (tree);
  ts_parser_delete (parser);
  dlclose (lib);
  std::printf ("%s passed\n", name);
}
#endif

int
main (int argc, char **argv)
{
#ifdef EMACS_TREESIT_WORKER
  if (argc == 2 && !std::strcmp (argv[1], "--languages"))
    {
      auto dir = std::getenv ("EMACS_TEST_GRAMMAR_DIR");
      if (!dir)
        return 77;
      std::string value = std::string (EMACS_ROPE_BLOCK_BYTES - 64, 'a')
        + "alpha" + std::string (128, 'b');
      exercise (dir, "json", "[true,\n\"" + value + "\",false]");
      exercise (dir, "python", "def f(x):\n    if x:\n        return f\"" + value + "{x}\"\n    return None\n");
      exercise (dir, "javascript", "function f(x) {\n return `" + value + "${x}`\n}\n");
      exercise (dir, "bash", "cat <<EOF\n" + value + " $HOME\nEOF\n");
      exercise (dir, "html", "<main>\n<script>" + value + "</script></main>");
      exercise (dir, "css", ".a { content: \"" + value + "\"; color: red; }");
      exercise (dir, "elixir", "defmodule M do\n  def f(x), do: \"" + value + "#{x}\"\nend\n");
      exercise (dir, "jsdoc", "/**\n * @param {string} x " + value + "\n */");
      return 0;
    }
  const char *path = argc == 2 ? argv[1] : std::getenv ("EMACS_TEST_JSON_GRAMMAR");
  if (!path)
    return 77;
  auto library = dlopen (path, RTLD_NOW | RTLD_LOCAL);
  assert (library);
  auto grammar = reinterpret_cast<const TSLanguage *(*) ()> (
    dlsym (library, "tree_sitter_json"));
  assert (grammar);
  std::string text = "xx[\"" + std::string (1 << 20, 'a') + "\"]xx";
  int wake[2];
  assert (pipe (wake) == 0);
  for (int fd : wake)
    assert (fcntl (fd, F_SETFL, O_NONBLOCK) == 0);
  for (int i = 0; i < 48; ++i)
    {
      size_t bytes;
      auto root = emacs_rope_from_utf8 (
        reinterpret_cast<const unsigned char *> (text.data ()), text.size (), &bytes);
      auto parser = ts_parser_new ();
      assert (root && ts_parser_set_language (parser, grammar ()));
      size_t end = text.size () - 2;
      auto request = i % 2 ? jank_request_start () : jank_request {};
      auto job = treesit_launch (parser, nullptr, root, i, 2, end, request);
      assert (job && treesit_matches (job, i, 2, end));
      bool watched = treesit_watch (job, wake[1]);
      if (!treesit_watch (job, wake[1]))
        assert (treesit_finished (job));
      assert (!treesit_matches (job, i + 1, 2, end));
      assert (!treesit_matches (job, i, 1, end));
      assert (!treesit_matches (job, i, 2, end - 1));
      emacs_rope_release (root);
      ts_parser_delete (parser);
      if (i % 3)
        {
          assert (treesit_cancel (job).start == request.start);
          assert (!treesit_cancel (job).start);
          assert (!treesit_matches (job, i, 2, end) && !treesit_take (job));
        }
      else
        {
          auto deadline = std::chrono::steady_clock::now () + std::chrono::seconds (5);
          while (!treesit_finished (job))
            {
              assert (std::chrono::steady_clock::now () < deadline);
              std::this_thread::yield ();
            }
          assert (treesit_ready (job));
          auto tree = treesit_take (job);
          assert (tree && !treesit_take (job));
          auto node = ts_tree_root_node (tree);
          assert (!ts_node_has_error (node) && ts_node_end_byte (node) == end - 2);
          ts_tree_delete (tree);
        }
      auto timing = treesit_dispose (job);
      char byte;
      if (watched)
        assert (read (wake[0], &byte, 1) == 1);
      assert (read (wake[0], &byte, 1) == -1 && errno == EAGAIN);
      assert (timing.request.start == request.start);
      if (request.start)
        assert (request.start <= timing.start && timing.start <= timing.end);
      else
        assert (!timing.start && !timing.end);
    }
  close (wake[0]);
  close (wake[1]);
  dlclose (library);
#else
  return 77;
#endif
}
