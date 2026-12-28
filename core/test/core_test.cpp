/*
 * core_test.cpp: the core's own tests (plan steps 3 and 6), run by core/test.sh on both slices.
 *   ring       wrap-around, two-thread integrity, overflow counted, push under the tripwire
 *   log        the line format, the roll at the size limit, an unwritable folder
 *   bring-up   every refusal before and around bk_load_weights
 *   file       bk_analyze_buffer on a made-up clip, and its argument refusals
 *   live       the worker: the snapshot equals what LiveAnalyzer says for the same chunks, the
 *              audio-thread path under the tripwire, new song, overflow, garbage samples,
 *              create / destroy in any order
 *   exit       a process that exit()s with analyzers still open and the worker busy (an app quit
 *              while Listening, a host quitting with a plug-in open) ends cleanly, not in an abort
 * Usage: core_test <weights.bkw> <scratch folder> [ring|log|bringup|key|file|live|exit ...]   (default: all)
 * It writes only inside the scratch folder.  Exit 0 = every check passed.
 */
#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <condition_variable>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <mutex>
#include <random>
#include <sstream>
#include <string>
#include <sys/stat.h>
#include <mach/machine.h>
#include <spawn.h>
#include <sys/wait.h>
#include <thread>
#include <unistd.h>
#include <vector>

extern char **environ;

#include "../include/beatkey.h"
#include "../src/error.h"
#include "../src/key.h"
#include "../src/live.h"
#include "../src/log.h"
#include "../src/ring.h"
#include "../src/tempocnn.h"
#include "../src/votes.h"
#include "../src/worker.h"

extern "C" {
void tw_arm(void);
void tw_disarm(void);
long tw_mallocs(void);
long tw_locks(void);
}

