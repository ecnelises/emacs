// SPDX-License-Identifier: GPL-3.0-or-later
// Included by emacs-remote.cpp after the common frame and range handlers.
// One explicit request at a time. No view, lock or draft survives a reply.
constexpr size_t document_limit = 16 * 1024 * 1024;

bool
text_data (std::string_view text)
{
  return !text.contains ('\0')
    && emacs_utf8_valid (reinterpret_cast<const unsigned char *> (text.data ()),
                         text.size ());
}

std::string
fingerprint (std::string_view text)
{
  char digest[65];
  emacs_blake3_hex (reinterpret_cast<const unsigned char *> (text.data ()),
                    text.size (), digest);
  return digest;
}

bool
send_data (std::string_view text)
{
  return std::printf ("DATA %zu\n", text.size ()) >= 0
    && std::fwrite (text.data (), 1, text.size (), stdout) == text.size ();
}

// Stream adjacent W 8 ranges without one round trip per range. A partial
// response is unusable until the caller receives the final END 0.
Status
stream_document (int fd, off_t size, const RemoteWatch &watch)
{
  constexpr off_t width = EMACS_PAGE_RANGE_MAX * page_size;
  auto data = std::make_unique<unsigned char[]> (width + 4);
  off_t start = 0;
  do
    {
      off_t base = std::max<off_t> (0, start - 3);
      off_t end = std::min (start + width, size);
      size_t first, last;
      Status status = read_window (fd, data.get (), watch, base, size, start,
                                   end, first, last);
      if (status != ok)
        return status;
      auto bytes = data.get () + first;
      auto count = last - first;
      if (!text_data ({reinterpret_cast<const char *> (bytes), count}))
        return invalid_utf8;
      if (std::printf ("ER1 %lld %lld %lld %zu\n",
                       (long long) (start / page_size), (long long) size,
                       (long long) (base + first), count) < 0
          || std::fwrite (bytes, 1, count, stdout) != count)
        return io_error;
      start = end;
    }
  while (start < size);
  return watch.matches () ? ok : changed;
}

bool
read_exact (int fd, std::string &bytes)
{
  for (size_t i = 0; i != bytes.size (); )
    {
      ssize_t n = pread (fd, bytes.data () + i, bytes.size () - i, i);
      if (n < 0 && errno == EINTR)
        continue;
      if (n <= 0)
        return false;
      i += n;
    }
  return true;
}

// PATCH uses scalar offsets, like the existing E transaction. Compare
// the entire base, including unedited windows, even after reconnect.
Status
patch_document (int fd, const char *path, const struct stat &st,
                const RemoteWatch &watch, std::string_view body)
{
  if (body.size () < 134 || body[64] != ' ' || body[129] != ' ')
    return protocol;
  auto expected = body.substr (0, 64), proposed = body.substr (65, 64);
  body.remove_prefix (130);
  size_t first, last;
  if (!field (body, first, ' ') || !field (body, last, '\n')
      || first > last || !text_data (body))
    return invalid_edit;
  std::string bytes (st.st_size, 0);
  if (!read_exact (fd, bytes) || !watch.matches () || fingerprint (bytes) != expected)
    return changed;
  if (!text_data (bytes))
    return invalid_utf8;

  using namespace emacs::text;
  Buffer buffer (bytes, 0);
  auto base = buffer.snapshot ();
  if (last > base.text ().characters ())
    return invalid_edit;
  if (expected == proposed && first == last && body.empty ())
    return send_data (expected) ? ok : io_error;
  Transaction tx (base);
  tx.replace (first, last, body);
  if (buffer.commit (tx, document_limit) != Result::committed)
    return invalid_edit;
  auto next = buffer.snapshot ();
  char digest[65];
  next.text ().digest (digest);
  if (proposed != digest || !watch.matches ())
    return stale_edit;
  using emacs_stage::Save;
  size_t insert = next.text ().characters () - (base.text ().characters () - (last - first));
  auto patch = next.text ().slice (first, first + insert);
  switch (emacs_stage::replace_range (fd, path, st, watch,
                                     *base.text ().byte_offset (first),
                                     *base.text ().byte_offset (last), patch))
    {
    case Save::saved: return send_data (proposed) ? ok : io_error;
    case Save::conflict: return changed;
    case Save::refused: return save_refused;
    case Save::failed: return save_failed;
    }
  return io_error;
}

Status
document_request (const char *path, std::string_view body, bool save)
{
  int fd = open (path, O_RDONLY | O_NONBLOCK | O_NOCTTY | O_CLOEXEC | O_NOFOLLOW);
  if (fd < 0)
    return inaccessible;
  struct stat st;
  Status result;
  if (fstat (fd, &st) != 0 || !S_ISREG (st.st_mode) || st.st_size < 0)
    result = not_regular;
  else if (st.st_size > (off_t) document_limit)
    result = out_of_range;
  else
    {
      RemoteWatch watch (fd, path, st);
      result = save ? patch_document (fd, path, st, watch, body)
                    : stream_document (fd, st.st_size, watch);
    }
  close (fd);
  return result;
}

// LIST is shallow. FILES and FIND stay under the requested directory,
// skip hidden entries and symlinks, and bound work as well as results.
struct DirectoryQuery
{
  bool recursive;
  std::string_view needle;
  int entries = 0, rows = 0;
  size_t scanned = 0;
  bool partial = false;
  std::string result {};

