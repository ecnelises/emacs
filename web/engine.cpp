// SPDX-License-Identifier: GPL-3.0-or-later
// The worker is the sole writer. DOM selection endpoints are UTF-16,
// transactions in Buffer are scalar offsets. Never split a surrogate.
#include "buffer.hpp"
#include <emscripten/emscripten.h>
#include <map>
#include <string>
#include <string_view>
#include "scheme.h"

using namespace emacs::text;
namespace {
std::map<unsigned, Buffer> documents;
std::string output;
unsigned next_id;
ptr dispatch;
ptr lookup (const char *name) { return Stop_level_value (Sstring_to_symbol (name)); }

bool replace (Buffer &doc, size_t left, size_t right, std::string_view text)
{
  auto base = doc.snapshot ();
  auto a = base.text ().character_at_utf16 (left), b = base.text ().character_at_utf16 (right);
  if (!a || !b || *a > *b) return false;
  Transaction tx (base);
  tx.replace (*a, *b, text);
  return doc.commit (tx) == Result::committed;
}
}

extern "C" {
EMSCRIPTEN_KEEPALIVE void rev_boot ()
{
  Sscheme_init (nullptr);
  Sregister_boot_file ("/petite.boot");
  Sregister_boot_file ("/scheme.boot");
  Sbuild_heap ("rev", nullptr);
  Scall1 (lookup ("load"), Sstring ("/web.scm"));
  dispatch = lookup ("rev-request");
  Slock_object (dispatch);
}

EMSCRIPTEN_KEEPALIVE unsigned rev_open (const char *text, size_t length)
{
  if (!emacs_utf8_valid (reinterpret_cast<const unsigned char *> (text), length)) return 0;
  documents.try_emplace (++next_id, std::string_view (text, length));
  return next_id;
}

EMSCRIPTEN_KEEPALIVE void rev_close (unsigned id) { documents.erase (id); }
EMSCRIPTEN_KEEPALIVE const char *rev_output () { return output.data (); }
EMSCRIPTEN_KEEPALIVE size_t rev_size () { return output.size (); }

EMSCRIPTEN_KEEPALIVE int rev_read (unsigned id)
{
  auto it = documents.find (id);
  if (it == documents.end ()) return 0;
  auto snap = it->second.snapshot ();
  output = snap.text ().read (0, snap.text ().characters ());
  return 1;
}

EMSCRIPTEN_KEEPALIVE int rev_edit (unsigned id, size_t a, size_t b, const char *text, size_t n)
{
  auto it = documents.find (id);
  return it != documents.end () && replace (it->second, a, b, std::string_view (text, n));
}

EMSCRIPTEN_KEEPALIVE int rev_history (unsigned id, int redo)
{
  auto it = documents.find (id);
  return it != documents.end () && (redo ? it->second.redo () : it->second.undo ());
}

// Cross the portable-bytecode boundary with a fixed entry point. No
// dynamic native symbol lookup or libffi is needed. A failing Scheme
// expression never publishes its pending insertions.
EMSCRIPTEN_KEEPALIVE int rev_eval (unsigned id, size_t left, size_t right, const char *request, size_t n)
{
  auto it = documents.find (id);
  if (it == documents.end ()) return 0;
  auto snap = it->second.snapshot ();
  auto a = snap.text ().character_at_utf16 (left), b = snap.text ().character_at_utf16 (right);
  if (!a || !b || *a > *b) return 0;
  auto region = snap.text ().read (*a, *b);
  ptr source = Sstring_utf8 (request, n);
  Slock_object (source);
  ptr reply = Scall2 (dispatch, source, Sstring_utf8 (region.data (), region.size ()));
  Sunlock_object (source);
  if (!Svectorp (reply) || Svector_length (reply) != 2) return 0;
  ptr msg = Svector_ref (reply, 0), edit = Svector_ref (reply, 1);
  if (!Sbytevectorp (msg)) return 0;
  output.assign (reinterpret_cast<const char *> (Sbytevector_data (msg)), Sbytevector_length (msg));
  if (edit == Sfalse) return 1;
  if (!Sbytevectorp (edit)) return 0;
  std::string_view value (reinterpret_cast<const char *> (Sbytevector_data (edit)), Sbytevector_length (edit));
  // A textarea normalizes line endings. Keep the worker in those same
  // coordinates even when an extension inserts a string containing CRLF.
  std::string normalized;
  if (value.find ('\r') != std::string_view::npos)
    {
      normalized.reserve (value.size ());
      for (size_t i = 0; i < value.size (); ++i)
        {
          if (value[i] != '\r') normalized.push_back (value[i]);
          else
            {
              normalized.push_back ('\n');
              if (i + 1 < value.size () && value[i + 1] == '\n') ++i;
            }
        }
      value = normalized;
    }
  return replace (it->second, left, right, value) ? 2 : 0;
}
}
