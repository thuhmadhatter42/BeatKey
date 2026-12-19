/*
 * worker.h: the live half's plumbing (plan A4).
 *   bk_analyzer   one per plug-in instance: the ring the audio thread fills, the LiveAnalyzer the
 *                 worker runs, and the snapshot the face reads.
 *   snapshot      a seqlock: the worker is the only writer, readers never lock (they retry while
 *                 a write is in progress, so the audio thread never reads it).
 *   key           the snapshot's key in one atomic, for the audio thread (never retries).
 * Threads: push, key = audio thread.  snapshot = any non-audio thread.  create / destroy / new_song =
 * any non-audio thread.  Nothing here logs or allocates on the audio thread.
 */
#ifndef BK_WORKER_H
#define BK_WORKER_H

#include <atomic>
#include <chrono>
#include <memory>
#include <mutex>
#include <string>
#include <vector>

#include "beatkey.h"
#include "live.h"
#include "ring.h"

struct bk_analyzer {
    bk_analyzer(double rate, const char *host, const char *format);

    // fixed at create
    const double rate;
    const size_t chunk;                    // LiveAnalyzer::chunk_samples(rate)
    const std::string host, format, id;    // for the log

    bk::Ring ring;                         // audio thread -> worker
    std::atomic<bool> new_song_request{false};
    std::atomic<int64_t> ruled_request{-1};
    std::atomic<double> gap_request{0.0};  // bk_analyzer_set_silence_gap; 0 = nothing asked
    uint64_t pushed = 0;

    std::mutex listener_mu;
    bk_snapshot_listener listener = nullptr;
    void *listener_ctx = nullptr;

    // the snapshot (seqlock: odd = being written)
    mutable std::atomic<uint64_t> seq{0};
    bk_snapshot snap{};
    // the audio thread's own copy of the snapshot's key (bk_analyzer_key): -2 until the first reading
    std::atomic<int> key{-2};

    // worker-only state
    bk::LiveAnalyzer live;
    std::vector<float> scratch;            // one chunk, popped whole from the ring
    uint32_t ruled = 0;
    bool failed = false;                   // an analysis error stopped this analyzer (logged once)
    uint64_t bad_chunks = 0, drops_logged = 0, bad_logged = 0;
    std::chrono::steady_clock::time_point last_drop_log{}, last_bad_log{};
};

namespace bk {

// Registers the analyzer and makes sure the worker runs.  Throws bk::Error when no thread can start.
void worker_add(const std::shared_ptr<bk_analyzer> &a);
// Unregisters it; joins the worker when it was the last one.  The analyzer is freed when the
// worker has let go of it (never while it is being served).
void worker_remove(bk_analyzer *a);
void worker_wake();
void worker_pushed(bk_analyzer &a, size_t n);

}  // namespace bk

#endif
