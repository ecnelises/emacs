// SPDX-License-Identifier: GPL-3.0-or-later
#undef NDEBUG
#include "treesit-worker.h"
#include <cstdlib>
#include <cassert>
#include <chrono>
#include <dlfcn.h>
#include <string>
#include <thread>

int
main (int argc, char **argv)
{
#ifdef EMACS_TREESIT_WORKER
  const char *path = argc == 2 ? argv[1] : std::getenv ("EMACS_TEST_JSON_GRAMMAR");
  if (!path)
    return 77;
  auto library = dlopen (path, RTLD_NOW | RTLD_LOCAL);
  assert (library);
  auto grammar = reinterpret_cast<const TSLanguage *(*) ()> (
    dlsym (library, "tree_sitter_json"));
  assert (grammar);
  std::string text = "xx[\"" + std::string (1 << 20, 'a') + "\"]xx";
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
      assert (timing.request.start == request.start);
      if (request.start)
        assert (request.start <= timing.start && timing.start <= timing.end);
      else
        assert (!timing.start && !timing.end);
    }
  dlclose (library);
#else
  return 77;
#endif
}