  void match (int dir, const char *name, const std::string &relative, off_t size)
  {
    if (size < 0 || size > 2 * 1024 * 1024)
      {
        partial = true;
        return;
      }
    scanned += size;
    if (scanned > 64 * 1024 * 1024)
      return;
    int fd = openat (dir, name, O_RDONLY | O_NONBLOCK | O_NOCTTY | O_CLOEXEC | O_NOFOLLOW);
    struct stat st;
    if (fd < 0 || fstat (fd, &st) < 0 || !S_ISREG (st.st_mode) || st.st_size != size)
      {
        if (fd >= 0) close (fd);
        partial = true;
        return;
      }
    std::string data (size, 0);
    bool read = read_exact (fd, data);
    close (fd);
    if (!read || !text_data (data))
      {
        partial = true;
        return;
      }
    std::string stamp;
    size_t line = 1, previous = 0;
    for (size_t at = data.find (needle); at != data.npos;
         at = data.find (needle, at + needle.size ()))
      {
        if (rows >= 2000 || result.size () > 1024 * 1024)
          {
            partial = true;
            break;
          }
        if (stamp.empty ())
          stamp = fingerprint (data);
        line += std::count (data.begin () + previous, data.begin () + at, '\n');
        previous = at;
        result += relative + "\t" + std::to_string (line) + "\t"
          + std::to_string (at) + "\t" + stamp + "\n";
        ++rows;
      }
  }

  void walk (DIR *folder, const std::string &prefix, int depth)
  {
    int dir = dirfd (folder);
    for (;;)
      {
        if (entries >= 20000 || rows >= 2000 || result.size () > 1024 * 1024
            || scanned > 64 * 1024 * 1024)
          {
            partial = true;
            return;
          }
        errno = 0;
        auto entry = readdir (folder);
        if (!entry)
          {
            if (errno) partial = true;
            return;
          }
        ++entries;
        const char *name = entry->d_name;
        std::string_view leaf (name);
        if (leaf == "." || leaf == ".." || (recursive && leaf.starts_with ('.')))
          continue;
        struct stat st;
        if (!text_data (leaf)
            || std::any_of (leaf.begin (), leaf.end (), [] (unsigned char c) {
                 return c < 32 || c == 127;
               })
            || fstatat (dir, name, &st, AT_SYMLINK_NOFOLLOW) < 0)
          {
            partial = true;
            continue;
          }
        std::string relative = prefix + name;
        if (relative.size () > 4096)
          {
            partial = true;
            continue;
          }
        if (S_ISDIR (st.st_mode))
          {
            if (!recursive)
              {
                result += relative + "/\n";
                ++rows;
              }
            else
              {
                int fd = depth >= 24 ? -1 : openat (dir, name, O_RDONLY | O_DIRECTORY
                                                    | O_CLOEXEC | O_NOFOLLOW);
                DIR *sub = fd >= 0 ? fdopendir (fd) : nullptr;
                if (sub)
                  {
                    walk (sub, relative + "/", depth + 1);
                    closedir (sub);
                  }
                else
                  {
                    if (fd >= 0) close (fd);
                    partial = true;
                  }
              }
          }
        else if (S_ISREG (st.st_mode))
          {
            if (!needle.empty ())
              match (dir, name, relative, st.st_size);
            else
              {
                result += relative + "\n";
                ++rows;
              }
          }
      }
  }
};

Status
directory_request (const char *path, bool recursive, std::string_view query)
{
  int fd = open (path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW);
  if (fd < 0)
    return inaccessible;
  DIR *folder = fdopendir (fd);
  if (!folder)
    {
      close (fd);
      return inaccessible;
    }
  DirectoryQuery listing {recursive, query};
  listing.walk (folder, "", 0);
  closedir (folder);
  return send_data ((listing.partial ? "PARTIAL\n" : "OK\n") + listing.result)
    ? ok : io_error;
}

#include "remote-job.h"

Status
workspace (Requests &requests, bool jobs)
{
  if (std::puts (jobs ? "CAPS 3 jobs git locate" : "CAPS 3 page patch list files find locate") < 0
      || std::fflush (stdout))
    return io_error;
  for (;;)
    {
      char header[96], path[4097];
      if (requests.read_frame (header, sizeof header - 1, Requests::command) != ok)
        return protocol;
      if (!header[0])
        return ok;
      std::string_view input (header);
      if (!input.starts_with ("ER3 "))
        return protocol;
      input.remove_prefix (4);
      size_t split = input.find (' ');
      if (split == input.npos)
        return protocol;
      auto op = input.substr (0, split);
      input.remove_prefix (split + 1);
      size_t length, count;
      if (!field (input, length, ' ') || !length || length >= sizeof path
          || !field (input, count, '\n') || !input.empty ()
          || count > (jobs ? 8192 : document_limit + 256)
          || requests.read_frame (path, length, Requests::filename) != ok
          || path[0] != '/' || !text_data (path))
        return protocol;
      std::string body (count + 1, 0);
      if (requests.read_frame (body.data (), count, Requests::payload) != ok)
        return protocol;
      body.resize (count);
      Status result;
      // Trailing slashes cause open to follow a final symlink. Keep
      // document operations separate so GET/PATCH retain file semantics.
      if (jobs || op == "LOCATE" || op == "LIST" || op == "FILES" || op == "FIND")
        while (length > 1 && path[length - 1] == '/')
          path[--length] = 0;
      if (jobs)
        result = run_job (path, op, body);
      else if (op == "LOCATE" && count && count <= 4200)
        result = locate_source (path, body);
      else if (op == "PATCH" || (op == "GET" && !count))
        result = document_request (path, body, op == "PATCH");
      else if (((op == "LIST" || op == "FILES") && !count)
               || (op == "FIND" && count && count <= max_query && text_data (body)))
        {
          result = directory_request (path, op != "LIST", body);
        }
      else
        return protocol;
      if (std::printf ("END %d\n", int (result)) < 0 || std::fflush (stdout))
        return io_error;
    }
}
