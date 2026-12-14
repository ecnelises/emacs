// SPDX-License-Identifier: GPL-3.0-or-later
struct buffer { int field; };
struct buffer *XBUFFER (long);
void maybe_gc (void);
void Ffuncall (void);

int
branch (long value, int condition)
{
  struct buffer *b = XBUFFER (value);
  if (condition)
    maybe_gc ();
  return b->field; // expected-warning {{GC audit: 'b' may be stale}} strict-error {{GC audit: 'b' may be stale}}
}

int
refresh (long value)
{
  struct buffer *b = XBUFFER (value);
  maybe_gc ();
  b = XBUFFER (value);
  return b->field;
}

int
alias (long value)
{
  struct buffer *b = XBUFFER (value);
  struct buffer *copy = b;
  Ffuncall ();
  b = XBUFFER (value);
  return b->field + (*copy).field; // expected-warning {{GC audit: 'copy' may be stale}} strict-error {{GC audit: 'copy' may be stale}}
}

void
loop (long value, int n)
{
  struct buffer *b = XBUFFER (value);
  while (n--)
    {
      b[0].field++; // expected-warning {{GC audit: 'b' may be stale}} strict-error {{GC audit: 'b' may be stale}}
      maybe_gc ();
    }
}


int
all_paths_refreshed (long value, int condition)
{
  struct buffer *b = XBUFFER (value);
  maybe_gc ();
  if (condition)
    b = XBUFFER (value);
  else
    return 0;
  return b->field;
}

int
one_path_stale (long value, int condition)
{
  struct buffer *b = XBUFFER (value);
  maybe_gc ();
  if (condition)
    b = XBUFFER (value);
  return b->field; // expected-warning {{GC audit: 'b' may be stale}} strict-error {{GC audit: 'b' may be stale}}
}