namespace {

int g_failed = 0, g_checks = 0;

#define CHECK(cond, ...)                                             \
    do {                                                             \
        g_checks++;                                                  \
        if (!(cond)) {                                               \
            g_failed++;                                              \
            printf("  FAIL %s:%d: %s: ", __FILE__, __LINE__, #cond); \
            printf(__VA_ARGS__);                                     \
            printf("\n");                                            \
        }                                                            \
    } while (0)

std::string g_scratch, g_weights;

std::string read_all(const std::string &path) {
    std::ifstream f(path, std::ios::binary);
    std::stringstream ss;
    ss << f.rdbuf();
    return ss.str();
}

std::string log_text() { return read_all(bk::log_path()); }
size_t log_mark() { return log_text().size(); }
bool log_has_since(size_t mark, const char *needle) {
    const std::string t = log_text();
    return t.size() >= mark && t.find(needle, mark) != std::string::npos;
}

void write_bytes(const std::string &path, const std::string &bytes) {
    std::ofstream f(path, std::ios::binary);
    f.write(bytes.data(), (std::streamsize)bytes.size());
}

void sleep_ms(int ms) { std::this_thread::sleep_for(std::chrono::milliseconds(ms)); }

std::vector<float> clip(double rate, double secs, double bpm, const std::vector<double> &notes = {220.0, 261.6256, 329.6276}) {
    const size_t n = (size_t)(rate * secs);
    std::vector<float> x(n);
    const double beat = 60.0 / bpm;
    for (size_t i = 0; i < n; i++) {
        const double t = (double)i / rate;
        double v = 0;
        for (double f : notes) v += 0.12 * std::sin(2 * M_PI * f * t) + 0.04 * std::sin(2 * M_PI * 2 * f * t);
        const double since = std::fmod(t, beat);
        v += 0.5 * std::exp(-since * 60.0) * std::sin(2 * M_PI * 1800.0 * since);
        x[i] = (float)v;
    }
    return x;
}

std::vector<float> noise(double rate, double secs, unsigned seed) {
    std::mt19937 gen(seed);
    std::vector<float> x((size_t)(rate * secs));
    for (float &v : x) v = 0.2f * ((float)gen() / 4294967296.0f - 0.5f);
    return x;
}

// ------------------------------------------------------------------ ring
void test_ring() {
    printf("== ring\n");
    {
        bk::Ring r(1000);
        CHECK(r.capacity() == 1024, "capacity %zu", r.capacity());
        std::vector<float> in(700), out(700);
        size_t next = 0, want = 0;
        bool intact = true;
        for (int round = 0; round < 50; round++) {             // wraps the 1024 buffer many times
            for (size_t i = 0; i < in.size(); i++) in[i] = (float)(next++);
            CHECK(r.push(in.data(), in.size()) == in.size(), "round %d", round);
            CHECK(r.pop(out.data(), out.size()) == out.size(), "round %d", round);
            for (float v : out) intact = intact && v == (float)(want++);
        }
        CHECK(intact, "samples came out changed or out of order across the wrap");
        CHECK(r.dropped() == 0, "dropped %llu", (unsigned long long)r.dropped());
    }
    {
        bk::Ring r(1024);
        std::vector<float> in(3000, 1.0f), out(4096);
        CHECK(r.push(in.data(), in.size()) == 1024, "a full ring takes only what fits");
        CHECK(r.dropped() == 3000 - 1024, "dropped %llu", (unsigned long long)r.dropped());
        CHECK(r.push(in.data(), 10) == 0, "a full ring takes nothing more");
        CHECK(r.dropped() == 3000 - 1024 + 10, "dropped %llu", (unsigned long long)r.dropped());
        CHECK(r.pop(out.data(), out.size()) == 1024, "pop returns what is there");
        CHECK(r.pop(out.data(), out.size()) == 0, "an empty ring gives nothing");
    }
    {
        // two threads, one each side: every sample that was taken comes out once, in order
        bk::Ring r(4096);
        const size_t total = 4000000;
        std::atomic<bool> done{false};
        std::atomic<size_t> taken{0};
        std::thread producer([&] {
            float block[257];
            size_t sent = 0;
            while (sent < total) {
                const size_t n = total - sent < 257 ? total - sent : 257;
                for (size_t i = 0; i < n; i++) block[i] = (float)((sent + i) % 1000003);
                size_t off = 0;
                while (off < n) off += r.push(block + off, n - off);     // test only: retry, so nothing is lost
                sent += n;
            }
            taken = sent;
            done = true;
        });
        std::vector<float> out(1024);
        size_t got = 0;
        bool ordered = true;
        for (;;) {
            const size_t n = r.pop(out.data(), out.size());
            for (size_t i = 0; i < n; i++) ordered = ordered && out[i] == (float)((got + i) % 1000003);
            got += n;
            if (!n && done && r.available() == 0) break;
        }
        producer.join();
        CHECK(got == total, "got %zu of %zu", got, total);
        CHECK(ordered, "two-thread transfer changed or reordered samples");
    }
    {
        // the audio thread's call: no allocation, no lock
        bk::Ring r(1 << 16);
        std::vector<float> in(512, 0.25f);
        tw_arm();
        for (int i = 0; i < 400; i++) r.push(in.data(), in.size());      // fills, then overflows
        tw_disarm();
        CHECK(tw_mallocs() == 0, "push allocated %ld times", tw_mallocs());
        CHECK(tw_locks() == 0, "push locked %ld times", tw_locks());
        CHECK(r.dropped() > 0, "the overflow part of the path ran");
        // the tripwire itself works: an allocation on the armed thread is seen
        tw_arm();
        void *volatile p = malloc(64);             // volatile: the compiler may not drop the pair
        tw_disarm();
        free(p);
        CHECK(tw_mallocs() == 1, "tripwire counted %ld mallocs for one malloc", tw_mallocs());
    }
}

// ------------------------------------------------------------------ log
void test_log() {
    printf("== log\n");
    const std::string dir = g_scratch + "/log-test/nested/deeper";
    bk_log_set_dir(dir.c_str());
    char path[1100];
    CHECK(std::string(bk_log_path(path, sizeof path)) == dir + "/plugin.log", "path %s", path);
    bk_log("unit", "hello %d", 42);
    const std::string text = read_all(path);
    CHECK(text.find(" unit hello 42\n") != std::string::npos, "line missing: %s", text.c_str());
    // "<YYYY-MM-DD HH:MM:SS +zzzz> pid <n> <area> <message>"
    int y, mo, d, h, mi, s, off, pid;
    char area[32];
    CHECK(sscanf(text.c_str(), "%d-%d-%d %d:%d:%d %d pid %d %31s", &y, &mo, &d, &h, &mi, &s, &off, &pid, area) == 9,
          "line format: %s", text.c_str());
    CHECK(pid == (int)getpid() && std::string(area) == "unit", "pid %d area %s", pid, area);

    bk::log_set_roll_bytes(400);
    for (int i = 0; i < 20; i++) bk_log("unit", "filler line number %d to reach the roll size", i);
    struct stat st;
    CHECK(stat((dir + "/plugin.log.1").c_str(), &st) == 0, "no plugin.log.1 after the roll size was passed");
    CHECK(stat(path, &st) == 0 && st.st_size < 1200, "current log is %lld bytes after rolling", (long long)st.st_size);
    bk::log_set_roll_bytes(0);

    // a folder that cannot be made: nothing crashes, the line still goes to os_log
    const std::string blocker = g_scratch + "/log-test/blocker";
    write_bytes(blocker, "a file where a folder is wanted");
    bk_log_set_dir((blocker + "/sub").c_str());
    bk_log("unit", "this line has nowhere to go");
    CHECK(stat((blocker + "/sub/plugin.log").c_str(), &st) != 0, "a log appeared under a plain file");
    bk_log_set_dir((g_scratch + "/logs").c_str());

    // a sink (the Mac app's own log): lines go there, not to the file; NULL = the file again
    struct Got { std::string area, msg; int n = 0; } got;
    bk_log_set_sink([](const char *area_, const char *msg, void *ctx) {
        Got *g = (Got *)ctx;
        g->area = area_;
        g->msg = msg;
        g->n++;
    }, &got);
    const size_t before = log_mark();
    bk_log("unit", "to the sink %d", 7);
    bk_log_set_sink(nullptr, nullptr);
    CHECK(got.n == 1 && got.area == "unit" && got.msg == "to the sink 7", "sink got %d: %s %s", got.n, got.area.c_str(), got.msg.c_str());
    CHECK(log_mark() == before, "a line given to the sink was also written to the file");
    bk_log("unit", "back to the file");
    CHECK(log_has_since(before, "back to the file"), "the file did not come back after the sink was cleared");
}

// ------------------------------------------------------------------ key list
std::vector<std::string> names(const bk::KeyGuess k[3]) { return {k[0].name, k[1].name, k[2].name}; }

void test_key() {
    printf("== key list: the parallel key leaves slots 2-3 when the thirds say the mode\n");
    {
        bk::KeyScores sc{};
        for (int i = 0; i < 24; i++) sc[(size_t)i] = 0.5 - 0.01 * i;
        sc[9] = 0.9;
        const double heard[12] = {0};
        bk::KeyGuess g3[3];
        bk::KeyRank rk;
        bk::key_top3(sc, 9, heard, g3, &rk);
        double total = 0;
        for (int i = 0; i < 24; i++) total += rk.share[i];
        CHECK(rk.has && rk.order[0] == 9 && std::fabs(total - 100.0) < 1e-9, "ranking: first %d, shares add up to %.9f", rk.order[0], total);
        CHECK(std::fabs(rk.share[0] - g3[0].percent) <= 0.05 && std::fabs(rk.share[1] - g3[1].percent) <= 0.05, "ranking shares %.3f / %.3f against percents %.1f / %.1f",
              rk.share[0], rk.share[1], g3[0].percent, g3[1].percent);
        std::vector<int> seen(rk.order, rk.order + 24);
        std::sort(seen.begin(), seen.end());
        bool all = true;
        for (int i = 0; i < 24; i++) all = all && seen[(size_t)i] == i;
        CHECK(all, "the ranking is not a permutation of the 24 keys");
        bk_reading r{};
        r.has_ranking = 1;
        for (int i = 0; i < 24; i++) { r.rank[i] = (int8_t)rk.order[i]; r.share[i] = rk.share[i]; }
        snprintf(r.keys[0].name, sizeof r.keys[0].name, "%s", g3[0].name.c_str());
        r.keys[0].percent = g3[0].percent;
        CHECK(bk_reading_key(&r) == rk.order[0], "no key ruled out: %d", bk_reading_key(&r));
        r.ruled_out = 1u << rk.order[0];
        CHECK(bk_reading_key(&r) == rk.order[1], "top ruled out: %d, want %d", bk_reading_key(&r), rk.order[1]);
        r.ruled_out |= 1u << rk.order[1];
        CHECK(bk_reading_key(&r) == rk.order[2], "two ruled out: %d, want %d", bk_reading_key(&r), rk.order[2]);
        r.ruled_out = 0xFFFFFFu;
        CHECK(bk_reading_key(&r) == -1, "every key ruled out still named %d", bk_reading_key(&r));
        r.has_ranking = 0;
        CHECK(bk_reading_key(&r) == rk.order[0], "a reading with no ranking ignores ruled_out: %d", bk_reading_key(&r));
    }
    const double champ_whole[12] = {1.313, 0.696, 1.574, 0.783, 1.164, 0.728, 0.974, 2.323, 0.802, 1.029, 0.671, 1.909};
    const double champ_heard[12] = {0.565, 0.299, 0.677, 0.337, 0.501, 0.314, 0.419, 1.000, 0.345, 0.443, 0.289, 0.822};
    const bk::KeyScores whole = bk::key_scores_f64(champ_whole);
    const int g = bk::key_winner(whole);
    CHECK(bk::key_name(g) == "G" && whole[14] > 0.91 && whole[0] < 0.60,
          "Champ's chroma: %s, r(G) %.3f r(C) %.3f", bk::key_name(g).c_str(), whole[14], whole[0]);
    bk::KeyGuess k[3];
    bk::key_top3(whole, g, champ_heard, k);
    CHECK(names(k) == std::vector<std::string>({"G", "C", "Em"}), "Champ whole: %s / %s / %s", k[0].name.c_str(), k[1].name.c_str(), k[2].name.c_str());

    const double champ_window[12] = {1.3355, 0.65612, 1.5953, 0.78439, 1.1874, 0.74779, 0.87827, 2.3031, 0.78651, 1.075, 0.67319, 1.7861};
    const bk::KeyScores win = bk::key_scores_f64(champ_window);
    CHECK(win[15] > win[9], "Champ window: Gm %.3f should outrank Em %.3f before the rule", win[15], win[9]);
    bk::key_top3(win, bk::key_winner(win), champ_window, k);
    CHECK(names(k) == std::vector<std::string>({"G", "C", "Em"}), "Champ window: %s / %s / %s (Gm must leave: B %.2f vs Bb %.2f)",
          k[0].name.c_str(), k[1].name.c_str(), k[2].name.c_str(), champ_window[11], champ_window[10]);

    const double flat_thirds[12] = {1.3355, 0.65612, 1.5953, 0.78439, 1.1874, 0.74779, 0.87827, 2.3031, 0.78651, 1.075, 1.7861, 1.7861};
    bk::key_top3(win, bk::key_winner(win), flat_thirds, k);
    CHECK(names(k) == std::vector<std::string>({"G", "C", "Gm"}), "thirds equal: the parallel keeps its place, got %s / %s / %s",
          k[0].name.c_str(), k[1].name.c_str(), k[2].name.c_str());

    bk::KeyScores cm{};
    cm[1] = 0.80; cm[0] = 0.78; cm[15] = 0.60; cm[6] = 0.55;
    double minor_heard[12] = {1, 0.3, 0.5, 0.9, 0.3, 0.5, 0.3, 0.8, 0.5, 0.3, 0.5, 0.3};
    bk::key_top3(cm, 1, minor_heard, k);
    CHECK(names(k) == std::vector<std::string>({"Cm", "Gm", "Eb"}), "Cm with Eb heard: %s / %s / %s", k[0].name.c_str(), k[1].name.c_str(), k[2].name.c_str());
    const double no_third[12] = {0};
    bk::KeyGuess before[3];
    bk::key_top3(cm, 1, no_third, before);
    CHECK(names(before) == std::vector<std::string>({"Cm", "C", "Gm"}) && k[0].percent == before[0].percent && k[1].percent == before[2].percent,
          "a key's percentage must be its own share wherever it sits: Cm %.1f/%.1f, Gm %.1f/%.1f", k[0].percent, before[0].percent, k[1].percent, before[2].percent);

    printf("== key percentages: every key's share of one distribution over the 24 scores, no caps, no mode term\n");
    bk::key_top3(whole, g, champ_heard, k);
    double all = 0;
    bk::KeyScores mirrored = whole;
    for (int i = 0; i < 24; i++) mirrored[(size_t)i] = whole[(size_t)((i + 2) % 24)];
    bk::KeyGuess shifted[3];
    bk::key_top3(mirrored, (g + 22) % 24, champ_heard, shifted);
    for (int i = 0; i < 3; i++) all += k[i].percent;
    CHECK(k[0].percent > k[1].percent && k[1].percent >= k[2].percent && all <= 100.0, "Champ: %.1f / %.1f / %.1f", k[0].percent, k[1].percent, k[2].percent);
    CHECK(shifted[0].percent == k[0].percent, "the same scores one key over gave %.1f, not %.1f", shifted[0].percent, k[0].percent);
    bk::KeyScores flipped{};
    for (int i = 0; i < 24; i++) flipped[(size_t)(i ^ 1)] = whole[(size_t)i];
    bk::KeyGuess minor[3];
    const double none[12] = {0};
    bk::key_top3(flipped, g ^ 1, none, minor);
    bk::KeyGuess major[3];
    bk::key_top3(whole, g, none, major);
    CHECK(minor[0].percent == major[0].percent, "major %.1f and its minor mirror %.1f differ", major[0].percent, minor[0].percent);
}

// ------------------------------------------------------------------ bring-up
void test_bringup() {
    printf("== bring-up refusals\n");
    char err[256];
    CHECK(std::string(bk_version()).find('.') != std::string::npos, "version '%s'", bk_version());
    CHECK(bk_ready() == 0, "ready before any weights were loaded");
    CHECK(bk_key_index("C") == 0 && bk_key_index("Cm") == 1 && bk_key_index("F#") == 12 && bk_key_index("Ebm") == 7 &&
              bk_key_index("Bm") == 23, "bk_key_index on the core's own names");
    CHECK(bk_key_index("C#") == -1 && bk_key_index("Dbm") == -1 && bk_key_index("") == -1 && bk_key_index(nullptr) == -1 &&
              bk_key_index("Cmm") == -1, "bk_key_index accepted a name the core never reads out");
    {
        bool round = true;
        for (int i = 0; i < 24; i++) round = round && bk_key_name(i) && bk_key_index(bk_key_name(i)) == i;
        CHECK(round && bk_key_name(-1) == nullptr && bk_key_name(24) == nullptr && strcmp(bk_key_name(7), "Ebm") == 0,
              "bk_key_name does not invert bk_key_index");
    }
    {
        // the key a reading names: its top key, or -1 when it names none
        bk_reading r{};
        CHECK(bk_reading_key(nullptr) == -1 && bk_reading_key(&r) == -1, "an empty reading names a key");
        snprintf(r.keys[0].name, sizeof r.keys[0].name, "Ebm");
        CHECK(bk_reading_key(&r) == -1, "a 0 %% top key was taken");
        r.keys[0].percent = 61.0;
        CHECK(bk_reading_key(&r) == 7, "Ebm at 61 %% gave %d", bk_reading_key(&r));
        memcpy(r.keys[0].name, "Ebmm", 4);           // not NUL-terminated inside its 4 bytes
        CHECK(bk_reading_key(&r) == -1, "an unterminated name was read");
    }

    std::vector<float> x = clip(44100, 1.0, 120);
    bk_reading r;
    size_t mark = log_mark();
    CHECK(bk_analyze_buffer(x.data(), x.size(), 44100, &r, err, sizeof err) == BK_ERR_NO_WEIGHTS, "err: %s", err);
    CHECK(strstr(err, "incomplete") != nullptr, "sentence: %s", err);
    CHECK(log_has_since(mark, "REFUSED: The analyzer is incomplete"), "no log line for the refusal");
    bk_analyzer_config cfg = {48000, "test.host", "TEST"};
    CHECK(bk_analyzer_create(&cfg, err, sizeof err) == nullptr, "an analyzer was created without weights");
    CHECK(strstr(err, "incomplete") != nullptr, "sentence: %s", err);

    const std::string real = read_all(g_weights);
    CHECK(real.size() > 1000000, "the real weights file is %zu bytes", real.size());
    struct Bad {
        const char *name, *want;
        std::string bytes;
    };
    std::string wrong_shape = real;
    wrong_shape[4 + 4 + 2 + 9 + 4] ^= 0x01;       // first tensor's first dimension
    std::string nan_value = real;
    memset(&nan_value[nan_value.size() - 4], 0xff, 4);
    const Bad bad[] = {
        {"garbage", "BKW1", std::string(5000, 'x')},
        {"empty", "cut short", ""},
        {"truncated", "cut short", real.substr(0, real.size() / 2)},
        {"trailing", "after its last tensor", real + "zz"},
        {"wrong-shape", "", wrong_shape},
        {"not-a-number", "not a number", nan_value},
    };
    for (const Bad &b : bad) {
        const std::string p = g_scratch + "/bad-" + b.name + ".bkw";
        write_bytes(p, b.bytes);
        mark = log_mark();
        CHECK(bk_load_weights(p.c_str(), err, sizeof err) == BK_ERR_BAD_WEIGHTS, "%s was accepted", b.name);
        CHECK(strstr(err, b.want) != nullptr, "%s: sentence '%s' lacks '%s'", b.name, err, b.want);
        CHECK(log_has_since(mark, "REFUSED:"), "%s: no log line", b.name);
        CHECK(bk_ready() == 0, "%s: ready after a refused load", b.name);
    }
    CHECK(bk_load_weights((g_scratch + "/no-such-file.bkw").c_str(), err, sizeof err) == BK_ERR_BAD_WEIGHTS, "missing file accepted");
    CHECK(strstr(err, "cannot open") != nullptr, "sentence: %s", err);
    CHECK(bk_load_weights(nullptr, err, sizeof err) == BK_ERR_BAD_WEIGHTS, "NULL path accepted");
    CHECK(bk_load_weights("", nullptr, 0) == BK_ERR_BAD_WEIGHTS, "empty path accepted (and a NULL err must be fine)");

    mark = log_mark();
    CHECK(bk_load_weights(g_weights.c_str(), err, sizeof err) == BK_OK, "the real weights were refused: %s", err);
    CHECK(bk_ready() == 1, "not ready after a good load");
    CHECK(log_has_since(mark, "tempo weights loaded from"), "no log line for the load");
    CHECK(bk_load_weights(g_weights.c_str(), err, sizeof err) == BK_OK, "a second load is a no-op");
    CHECK(bk_load_weights((g_scratch + "/bad-garbage.bkw").c_str(), err, sizeof err) == BK_OK,
          "once loaded, a later load is a no-op whatever the path");
}

// ------------------------------------------------------------------ file
void test_file() {
    printf("== whole clip\n");
    char err[256];
    CHECK(bk_load_weights(g_weights.c_str(), err, sizeof err) == BK_OK, "%s", err);
    bk_reading r;
    std::vector<float> x = clip(48000, 30.0, 120);
    size_t mark = log_mark();
    CHECK(bk_analyze_buffer(x.data(), x.size(), 48000, &r, err, sizeof err) == BK_OK, "%s", err);
    printf("  made-up clip (A minor chord, 120 BPM clicks, 30 s at 48 kHz): %s %.1f%% / %s %.1f%% / %s %.1f%%, bpm %.1f (%.2f), tuning %s%.1f\n",
           r.keys[0].name, r.keys[0].percent, r.keys[1].name, r.keys[1].percent, r.keys[2].name, r.keys[2].percent,
           r.bpm, r.bpm_exact, r.has_tuning ? "" : "(none) ", r.tuning_cents);
    CHECK(std::string(r.keys[0].name) == "Am", "key %s", r.keys[0].name);
    {
        // a MIDI file (the full check against midi_analyze.py is tools/parity/midi_parity.py)
        const uint8_t notmidi[] = {'R', 'I', 'F', 'F', 0, 0, 0, 0, 0, 0, 0, 0, 0, 0};
        size_t mmark = log_mark();
        CHECK(bk_analyze_midi(notmidi, sizeof notmidi, &r, err, sizeof err) == BK_ERR_BAD_ARG, "not-MIDI accepted");
        CHECK(std::string(err).find("not a MIDI file") != std::string::npos, "err %s", err);
        CHECK(log_has_since(mmark, "REFUSED: the MIDI file could not be read"), "no log line for the refusal");
        // C E G C, a quarter each at 480 tpq, tempo 428000 us: 140.2 BPM (140.19), key C
        std::vector<uint8_t> trk = {0x00, 0xFF, 0x51, 0x03, 0x06, 0x87, 0xE0};
        for (int rep = 0; rep < 4; rep++)
            for (uint8_t p : {60, 64, 67, 72}) {
                const uint8_t on[] = {0x00, 0x90, p, 90, 0x83, 0x60, 0x80, p, 0};
                trk.insert(trk.end(), on, on + sizeof on);
            }
        const uint8_t eot[] = {0x00, 0xFF, 0x2F, 0x00};
        trk.insert(trk.end(), eot, eot + sizeof eot);
        std::vector<uint8_t> f = {'M', 'T', 'h', 'd', 0, 0, 0, 6, 0, 1, 0, 1, 0x01, 0xE0, 'M', 'T', 'r', 'k', 0, 0,
                                  (uint8_t)(trk.size() >> 8), (uint8_t)trk.size()};
        f.insert(f.end(), trk.begin(), trk.end());
        CHECK(bk_analyze_midi(f.data(), f.size(), &r, err, sizeof err) == BK_OK, "%s", err);
        CHECK(r.bpm == 140.2 && r.bpm_exact == 140.19 && std::string(r.keys[0].name) == "C" && !r.has_tuning,
              "MIDI: bpm %.2f (%.2f) key %s", r.bpm, r.bpm_exact, r.keys[0].name);
        CHECK(!log_has_since(mmark, "cut short"), "a whole MIDI file was logged as cut short");
        // core F10: a file cut short is read as far as it goes (midi_analyze.py does the same), with one log line
        size_t cmark = log_mark();
        std::vector<uint8_t> cut(f.begin(), f.end() - 30);           // the last notes and the end-of-track are gone
        CHECK(bk_analyze_midi(cut.data(), cut.size(), &r, err, sizeof err) == BK_OK, "a cut-short file was refused: %s", err);
        CHECK(std::string(r.keys[0].name) == "C", "the cut-short file's key %s", r.keys[0].name);
        const std::string after = log_text().substr(cmark);
        size_t lines = 0;
        for (size_t at = after.find("cut short"); at != std::string::npos; at = after.find("cut short", at + 1)) lines++;
        CHECK(lines == 1, "%zu 'cut short' lines for one file", lines);
        CHECK(log_has_since(cmark, " midi MIDI file cut short (track 1 of 1 has"), "the line does not say where it was cut");
        // fewer tracks than the header promises: also one line
        cmark = log_mark();
        std::vector<uint8_t> two = f;
        two[11] = 2;                                                  // the header says 2 tracks, the file has 1
        CHECK(bk_analyze_midi(two.data(), two.size(), &r, err, sizeof err) == BK_OK, "%s", err);
        CHECK(log_has_since(cmark, "MIDI file cut short (1 of the 2 tracks the header promises"), "no line for a missing track");
    }
    CHECK(bk_analyze_buffer(x.data(), x.size(), 48000, &r, err, sizeof err) == BK_OK, "%s", err);
    CHECK(std::fabs(r.bpm_exact - 120.0) < 0.05 || std::fabs(r.bpm_exact - 60.0) < 0.05 || std::fabs(r.bpm_exact - 240.0) < 0.05,
          "bpm %.1f exact %.2f", r.bpm, r.bpm_exact);
    CHECK(r.has_bpm == 1 && r.has_bpm_exact == 1, "a 30 s file carries a BPM");
    CHECK(std::fabs(r.secs - 30.0) < 1e-9, "secs %.3f", r.secs);
    CHECK(log_has_since(mark, " file clip of 30.0 s at 48000 Hz"), "no log line for the analysis");

    CHECK(bk_analyze_buffer(x.data(), 48000 * 3, 48000, &r, err, sizeof err) == BK_OK, "%s", err);
    CHECK(r.bpm == 0.0 && r.bpm_exact == 0.0, "3 s clip gave bpm %.1f", r.bpm);
    CHECK(r.has_bpm == 0 && r.has_bpm_exact == 0, "a 3 s clip says it has a BPM: has_bpm %d, has_bpm_exact %d", r.has_bpm,
          r.has_bpm_exact);
    // nothing at all, and silence: the "no key" answer, no crash
    CHECK(bk_analyze_buffer(x.data(), 0, 48000, &r, err, sizeof err) == BK_OK, "empty clip: %s", err);
    CHECK(std::string(r.keys[0].name) == "C" && r.keys[0].percent == 0.0 && r.has_tuning == 0, "empty clip key %s %.1f", r.keys[0].name, r.keys[0].percent);
    std::vector<float> zeros(48000 * 5, 0.0f);
    CHECK(bk_analyze_buffer(zeros.data(), zeros.size(), 48000, &r, err, sizeof err) == BK_OK, "silence: %s", err);
    CHECK(std::string(r.keys[0].name) == "C" && r.keys[0].percent == 0.0, "silence key %s %.1f", r.keys[0].name, r.keys[0].percent);
    for (unsigned seed = 0; seed < 4; seed++) {
        const std::vector<float> hiss = noise(48000, 20.0, seed);
        CHECK(bk_analyze_buffer(hiss.data(), hiss.size(), 48000, &r, err, sizeof err) == BK_OK, "noise: %s", err);
        CHECK(r.keys[0].percent == 0.0, "noise %u named %s at %.1f%%", seed, r.keys[0].name, r.keys[0].percent);
    }

    // refusals
    mark = log_mark();
    CHECK(bk_analyze_buffer(nullptr, 10, 48000, &r, err, sizeof err) == BK_ERR_BAD_ARG, "NULL audio accepted");
    CHECK(bk_analyze_buffer(x.data(), 10, 48000, nullptr, err, sizeof err) == BK_ERR_BAD_ARG, "NULL result accepted");
    CHECK(bk_analyze_buffer(x.data(), x.size(), 4000, &r, err, sizeof err) == BK_ERR_BAD_ARG, "4 kHz accepted");
    CHECK(bk_analyze_buffer(x.data(), x.size(), 1e9, &r, err, sizeof err) == BK_ERR_BAD_ARG, "1 GHz accepted");
    CHECK(bk_analyze_buffer(x.data(), x.size(), NAN, &r, err, sizeof err) == BK_ERR_BAD_ARG, "NaN rate accepted");
    std::vector<float> poisoned(x.begin(), x.begin() + 48000);
    poisoned[777] = NAN;
    CHECK(bk_analyze_buffer(poisoned.data(), poisoned.size(), 48000, &r, err, sizeof err) == BK_ERR_BAD_ARG, "NaN sample accepted");
    CHECK(strstr(err, "sample 777") != nullptr, "sentence: %s", err);
    poisoned[777] = 1e20f;
    CHECK(bk_analyze_buffer(poisoned.data(), poisoned.size(), 48000, &r, err, sizeof err) == BK_ERR_BAD_ARG, "1e20 sample accepted");
    CHECK(log_has_since(mark, "REFUSED: sample 777"), "no log line for the refused sample");
}

// ------------------------------------------------------------------ live
struct Waker {
    std::mutex mu;
    std::condition_variable cv;
    uint64_t n = 0;
};

void wake(void *ctx) {
    Waker *w = static_cast<Waker *>(ctx);
    {
        std::lock_guard<std::mutex> lock(w->mu);
        w->n++;
    }
    w->cv.notify_all();
}

uint64_t wakes(Waker &w) {
    std::lock_guard<std::mutex> lock(w.mu);
    return w.n;
}

const auto kStall = std::chrono::seconds(120);

template <class Done>
bool await(Waker &w, Done done) {
    for (;;) {
        const uint64_t seen = wakes(w);
        if (done()) return true;
        std::unique_lock<std::mutex> lock(w.mu);
        if (!w.cv.wait_for(lock, kStall, [&] { return w.n != seen; })) return false;
    }
}

bool await_seq(const bk_analyzer *a, Waker &w, uint64_t seq, bk_snapshot &s) {
    return await(w, [&] {
        bk_analyzer_snapshot(a, &s);
        return s.seq >= seq;
    });
}

bool push_chunk(bk_analyzer *a, Waker &w, const float *x, size_t n, bk_snapshot &s) {
    bk_analyzer_snapshot(a, &s);
    const uint64_t seq = s.seq;
    const size_t took = bk_analyzer_push(a, x, n);
    CHECK(took == n, "push_chunk: expected %zu frames taken, got %zu", n, took);
    const bool ok = await_seq(a, w, seq + 1, s);
    CHECK(ok, "push_chunk: expected a snapshot after seq %llu, the worker gave none for %lld s", (unsigned long long)seq, (long long)kStall.count());
    return ok;
}

void test_live() {
    printf("== live\n");
    char err[256];
    CHECK(bk_load_weights(g_weights.c_str(), err, sizeof err) == BK_OK, "%s", err);
    const double rate = 48000;
    const std::vector<float> x = clip(rate, 40.0, 120);
    const size_t chunk = bk::LiveAnalyzer::chunk_samples(rate);

    // what LiveAnalyzer itself says for the same half-second chunks
    std::vector<bk::LiveEvent> want;
    std::vector<size_t> readings_after;            // readings made once chunk i has gone in
    std::vector<bk::LiveReading> want_readings;
    {
        bk::LiveAnalyzer direct(rate);
        for (size_t at = 0; at + chunk <= x.size(); at += chunk) {
            want.clear();
            direct.push(x.data() + at, chunk, want);
            for (const bk::LiveEvent &e : want)
                if (e.type == bk::LiveEvent::Reading) want_readings.push_back(e.reading);
            readings_after.push_back(want_readings.size());
        }
    }
    CHECK(want_readings.size() >= 10, "the direct run made %zu readings", want_readings.size());
    std::vector<uint32_t> want_same;
    for (size_t i = 0; i < want_readings.size(); i++)
        want_same.push_back(i && want_readings[i].keys[0].name == want_readings[i - 1].keys[0].name ? want_same.back() + 1 : 1);

    {
        bk::Votes v(bk::kTempoClasses);
        for (int c : {60, 120, 60, 120, 90}) v.add(c);
        CHECK(v.winner() == 60 && v.size() == 5, "a tie goes to the class voted first: got %d", v.winner());
        CHECK(v.winner(120) == 120, "a tie keeps the current class: got %d", v.winner(120));
        CHECK(v.winner(90) == 60, "a current class that is not tied for the lead loses: got %d", v.winner(90));
        v.add(120);
        CHECK(v.winner() == 120 && v.winner(60) == 120, "the most-voted class wins: got %d", v.winner(60));
        v.clear();
        v.add(7);
        CHECK(v.winner() == 7 && v.size() == 1, "clear() forgets every vote: got %d", v.winner());
        bool threw = false;
        try {
            bk::Votes(24).add(24);
        } catch (const bk::Error &) {
            threw = true;
        }
        CHECK(threw, "a vote outside the classes was counted");
    }

    {
        const size_t step = bk::LiveAnalyzer::chunk_samples(44100);
        const std::vector<float> song = clip(44100, 24.0, 120);
        bk::LiveAnalyzer one(44100);
        std::vector<bk::LiveEvent> ev;
        int top = -1, after = 0, ruled_won = 0, not_first = 0;
        const size_t mark = log_mark();
        for (size_t at = 0; at + step <= song.size(); at += step) {
            ev.clear();
            one.push(song.data() + at, step, ev);
            for (const bk::LiveEvent &e : ev) {
                if (e.type != bk::LiveEvent::Reading) continue;
                const bk::LiveReading &r = e.reading;
                if (top < 0) {
                    top = bk_key_index(r.keys[0].name.c_str());
                    one.set_ruled_out(1u << top);
                    continue;
                }
                after++;
                ruled_won += bk_key_index(r.keys[0].name.c_str()) == top;
                not_first += r.rank.order[0] != bk_key_index(r.keys[0].name.c_str());
            }
        }
        CHECK(top >= 0 && after >= 5, "the clip made %d readings after the rule-out", after);
        CHECK(ruled_won == 0, "a ruled-out key won the vote in %d readings", ruled_won);
        CHECK(not_first == 0, "the key in use was not first in the ranking %d times", not_first);
        CHECK(log_has_since(mark, "live: key in use"), "no log line for the key in use");
        bk::KeyRank rank;
        bk::KeyGuess keys[3];
        one.set_ruled_out(0);
        CHECK(one.key_in_use(rank, keys) && rank.order[0] == top && bk_key_index(keys[0].name.c_str()) == top,
              "bringing the keys back left %s in use, want %s", keys[0].name.c_str(), bk_key_name(top));
        std::vector<bk::LiveEvent> flush;
        one.new_song("title", flush);
        CHECK(one.ruled_out() == 0, "a new song kept the keys ruled out");
    }

    {
        const size_t step = bk::LiveAnalyzer::chunk_samples(44100);
        std::vector<float> song = clip(44100, 14.0, 120);
        const std::vector<float> turn = clip(44100, 30.0, 120, {293.6648, 369.9944, 440.0});
        song.insert(song.end(), turn.begin(), turn.end());
        bk::LiveAnalyzer one(44100);
        std::vector<bk::LiveEvent> ev;
        int readings = 0, below = 0, changes = 0;
        std::string last;
        for (size_t at = 0; at + step <= song.size(); at += step) {
            ev.clear();
            one.push(song.data() + at, step, ev);
            for (const bk::LiveEvent &e : ev) {
                if (e.type != bk::LiveEvent::Reading) continue;
                const bk::KeyGuess *k = e.reading.keys;
                readings++;
                below += k[0].percent < std::max(k[1].percent, k[2].percent);
                changes += !last.empty() && last != k[0].name;
                last = k[0].name;
            }
        }
        CHECK(readings >= 15 && changes >= 1, "the clip made %d readings and %d key changes", readings, changes);
        CHECK(below == 0, "the key in use showed a lower percentage than a key under it in %d of %d readings", below, readings);
    }

    {
        const size_t step = bk::LiveAnalyzer::chunk_samples(44100);
        std::vector<float> song = clip(44100, 30.0, 120);
        const std::vector<float> slower = clip(44100, 60.0, 90);
        song.insert(song.end(), slower.begin(), slower.end());
        bk::LiveAnalyzer one(44100);
        std::vector<bk::LiveEvent> ev;
        std::vector<std::pair<double, double>> bpms;
        int splits = 0;
        for (size_t at = 0; at + step <= song.size(); at += step) {
            ev.clear();
            one.push(song.data() + at, step, ev);
            for (const bk::LiveEvent &e : ev) {
                if (e.type == bk::LiveEvent::Boundary || e.type == bk::LiveEvent::Reset) splits++;
                if (e.type == bk::LiveEvent::Reading && e.reading.has_bpm) bpms.push_back({e.reading.secs, e.reading.bpm});
            }
        }
        CHECK(splits == 0, "one song with a tempo change was split %d times", splits);
        auto at = [&](double secs) {
            for (const auto &b : bpms) if (b.first >= secs) return b.second;
            return -1.0;
        };
        CHECK(at(44.0) == 120.0, "10 s into a slower stretch the BPM is %.1f; the last 30 s still vote 120", at(44.0));
        CHECK(at(70.0) == 90.0, "40 s into the slower stretch the BPM is %.1f, want 90 (the vote follows the last 30 s)", at(70.0));
        double changes = 0;
        for (size_t i = 1; i < bpms.size(); i++) changes += bpms[i].second != bpms[i - 1].second;
        CHECK(changes == 1, "the BPM changed %.0f times, want once (120 -> 90)", changes);
    }

    {
        // the silence gap changed during a silence: every Silence still has its Sound, and back
        auto count = [](const std::vector<bk::LiveEvent> &ev, bk::LiveEvent::Type t) {
            return (int)std::count_if(ev.begin(), ev.end(), [t](const bk::LiveEvent &e) { return e.type == t; });
        };
        const std::vector<float> music = clip(rate, 2.0, 120);
        const std::vector<float> quiet(chunk, 0.0f);
        auto feed = [&](bk::LiveAnalyzer &L, const std::vector<float> &v, std::vector<bk::LiveEvent> &ev) {
            for (size_t at = 0; at + chunk <= v.size(); at += chunk) L.push(v.data() + at, chunk, ev);
        };
        std::vector<bk::LiveEvent> ev;
        bk::LiveAnalyzer up(rate, 3.0);              // raised mid-silence: 3 s -> 10 s at 3.5 s
        feed(up, music, ev);
        for (int i = 0; i < 7; i++) up.push(quiet.data(), chunk, ev);
        CHECK(count(ev, bk::LiveEvent::Silence) == 1, "3.5 s of silence at a 3 s gap: %d Silence events", count(ev, bk::LiveEvent::Silence));
        up.set_gap(10.0);
        up.push(quiet.data(), chunk, ev);
        feed(up, music, ev);
        CHECK(count(ev, bk::LiveEvent::Sound) == 1, "sound after a silence that was announced: %d Sound events", count(ev, bk::LiveEvent::Sound));

        ev.clear();
        bk::LiveAnalyzer down(rate, 10.0);           // lowered mid-silence: 10 s -> 3 s at 4 s
        feed(down, music, ev);
        for (int i = 0; i < 8; i++) down.push(quiet.data(), chunk, ev);
        CHECK(count(ev, bk::LiveEvent::Silence) == 0, "4 s of silence at a 10 s gap was announced");
        down.set_gap(3.0);
        down.push(quiet.data(), chunk, ev);
        CHECK(count(ev, bk::LiveEvent::Silence) == 1, "4.5 s of silence after the gap fell to 3 s: %d Silence events", count(ev, bk::LiveEvent::Silence));
        feed(down, music, ev);
        CHECK(count(ev, bk::LiveEvent::Sound) == 1, "sound after it: %d Sound events", count(ev, bk::LiveEvent::Sound));
    }

    bk_analyzer_config cfg = {rate, "test.host", "TEST"};
    size_t mark = log_mark();
    bk_analyzer *a = bk_analyzer_create(&cfg, err, sizeof err);
    CHECK(a != nullptr, "create: %s", err);
    if (!a) return;
    CHECK(log_has_since(mark, "instance created: host test.host, format TEST, version"), "no log line for the instance");
    Waker waker;
    bk_analyzer_set_listener(a, wake, &waker);
    bk_snapshot s;
    bk_analyzer_snapshot(a, &s);
    CHECK(s.has_reading == 0 && s.readings == 0 && s.error == 0, "a fresh analyzer already has a reading");
    CHECK(bk_analyzer_key(a) == -2, "a fresh analyzer's key is %d, want -2 (no reading)", bk_analyzer_key(a));

    // the audio thread: stereo blocks of 512, armed under the tripwire.  Half a second goes in, then
    // the test waits for the worker's next snapshot (one per chunk it has finished), so the run
    // does not depend on how fast this Mac is and nothing may be dropped.
    std::vector<float> left(x), right(x);
    const float *chans[2] = {left.data(), right.data()};
    long mallocs = 0, locks = 0;
    bool kept_up = true;
    for (size_t i = 0; i < readings_after.size(); i++) {
        const size_t pushed = i * chunk;
        bk_analyzer_snapshot(a, &s);
        const uint64_t seq = s.seq;
        tw_arm();
        for (size_t off = 0; off < chunk; off += 512) {
            const float *p[2] = {chans[0] + pushed + off, chans[1] + pushed + off};
            bk_analyzer_push_channels(a, p, 2, std::min<size_t>(512, chunk - off));
        }
        tw_disarm();
        mallocs += tw_mallocs();
        locks += tw_locks();
        const bool got = await_seq(a, waker, seq + 1, s);
        CHECK(got, "chunk %zu: expected a snapshot after seq %llu, the worker gave none for %lld s", i, (unsigned long long)seq, (long long)kStall.count());
        CHECK(!got || s.readings == readings_after[i], "chunk %zu: expected %zu readings, got %llu", i, readings_after[i], (unsigned long long)s.readings);
        const uint32_t same = readings_after[i] ? want_same[readings_after[i] - 1] : 0;
        CHECK(!got || s.reading.same_key == same, "chunk %zu: the key was first %u readings in a row, want %u", i, s.reading.same_key, same);
        kept_up = kept_up && got && s.readings == readings_after[i];
        if (!got) break;
    }
    CHECK(mallocs == 0, "the audio-thread path allocated %ld times", mallocs);
    CHECK(locks == 0, "the audio-thread path locked %ld times", locks);
    CHECK(kept_up, "the worker did not make the readings the chunks call for");
    bk_analyzer_snapshot(a, &s);
    {
        // the audio thread's key: one lock-free load, the newest reading's top key
        tw_arm();
        const int k = bk_analyzer_key(a);
        tw_disarm();
        CHECK(tw_mallocs() == 0 && tw_locks() == 0, "bk_analyzer_key allocated %ld / locked %ld times", tw_mallocs(), tw_locks());
        CHECK(k == bk_key_index(s.reading.keys[0].name) && k >= 0, "bk_analyzer_key %d, snapshot's key %s", k, s.reading.keys[0].name);
        CHECK(k == bk_reading_key(&s.reading), "bk_analyzer_key %d, bk_reading_key %d", k, bk_reading_key(&s.reading));
    }
    CHECK(s.readings == want_readings.size(), "worker readings %llu, direct %zu", (unsigned long long)s.readings, want_readings.size());
    CHECK(s.dropped_frames == 0, "dropped %llu frames", (unsigned long long)s.dropped_frames);
    const bk::LiveReading &last = want_readings.back();
    CHECK(s.has_reading == 1, "no reading in the snapshot");
    for (int i = 0; i < 3; i++)
        CHECK(last.keys[i].name == s.reading.keys[i].name && last.keys[i].percent == s.reading.keys[i].percent,
              "key %d: worker %s %.0f, direct %s %.0f", i, s.reading.keys[i].name, s.reading.keys[i].percent,
              last.keys[i].name.c_str(), last.keys[i].percent);
    CHECK(s.reading.has_bpm == (int)last.has_bpm && s.reading.bpm == last.bpm && s.reading.bpm_exact == last.bpm_exact,
          "bpm: worker %.1f (%.2f), direct %.1f (%.2f)", s.reading.bpm, s.reading.bpm_exact, last.bpm, last.bpm_exact);
    CHECK(s.reading.secs == last.secs, "secs: worker %.1f direct %.1f", s.reading.secs, last.secs);
    CHECK(s.reading.has_tuning == (int)last.has_tuning && s.reading.tuning_cents == last.tuning_cents, "tuning differs");
    bool chroma_same = true;
    for (int i = 0; i < 12; i++) chroma_same = chroma_same && s.reading.chroma[i] == last.chroma[i];
    CHECK(chroma_same, "chroma differs between the worker and the direct run");
    CHECK(s.silent == 0 && s.song == 0 && s.reading_song == 0 && s.error == 0, "silent %d song %llu error %d", s.silent, (unsigned long long)s.song, s.error);
    CHECK(s.level_db > -30 && s.level_db < 0, "level %.1f dB", s.level_db);
    CHECK(s.last_reading_ms > 0, "no reading time recorded");
    printf("  worker: %llu readings, newest %s %.0f%% bpm %.1f (%.2f), %.1f ms for the newest reading\n",
           (unsigned long long)s.readings, s.reading.keys[0].name, s.reading.keys[0].percent, s.reading.bpm, s.reading.bpm_exact, s.last_reading_ms);
    CHECK(log_has_since(mark, "reading: "), "no log line for a reading");

    {
        CHECK(s.reading.has_ranking == 1, "a live reading with no ranking");
        double sum = 0;
        for (int i = 0; i < 24; i++) sum += s.reading.share[i];
        CHECK(std::fabs(sum - 100.0) < 1e-6, "the 24 shares add up to %.9f", sum);
        bool names_match = true;
        for (int i = 0; i < 3; i++)
            names_match = names_match && bk_key_index(s.reading.keys[i].name) == s.reading.rank[i] &&
                          std::fabs(s.reading.share[i] - s.reading.keys[i].percent) <= 0.5;
        CHECK(names_match, "keys[] is not the first three of rank[] with their shares");
        const int top = bk_reading_key(&s.reading), next = s.reading.rank[1];
        CHECK(top == s.reading.rank[0] && s.reading.ruled_out == 0, "top %d, rank[0] %d, ruled_out %u", top, s.reading.rank[0], s.reading.ruled_out);
        CHECK(bk_analyzer_set_ruled_out(a, 1u << 24) == BK_ERR_BAD_ARG, "a bit above 23 was taken");
        CHECK(bk_analyzer_set_ruled_out(a, 0x3FFFFFu) == BK_ERR_BAD_ARG, "a mask leaving 2 keys was taken");
        CHECK(bk_ruled_out_valid(0x1FFFFFu) == 1 && bk_ruled_out_valid(0x3FFFFFu) == 0, "bk_ruled_out_valid");
        mark = log_mark();
        const uint32_t mask = 1u << top;
        CHECK(bk_analyzer_set_ruled_out(a, mask) == BK_OK, "set_ruled_out refused a good mask");
        for (int waited = 0; waited < 2000; waited += 10) {
            bk_analyzer_snapshot(a, &s);
            if (s.reading.ruled_out == mask) break;
            sleep_ms(10);
        }
        CHECK(s.reading.ruled_out == mask, "the snapshot's ruled_out is %08x, want %08x", s.reading.ruled_out, mask);
        CHECK(bk_reading_key(&s.reading) == next, "the reading names %d, want the next best %d", bk_reading_key(&s.reading), next);
        CHECK(bk_analyzer_key(a) == next, "the audio thread's key is %d, want %d", bk_analyzer_key(a), next);
        CHECK(s.reading.same_key == 1, "the next key took over the ruled-out key's %u readings", s.reading.same_key);
        CHECK(bk_key_index(s.reading.keys[0].name) == next && s.reading.rank[0] == next,
              "the key in use %s is not first in the reading", s.reading.keys[0].name);
        CHECK(log_has_since(mark, "ruleout: 1 key(s) ruled out"), "no log line for the rule-out");
    }

    const uint64_t seq_before = s.seq;
    mark = log_mark();
    bk_analyzer_new_song(a);
    bk_snapshot at_once;
    bk_analyzer_snapshot(a, &at_once);
    const int key_at_once = bk_analyzer_key(a);
    CHECK(at_once.has_reading == 0 && key_at_once == -2, "right after new song the old song is still there: has_reading %d, key %d",
          at_once.has_reading, key_at_once);
    CHECK(await_seq(a, waker, seq_before + 1, s), "new_song: expected a snapshot after seq %llu, the worker gave none for %lld s", (unsigned long long)seq_before, (long long)kStall.count());
    CHECK(s.song == 1 && s.reading_song == 0 && s.seq > seq_before, "song %llu reading_song %llu", (unsigned long long)s.song, (unsigned long long)s.reading_song);
    CHECK(log_has_since(mark, "new song: announced"), "no log line for the new song");
    CHECK(s.reading.ruled_out == 0, "a new song kept the keys ruled out (%08x)", s.reading.ruled_out);
    CHECK(s.has_reading == 0 && bk_analyzer_key(a) == -2, "a new song kept the old reading: has_reading %d, key %d", s.has_reading,
          bk_analyzer_key(a));
    CHECK(log_has_since(mark, "ruleout: cleared 1 key(s)"), "no log line for the rule-out clearing");
    CHECK(s.song_why == BK_SONG_ANNOUNCED, "song_why %d after bk_analyzer_new_song", s.song_why);

    // silence: 3 s of it flips `silent`
    std::vector<float> zeros((size_t)rate * 4, 0.0f);
    mark = log_mark();
    for (size_t off = 0; off < zeros.size(); off += chunk) push_chunk(a, waker, zeros.data() + off, chunk, s);
    CHECK(s.silent == 1, "4 s of zeros did not read as silence");
    CHECK(s.silence_db <= -50.0, "silence_db %.1f", s.silence_db);
    CHECK(log_has_since(mark, "silence: 3 s under -50 dB"), "no log line for the silence");

    for (int song = 0; song < 2; song++) {
        const uint64_t seq_song = s.seq;
        bk_analyzer_new_song(a);
        CHECK(await_seq(a, waker, seq_song + 1, s), "new song %d gave no snapshot", song);
        int key = -1, heard = 0;
        uint32_t same = 0;
        for (size_t off = 0; off + chunk <= x.size() && heard < 3; off += chunk) {
            const uint64_t before = s.readings;
            if (!push_chunk(a, waker, x.data() + off, chunk, s)) break;
            if (s.readings == before) continue;
            heard++;
            same = bk_reading_key(&s.reading) == key ? same + 1 : 1;
            key = bk_reading_key(&s.reading);
            CHECK(s.reading.same_key == same, "new song %d, reading %d: the key was first %u readings in a row, want %u", song, heard, s.reading.same_key, same);
        }
        CHECK(heard == 3, "new song %d gave %d readings", song, heard);
    }

    // garbage from the host: refused, said, heard as silence; the analyzer keeps going
    std::vector<float> garbage(chunk, NAN);
    mark = log_mark();
    push_chunk(a, waker, garbage.data(), garbage.size(), s);
    CHECK(log_has_since(mark, "REFUSED: the host sent samples that are not audio"), "no log line for the garbage chunk");
    CHECK(s.error == 0, "a garbage chunk stopped the analyzer");
    CHECK(s.refused_chunks == 1, "refused chunks %llu, want 1", (unsigned long long)s.refused_chunks);

    // overflow: more than the ring holds in one go is dropped, counted, and said
    mark = log_mark();
    size_t took = 0;
    for (int i = 0; i < 6; i++) took += bk_analyzer_push(a, x.data(), (size_t)rate * 4);
    CHECK(took < (size_t)rate * 24, "24 s pushed at once all fitted in the ring (it holds about 11 s)");
    CHECK(await(waker, [&] { return log_has_since(mark, "ring full"); }), "overflow: expected a 'ring full' line, the worker gave no snapshot for %lld s", (long long)kStall.count());
    bk_analyzer_snapshot(a, &s);
    CHECK(s.dropped_frames == (size_t)rate * 24 - took, "dropped %llu, expected %zu", (unsigned long long)s.dropped_frames, (size_t)rate * 24 - took);
    CHECK(log_has_since(mark, "ring full"), "no log line for the dropped audio");

    mark = log_mark();
    bk_analyzer_destroy(a);
    CHECK(log_has_since(mark, "instance destroyed"), "no log line for the destroy");

    {
        // the app's Listen setting: another length of silence means a new song (bpm.py --gap)
        a = bk_analyzer_create(&cfg, err, sizeof err);
        CHECK(a != nullptr, "create: %s", err);
        if (!a) return;
        bk_analyzer_set_listener(a, wake, &waker);
        mark = log_mark();
        CHECK(bk_analyzer_set_silence_gap(a, 0.5) == BK_ERR_BAD_ARG, "a 0.5 s gap was taken");
        CHECK(bk_analyzer_set_silence_gap(a, NAN) == BK_ERR_BAD_ARG, "a NaN gap was taken");
        CHECK(bk_analyzer_set_silence_gap(a, 5.0) == BK_OK, "a 5 s gap was refused");
        const std::vector<float> music = clip(rate, 2.0, 120);
        const std::vector<float> quiet((size_t)rate * 4, 0.0f);
        auto feed = [&](const std::vector<float> &v) {
            for (size_t off = 0; off + chunk <= v.size(); off += chunk) push_chunk(a, waker, v.data() + off, chunk, s);
        };
        feed(music);
        feed(quiet);
        CHECK(s.silent == 0, "4 s of silence tripped a 5 s gap");
        feed(std::vector<float>((size_t)rate * 2, 0.0f));
        CHECK(s.silent == 1, "6 s of silence did not trip a 5 s gap");
        CHECK(log_has_since(mark, "a new song after 5 s of silence from now on"), "no log line for the gap");
        CHECK(log_has_since(mark, "silence: 5 s under -50 dB"), "the silence line does not name the 5 s gap");
        bk_analyzer_destroy(a);
    }

    {
        a = bk_analyzer_create(&cfg, err, sizeof err);
        CHECK(a != nullptr, "create: %s", err);
        if (!a) return;
        Waker lw;
        auto calls = [&] { return (int)wakes(lw); };
        bk_analyzer_set_listener(a, wake, &lw);
        sleep_ms(300);
        CHECK(calls() == 0, "the listener was called %d times with no audio", calls());
        const std::vector<float> one = clip(rate, 1.0, 120);
        bk_analyzer_push(a, one.data(), chunk - 1);
        sleep_ms(300);
        CHECK(calls() == 0, "less than a chunk woke the worker (%d calls)", calls());
        bk_analyzer_push(a, one.data() + chunk - 1, 1);
        CHECK(await(lw, [&] { return calls() >= 1; }), "one whole chunk: expected 1 listener call, got none for %lld s", (long long)kStall.count());
        CHECK(calls() == 1, "one whole chunk: expected 1 listener call, got %d", calls());
        bk_analyzer_new_song(a);
        CHECK(await(lw, [&] { return calls() >= 2; }), "new_song: expected 2 listener calls in all, got %d after %lld s", calls(), (long long)kStall.count());
        CHECK(calls() == 2, "new_song: expected 2 listener calls in all, got %d", calls());
        bk_analyzer_destroy(a);
        const int after = calls();
        sleep_ms(100);
        CHECK(calls() == after, "after destroy: expected %d listener calls, got %d", after, calls());
    }

    // any order, many times: nothing hangs, nothing crashes, the worker starts again each time
    for (int round = 0; round < 6; round++) {
        bk_analyzer *b[4];
        for (int i = 0; i < 4; i++) {
            bk_analyzer_config c = {i % 2 ? 44100.0 : 96000.0, "test.host", "TEST"};
            b[i] = bk_analyzer_create(&c, err, sizeof err);
            CHECK(b[i] != nullptr, "create %d: %s", i, err);
            if (b[i]) bk_analyzer_push(b[i], x.data(), 20000);
        }
        sleep_ms(round % 2 ? 30 : 0);
        const int order[4] = {round % 4, (round + 2) % 4, (round + 1) % 4, (round + 3) % 4};
        for (int i : order) bk_analyzer_destroy(b[i]);
    }
    bk_analyzer_destroy(nullptr);
    bk_analyzer_snapshot(nullptr, &s);
    CHECK(s.readings == 0, "a NULL analyzer's snapshot is not empty");
    CHECK(bk_analyzer_push(nullptr, x.data(), 10) == 0, "push on NULL took frames");
    bk_analyzer_config bad = {1000.0, nullptr, nullptr};
    CHECK(bk_analyzer_create(&bad, err, sizeof err) == nullptr && strstr(err, "outside 8000"), "1 kHz analyzer: %s", err);
    CHECK(bk_analyzer_create(nullptr, err, sizeof err) == nullptr, "NULL config accepted");
}

// ------------------------------------------------------------------ exit
// exit() runs every static destructor while the worker thread is still running.  Nothing the
// worker or the log touches may be torn down by it: a joinable std::thread destroyed by exit()
// aborts, and a worker locking a destroyed mutex aborts.  Each round starts a fresh copy of this
// program (posix_spawn, never fork: a forked child of a process that has used os_log or threads
// may not use them) that opens analyzers, keeps the worker busy, and exit(0)s mid-work; it must
// end with status 0.
std::string g_self;

// The child: `core_test <weights> <scratch> __exit_child <round>`.
int exit_child(int round) {
    char err[256];
    if (bk_load_weights(g_weights.c_str(), err, sizeof err) != BK_OK) return 3;
    const std::vector<float> x = clip(48000, 12.0, 120);
    bk_analyzer_config cfg = {48000, "test.host", "EXIT"};
    bk_analyzer *a = bk_analyzer_create(&cfg, err, sizeof err);
    bk_analyzer *b = bk_analyzer_create(&cfg, err, sizeof err);
    if (!a || !b) return 4;
    bk_analyzer_push(a, x.data(), x.size());
    bk_analyzer_push(b, x.data(), x.size());
    sleep_ms(round * 15);                      // exit at different points of the worker's work
    exit(0);                                   // no destroy: the quit path never ran it
}

void test_exit() {
    printf("== exit with the worker running\n");
    int clean = 0;
    const int rounds = 8;
    for (int round = 0; round < rounds; round++) {
        const std::string r = std::to_string(round);
        const char *args[] = {g_self.c_str(), g_weights.c_str(), g_scratch.c_str(), "__exit_child", r.c_str(), nullptr};
        pid_t pid = 0;
        // the child runs the slice this run tests (a plain spawn of the universal binary picks the native one)
        posix_spawnattr_t attr;
        posix_spawnattr_init(&attr);
#if defined(__x86_64__)
        cpu_type_t cpu = CPU_TYPE_X86_64;
#else
        cpu_type_t cpu = CPU_TYPE_ARM64;
#endif
        size_t set = 0;
        posix_spawnattr_setbinpref_np(&attr, 1, &cpu, &set);
        const int rc = posix_spawn(&pid, g_self.c_str(), nullptr, &attr, const_cast<char *const *>(args), environ);
        posix_spawnattr_destroy(&attr);
        int status = 0;
        CHECK(rc == 0 && waitpid(pid, &status, 0) == pid, "spawn/wait failed in round %d (%d)", round, rc);
        const bool ok = rc == 0 && WIFEXITED(status) && WEXITSTATUS(status) == 0;
        CHECK(ok, "round %d: the child ended with %s %d", round, WIFSIGNALED(status) ? "signal" : "status",
              WIFSIGNALED(status) ? WTERMSIG(status) : WEXITSTATUS(status));
        clean += ok;
    }
    printf("  %d of %d exits clean\n", clean, rounds);
}

}  // namespace

int main(int argc, char **argv) {
    if (argc < 3) {
        fprintf(stderr, "usage: core_test <weights.bkw> <scratch folder> [ring|log|bringup|key|file|live|exit ...]\n");
        return 2;
    }
    g_weights = argv[1];
    g_scratch = argv[2];
    g_self = argv[0];
    bk_log_set_dir((g_scratch + "/logs").c_str());
    if (argc == 5 && std::string(argv[3]) == "__exit_child") return exit_child(atoi(argv[4]));
    std::vector<std::string> want(argv + 3, argv + argc);
    auto on = [&](const char *name) {
        if (want.empty()) return true;
        for (const std::string &w : want)
            if (w == name) return true;
        return false;
    };
    if (on("ring")) test_ring();
    if (on("log")) test_log();
    if (on("bringup")) test_bringup();      // must run before anything loads the weights
    if (on("key")) test_key();
    if (on("file")) test_file();
    if (on("live")) test_live();
    if (on("exit")) test_exit();
    printf("%d checks, %d failed\n", g_checks, g_failed);
    return g_failed ? 1 : 0;
}
