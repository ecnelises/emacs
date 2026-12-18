// SPDX-License-Identifier: GPL-3.0-or-later
#include "treesit-worker.h"

#ifdef EMACS_TREESIT_WORKER
#include <algorithm>
#include <atomic>
#include <cerrno>
#include <unistd.h>
#include <memory>
#include <thread>
#include <pthread.h>
#include <signal.h>

struct treesit_job
{
  std::unique_ptr<emacs_rope, decltype (&emacs_rope_release)> root {nullptr, emacs_rope_release};
  std::unique_ptr<TSParser, decltype (&ts_parser_delete)> parser {ts_parser_new (), ts_parser_delete};
  using Tree = std::unique_ptr<TSTree, decltype (&ts_tree_delete)>;
  Tree previous {nullptr, ts_tree_delete}, result {nullptr, ts_tree_delete};
  treesit_timing timing {};
  intmax_t revision;
  size_t first, last;
  std::atomic<bool> cancelled {false};
  // Publish the result and take the listener in a single operation.
  static constexpr int unwatched = -1, finished = -2;
  std::atomic<int> notification {unwatched};
  // Destruction joins before releasing any data used by the callback.
  std::jthread worker;

  static const char *read (void *payload, uint32_t at, TSPoint, uint32_t *length)
  {
    auto &job = *static_cast<treesit_job *> (payload);
    *length = 0;
    if (at >= job.last - job.first || job.cancelled.load ())
      return nullptr;
    size_t available;
    auto data = emacs_rope_span (job.root.get (), job.first + at, &available);
    *length = std::min (available, job.last - job.first - at);
    return reinterpret_cast<const char *> (data);
  }

  void run ()
  {
    TSInput input {this, read, TSInputEncodingUTF8, nullptr};
    TSParseOptions options {this, [] (TSParseState *state) {
      return static_cast<treesit_job *> (state->payload)->cancelled.load ();
    }};
    if (timing.request.start)
      timing.start = jank_clock ();
    result.reset (ts_parser_parse_with_options (parser.get (), previous.get (), input, options));
    if (timing.request.start)
      timing.end = jank_clock ();
    previous.reset ();
    parser.reset ();
    root.reset ();
    int fd = notification.exchange (finished, std::memory_order_acq_rel);
    // A full pipe already has a wakeup pending.
    if (fd >= 0)
      while (::write (fd, "", 1) < 0 && errno == EINTR)
        continue;
  }
};

treesit_job *
treesit_launch (const TSParser *parser, const TSTree *tree, const emacs_rope *root,
                intmax_t revision, size_t first, size_t last, jank_request request)
try
  {
    if (!root || first > last || last > emacs_rope_end (root).byte || last > UINT32_MAX)
      return nullptr;
    auto job = std::make_unique<treesit_job> ();
    size_t allocated;
    job->root.reset (emacs_rope_storage_share (root, &allocated));
    uint32_t count;
    auto ranges = ts_parser_included_ranges (parser, &count);
    if (!job->root || !job->parser
        || !ts_parser_set_language (job->parser.get (), ts_parser_language (parser))
        || !ts_parser_set_included_ranges (job->parser.get (), ranges, count))
      return nullptr;
    if (tree)
      job->previous.reset (ts_tree_copy (tree));
    job->timing.request = request;
    job->revision = revision;
    job->first = first;
    job->last = last;
    // Inherit a blocked asynchronous signal mask.  Editor interrupts
    // and profiling ticks must not run Lisp handlers on this thread.
    sigset_t blocked, previous;
    sigfillset (&blocked);
    for (int signum : {SIGBUS, SIGFPE, SIGILL, SIGSEGV, SIGTRAP, SIGABRT})
      sigdelset (&blocked, signum);
    if (pthread_sigmask (SIG_BLOCK, &blocked, &previous))
      return nullptr;
    try
      {
        job->worker = std::jthread (&treesit_job::run, job.get ());
      }
    catch (...)
      {
        pthread_sigmask (SIG_SETMASK, &previous, nullptr);
        throw;
      }
    pthread_sigmask (SIG_SETMASK, &previous, nullptr);
    return job.release ();
  }
catch (...)
  {
    return nullptr;
  }

bool
treesit_matches (const treesit_job *job, intmax_t revision, size_t first, size_t last)
{
  return !job->cancelled.load () && job->revision == revision
    && job->first == first && job->last == last;
}

bool
treesit_watch (treesit_job *job, int fd)
{
  int expected = treesit_job::unwatched;
  return job && fd >= 0
    && (job->notification.compare_exchange_strong (expected, fd)
        || expected == fd);
}

bool
treesit_finished (const treesit_job *job)
{
  return job->notification.load (std::memory_order_acquire) == treesit_job::finished;
}

bool
treesit_ready (const treesit_job *job)
{
  return treesit_finished (job) && !job->cancelled.load () && job->result;
}

jank_request
treesit_cancel (treesit_job *job)
{
  if (job && !job->cancelled.exchange (true))
    return job->timing.request;
  return {};
}

TSTree *
treesit_take (treesit_job *job)
{
  return treesit_finished (job) && !job->cancelled.load () ? job->result.release () : nullptr;
}

treesit_timing
treesit_dispose (treesit_job *job)
{
  if (!job)
    return {};
  treesit_cancel (job);
  job->worker.join ();
  auto timing = job->timing;
  delete job;
  return timing;
}
#endif
