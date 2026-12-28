/*
 * bkp_test.cpp: the instance layer's tests (plan step 7), run by plugin/test.sh on both slices.
 *   passthru   bkp_process copies N in to N out (float and double, in place, extra outputs silent),
 *              with and without weights, bypassed or not
 *   tripwire   the real audio path (float, double, bypass, host tempo) under the core's tripwire:
 *              0 allocations and 0 locks on the thread that plays the audio thread
 *   live       real analysis through the layer: a reading, key / BPM in use, pin, x2 / /2,
 *              the rate swapped while an audio thread keeps calling bkp_process
 *   state      the blob round-trips byte for byte; every refusal (garbage, cut short, trailing bytes,
 *              over the cap, newer version, damaged, out-of-range values) is refused, logged, and
 *              leaves the instance as it was
 *   marker     the "host died with Beat Key in it" marker: a dead process's marker is reported once
 *              and removed; ours exists while an instance is open and is gone after the last
 *   clip       a whole clip (AudioSuite Analyze, step 14): fed in odd windows it reads exactly as the core's
 *              file path reads the same mono; the reading becomes the instance's (buttons, state); every
 *              refusal is logged, keeps the old reading and tells the face
 *   midi       the MIDI variant's notes (plan step 15): enable and its refusals; a host that takes no
 *              MIDI; the pin's chord on, a change = offs then ons, bypass = offs; a real reading's chord is
 *              the key bkp_key_in_use names (one rule); the path under the tripwire; the route log lines
 *   fail       the failure hook: weights, state, AudioSuite and MIDI refusals each reach it once, with their
 *              source and plugin.log's words; no hook = plugin.log only
 * Usage: bkp_test <weights.bkw> <scratch folder> [fail|passthru|tripwire|live|state|marker|clip|midi ...]
 * BEATKEY_LOG_DIR must point inside the scratch folder (plugin/test.sh sets it).
 */
#include <atomic>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <functional>
#include <sstream>
#include <string>
#include <sys/stat.h>
#include <sys/wait.h>
#include <thread>
#include <unistd.h>
#include <vector>

#include "../shared/bkp.h"
#include "../aax/beatkey_aax_chunk.h"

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
std::string log_text() {
    char buf[1024];
    return read_all(bk_log_path(buf, sizeof buf));
}
size_t log_mark() { return log_text().size(); }
bool log_has_since(size_t mark, const char *needle) {
    const std::string t = log_text();
    return t.size() >= mark && t.find(needle, mark) != std::string::npos;
}
bool exists(const std::string &p) {
    struct stat st;
    return stat(p.c_str(), &st) == 0;
}
void sleep_ms(int ms) { std::this_thread::sleep_for(std::chrono::milliseconds(ms)); }

bk_reading kept_in_session(bk_reading r) {
    r.has_ranking = 0;
    memset(r.rank, 0, sizeof r.rank);
    memset(r.share, 0, sizeof r.share);
    r.ruled_out = 0;
    r.same_key = 0;
    return r;
}

// An A-minor chord with a click every beat at `bpm` (the core test's clip).
std::vector<float> clip(double rate, double secs, double bpm) {
    const size_t n = (size_t)(rate * secs);
    std::vector<float> x(n);
    const double notes[3] = {220.0, 261.6256, 329.6276};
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

bkp_instance *make(const char *format, bool weights = true) {
    bkp_config c = {format, weights ? nullptr : "com.example.not-loaded", weights ? g_weights.c_str() : nullptr, "test.host"};
    return bkp_create(&c);
}

// Feeds `x` (mono, duplicated to stereo) in blocks of 512 at about 20x real time, so the worker keeps up.
void feed(bkp_instance *p, const std::vector<float> &x, double rate) {
    std::vector<float> l(512), r(512);
    const size_t half = (size_t)(rate / 2);
    for (size_t at = 0; at < x.size();) {
        const size_t n = std::min<size_t>(512, x.size() - at);
        std::copy(x.begin() + (long)at, x.begin() + (long)(at + n), l.begin());
        std::copy(x.begin() + (long)at, x.begin() + (long)(at + n), r.begin());
        const void *in[2] = {l.data(), r.data()};
        void *out[2] = {l.data(), r.data()};
        bkp_process(p, in, 2, out, 2, (uint32_t)n, 0);
        at += n;
        if (at % half < 512) sleep_ms(25);
    }
}

// Waits until the instance's analyzer has made `want` readings (or 20 s).
bool wait_readings(bkp_instance *p, uint64_t want) {
    for (int i = 0; i < 2000; i++) {
        bk_snapshot s;
        bkp_snapshot(p, &s);
        if (s.readings >= want) return true;
        sleep_ms(10);
    }
    return false;
}

bool wait_heard(bkp_instance *p, double secs) {
    for (int i = 0; i < 3000; i++) {
        bk_snapshot s;
        bkp_snapshot(p, &s);
        if (s.has_reading && s.reading.secs >= secs) return true;
        sleep_ms(10);
    }
    return false;
}

// Waits until the reading carries a BPM (12 s heard; the worker may lag the feed under Rosetta).
bool wait_bpm(bkp_instance *p) {
    for (int i = 0; i < 3000; i++) {
        bk_snapshot s;
        bkp_snapshot(p, &s);
        if (s.has_reading && s.reading.has_bpm) return true;
        sleep_ms(10);
    }
    return false;
}

// ------------------------------------------------------------------ fail
// The failure hook (bkp.h): each failure is one plugin.log line AND one hook call with its source and the
// same words, tagged with the instance's area; no hook = plugin.log only.
struct FailCall { std::string source, line; };
std::vector<FailCall> g_fails;
void record_fail(const char *source, const char *line) { g_fails.push_back({source ? source : "", line ? line : ""}); }

void test_fail() {
    printf("== failure hook (beatkey.log through the face)\n");
    bkp_set_failure_hook(record_fail);
    g_fails.clear();
    const bool fresh = !bk_ready();
    bkp_instance *n = make("FAILW", false);   // no weights: an analysis failure, before any face exists
    if (fresh) {
        CHECK(g_fails.size() == 1 && g_fails[0].source == BKP_FAIL_ANALYSIS, "weights refusal: %zu hook calls", g_fails.size());
        CHECK(!g_fails.empty() && g_fails[0].line.find("FAILW#") == 0 && g_fails[0].line.find("REFUSED: no weights file") != std::string::npos,
              "weights line '%s'", g_fails.empty() ? "" : g_fails[0].line.c_str());
    }
    bkp_destroy(n);

    bkp_instance *p = make("FAIL", false);   // no weights, so passthru after this still sees a fresh process
    char err[256];
    const uint8_t junk[20] = {1, 2, 3};
    g_fails.clear();
    size_t mark = log_mark();
    CHECK(bkp_state_load(p, junk, sizeof junk, err, sizeof err) == -1, "junk state accepted");
    CHECK(g_fails.size() == 1 && g_fails[0].source == BKP_FAIL_STATE, "state refusal: %zu hook calls", g_fails.size());
    if (!g_fails.empty()) {
        const std::string &l = g_fails[0].line;
        CHECK(l.find("FAIL#") == 0 && l.find("REFUSED: the session's saved state (20 bytes): not a Beat Key state") != std::string::npos,
              "state line '%s'", l.c_str());
        const std::string words = l.substr(l.find(' ') + 1);
        const std::string t = log_text().substr(mark);
        CHECK(t.find(words) != std::string::npos, "plugin.log lacks the hook's words");
        CHECK(t.find(words) == t.rfind(words), "plugin.log has the state refusal twice");
    }

    g_fails.clear();
    CHECK(bkp_clip_begin(p, 44100, 44100, err, sizeof err) == -1, "a live instance began a clip");
    CHECK(g_fails.size() == 1 && g_fails[0].source == BKP_FAIL_AUDIOSUITE &&
              g_fails[0].line.find("REFUSED: whole clip: this instance plays live") != std::string::npos,
          "clip refusal: %zu hook calls", g_fails.size());

    g_fails.clear();
    const uint8_t notes[BKP_MIDI_KEYS][BKP_MIDI_NOTES] = {};
    CHECK(bkp_midi_enable(p, notes, 0, 100) == -1, "MIDI enable with 0 notes accepted");
    CHECK(g_fails.size() == 1 && g_fails[0].source == BKP_FAIL_MIDI, "MIDI refusal: %zu hook calls", g_fails.size());

    // no hook: plugin.log still has the line, nothing is called
    bkp_set_failure_hook(nullptr);
    g_fails.clear();
    mark = log_mark();
    CHECK(bkp_state_load(p, junk, sizeof junk, err, sizeof err) == -1, "junk state accepted (no hook)");
    CHECK(g_fails.empty() && log_has_since(mark, "REFUSED: the session's saved state"), "no hook: %zu calls", g_fails.size());
    bkp_destroy(p);
}

// ------------------------------------------------------------------ passthru
void test_passthru() {
    printf("== pass-through (no weights path: still a clean pass-through)\n");
    size_t mark = log_mark();
    bkp_instance *p = make("TEST", false);
    CHECK(p != nullptr, "create returned NULL");
    CHECK(log_has_since(mark, "plug-in opened: host test.host"), "no open line");
    char st[256];
    // weights may already be loaded by an earlier test in this process; only then is status empty
    if (!bk_ready()) {
        CHECK(strstr(bkp_status(p, st, sizeof st), "incomplete") != nullptr, "status '%s'", st);
        CHECK(log_has_since(mark, "REFUSED: no weights file (bundle com.example.not-loaded is not loaded)"), "no refusal line");
        CHECK(bkp_prepare(p, 48000) != 0, "prepare analyzed without weights");
    }
    for (int f64 = 0; f64 < 2; f64++) {
        const size_t sz = f64 ? sizeof(double) : sizeof(float);
        std::vector<uint8_t> a(256 * sz), b(256 * sz), o0(256 * sz, 0xAA), o1(256 * sz, 0xAA), o2(256 * sz, 0xAA);
        for (size_t i = 0; i < a.size(); i++) { a[i] = (uint8_t)(i * 7 + 1); b[i] = (uint8_t)(i * 13 + 5); }
        const void *in[2] = {a.data(), b.data()};
        void *out[3] = {o0.data(), o1.data(), o2.data()};
        for (int byp = 0; byp < 2; byp++) {
            bkp_set_bypass(p, byp);
            bkp_process(p, in, 2, out, 3, 256, f64);
            CHECK(o0 == a && o1 == b, "f64 %d bypass %d: outputs differ from inputs", f64, byp);
            CHECK(std::all_of(o2.begin(), o2.end(), [](uint8_t v) { return v == 0; }), "f64 %d: extra output not silent", f64);
        }
        // in place
        std::vector<uint8_t> keep = a;
        const void *in2[1] = {a.data()};
        void *out2[1] = {a.data()};
        bkp_process(p, in2, 1, out2, 1, 256, f64);
        CHECK(a == keep, "f64 %d: in place changed the samples", f64);
        // no input at all = silence out
        std::fill(o0.begin(), o0.end(), 0x55);
        void *out3[1] = {o0.data()};
        bkp_process(p, nullptr, 0, out3, 1, 256, f64);
        CHECK(std::all_of(o0.begin(), o0.end(), [](uint8_t v) { return v == 0; }), "f64 %d: no input, output not silent", f64);
    }
    bkp_set_bypass(p, 1);
    CHECK(bkp_bypass(p) == 1, "bypass did not read back");
    bkp_set_host_tempo(p, 141.98);
    CHECK(bkp_host_tempo(p) == 141.98, "host tempo %.3f", bkp_host_tempo(p));
    bkp_set_host_tempo(p, NAN);
    CHECK(bkp_host_tempo(p) == 0.0, "NaN host tempo kept: %.3f", bkp_host_tempo(p));
    bkp_process(nullptr, nullptr, 0, nullptr, 0, 64, 0);   // NULL instance: nothing, no crash
    mark = log_mark();
    bkp_destroy(p);
    CHECK(log_has_since(mark, "plug-in closed"), "no close line");
}

// ------------------------------------------------------------------ tripwire
void test_tripwire() {
    printf("== the audio path under the tripwire\n");
    bkp_instance *p = make("TEST");
    CHECK(bkp_prepare(p, 44100) == 0, "prepare failed");
    std::vector<float> x = clip(44100, 3.0, 120);
    std::vector<double> xd(x.begin(), x.end());
    std::vector<float> o0(1024), o1(1024);
    std::vector<double> d0(1024), d1(1024);
    long mallocs = 0, locks = 0;
    for (int pass = 0; pass < 4; pass++) {   // float, double, bypassed float, more than 64 channels' worth of pointers
        const bool f64 = pass == 1;
        bkp_set_bypass(p, pass == 2);
        for (size_t at = 0; at + 1024 <= x.size(); at += 1024) {
            const void *in[2] = {f64 ? (const void *)&xd[at] : (const void *)&x[at], f64 ? (const void *)&xd[at] : (const void *)&x[at]};
            void *out[2] = {f64 ? (void *)d0.data() : (void *)o0.data(), f64 ? (void *)d1.data() : (void *)o1.data()};
            const void *wide[80];
            for (auto &w : wide) w = &x[at];
            std::vector<float> wo(1024);
            void *wout[1] = {wo.data()};
            tw_arm();
            if (pass == 3) bkp_process(p, wide, 80, wout, 1, 1024, 0);
            else bkp_process(p, in, 2, out, 2, 1024, f64);
            bkp_set_host_tempo(p, 120.0 + (double)at);
            (void)bkp_host_tempo(p);
            (void)bkp_bypass(p);
            tw_disarm();
            mallocs += tw_mallocs();
            locks += tw_locks();
        }
        sleep_ms(50);
    }
    CHECK(mallocs == 0, "the audio path allocated %ld times", mallocs);
    CHECK(locks == 0, "the audio path locked %ld times", locks);
    // the tripwire is armed for real: a lock on the armed thread is seen
    tw_arm();
    bk_snapshot s;
    bkp_snapshot(p, &s);
    tw_disarm();
    CHECK(tw_locks() >= 1, "tripwire saw no lock in bkp_snapshot (it takes the instance lock): is it counting?");
    bkp_destroy(p);
}

// ------------------------------------------------------------------ live
void test_live() {
    printf("== real analysis through the layer\n");
    bkp_instance *p = make("TEST");
    CHECK(bkp_prepare(p, 44100) == 0, "prepare failed");
    char st[256];
    CHECK(bkp_status(p, st, sizeof st)[0] == 0, "status while analyzing: '%s'", st);
    char key[8];
    double bpm = 0;
    CHECK(bkp_key_in_use(p, key, sizeof key) == -1, "a key before any audio: %s", key);
    CHECK(bkp_bpm_in_use(p, &bpm) == -1, "a BPM before any audio: %.2f", bpm);
    feed(p, clip(44100, 16.0, 120), 44100);
    CHECK(wait_readings(p, 5) && wait_bpm(p), "no BPM reading after 16 s of audio");
    bk_snapshot s;
    bkp_snapshot(p, &s);
    CHECK(s.has_reading && s.reading.has_bpm, "no BPM in the reading");
    CHECK(bkp_key_in_use(p, key, sizeof key) == 0 && strcmp(key, s.reading.keys[0].name) == 0, "key in use '%s' vs '%s'", key,
          s.reading.keys[0].name);
    CHECK(bkp_bpm_in_use(p, &bpm) == 0 && bpm > 0, "no BPM in use");
    const double base = bpm;
    CHECK(std::fabs(base - 120.0) < 1.0, "BPM %.2f for a 120 BPM click", base);
    bkp_set_tempo_mult(p, 1);
    bkp_bpm_in_use(p, &bpm);
    CHECK(bpm == base * 2, "x2 gives %.2f", bpm);
    bkp_set_tempo_mult(p, -1);
    bkp_bpm_in_use(p, &bpm);
    CHECK(bpm == base / 2, "/2 gives %.2f", bpm);
    size_t mark = log_mark();
    CHECK(bkp_set_tempo_mult(p, 3) == -1 && bkp_tempo_mult(p) == -1, "multiplier 3 accepted");
    CHECK(log_has_since(mark, "REFUSED: tempo multiplier 3"), "no log line for the refused multiplier");
    CHECK(bkp_set_pin(p, "F#m") == 0, "pin F#m refused");
    CHECK(bkp_key_in_use(p, key, sizeof key) == 0 && strcmp(key, "F#m") == 0, "pinned key in use '%s'", key);
    mark = log_mark();
    CHECK(bkp_set_pin(p, "Gbm") == -1, "pin Gbm accepted (not the core's spelling)");
    CHECK(log_has_since(mark, "REFUSED: pin 'Gbm'"), "no log line for the refused pin");
    char pin[8];
    CHECK(strcmp(bkp_pin(p, pin, sizeof pin), "F#m") == 0, "pin changed by a refusal: %s", pin);
    bkp_set_pin(p, nullptr);
    CHECK(bkp_pin(p, pin, sizeof pin)[0] == 0, "unpin left '%s'", pin);
    {
        bkp_snapshot(p, &s);
        CHECK(s.reading.has_ranking == 1, "a live reading through the layer has no ranking");
        const int top = bk_reading_key(&s.reading), next = s.reading.rank[1];
        mark = log_mark();
        CHECK(bkp_set_ruled_out(p, 1u << 24) == -1 && bkp_set_ruled_out(p, 0x3FFFFFu) == -1, "a ruling the core cannot honour was taken");
        CHECK(log_has_since(mark, "REFUSED: ruled-out mask"), "no log line for the refused ruling");
        mark = log_mark();
        CHECK(bkp_set_ruled_out(p, 1u << top) == 0, "ruling the top key out was refused");
        bool moved = false;
        for (int waited = 0; waited < 3000 && !moved; waited += 10) {
            moved = bkp_key_in_use(p, key, sizeof key) == 0 && strcmp(key, bk_key_name(next)) == 0;
            if (!moved) sleep_ms(10);
        }
        CHECK(moved, "key in use '%s' after ruling %s out, want %s", key, bk_key_name(top), bk_key_name(next));
        bkp_snapshot(p, &s);
        CHECK(s.reading.same_key >= 1 && s.reading.same_key < 5, "the next key took over %u readings in a row", s.reading.same_key);
        CHECK(log_has_since(mark, "ruleout: 1 key(s) ruled out"), "no log line for the ruling");
        bkp_set_pin(p, "F#m");
        CHECK(bkp_key_in_use(p, key, sizeof key) == 0 && strcmp(key, "F#m") == 0, "a pin does not beat the ruling: '%s'", key);
        bkp_set_pin(p, nullptr);
        CHECK(bkp_set_ruled_out(p, 0) == 0, "bringing the keys back was refused");
        moved = false;
        for (int waited = 0; waited < 3000 && !moved; waited += 10) {
            moved = bkp_key_in_use(p, key, sizeof key) == 0 && strcmp(key, bk_key_name(top)) == 0;
            if (!moved) sleep_ms(10);
        }
        CHECK(moved, "key in use '%s' after the keys came back, want %s", key, bk_key_name(top));
    }
    mark = log_mark();
    bkp_log_send(p, "AUTO-TUNE", "Am", 1, "wrote Auto-Key.handoff");
    bkp_log_send(p, "BPM", "120.00", 0, "");
    CHECK(log_has_since(mark, "SEND AUTO-TUNE Am: wrote Auto-Key.handoff"), "no send line");
    CHECK(log_has_since(mark, "SEND BPM 120.00: FAILED: no reason given"), "no failed send line");

    printf("== the rate swapped while the audio thread runs\n");
    std::atomic<bool> stop{false};
    std::atomic<long> blocks{0};
    std::thread audio([&] {
        std::vector<float> x = clip(48000, 1.0, 100);
        std::vector<float> o(480);
        for (size_t at = 0; !stop.load(); at = (at + 480) % (x.size() - 480)) {
            const void *in[1] = {&x[at]};
            void *out[1] = {o.data()};
            bkp_process(p, in, 1, out, 1, 480, 0);
            blocks++;
            if (memcmp(o.data(), &x[at], 480 * sizeof(float)) != 0) { stop = true; break; }
            std::this_thread::sleep_for(std::chrono::microseconds(200));
        }
    });
    mark = log_mark();
    const double rates[] = {48000, 96000, 44100, 48000, 88200, 48000};
    int ok = 0;
    for (double r : rates) {
        ok += bkp_prepare(p, r) == 0;
        sleep_ms(30);
    }
    stop = true;
    audio.join();
    CHECK(ok == 6, "%d of 6 prepares succeeded", ok);
    CHECK(blocks > 50, "the audio thread ran only %ld blocks", blocks.load());
    CHECK(log_has_since(mark, "sample rate 44100 -> 48000 Hz"), "no log line for the rate change");
    bkp_snapshot(p, &s);
    CHECK(s.has_reading && s.reading.has_bpm, "the reading was lost across rate changes");
    CHECK(bkp_prepare(p, 48000) == 0, "same rate again");
    mark = log_mark();
    CHECK(bkp_prepare(p, 1000) != 0, "1000 Hz accepted");
    CHECK(bkp_status(p, st, sizeof st)[0] != 0 && strstr(st, "1000") != nullptr, "status after a refused rate: '%s'", st);
    CHECK(log_has_since(mark, "REFUSED"), "no log line for the refused rate");
    CHECK(bkp_prepare(p, 48000) == 0 && bkp_status(p, st, sizeof st)[0] == 0, "did not recover: '%s'", st);
    bkp_new_song(p);
    bkp_destroy(p);
}

void test_ruled_across_rate() {
    printf("== the ruled-out keys survive a sample-rate change\n");
    bkp_instance *p = make("TEST");
    CHECK(bkp_prepare(p, 44100) == 0, "prepare failed");
    feed(p, clip(44100, 16.0, 120), 44100);
    CHECK(wait_readings(p, 5) && wait_bpm(p) && wait_heard(p, 16.0), "no reading before the ruling");
    bk_snapshot s;
    bkp_snapshot(p, &s);
    CHECK(s.reading.has_ranking == 1, "no ranking in the live reading");
    const int top = bk_reading_key(&s.reading), next = s.reading.rank[1];
    const uint32_t mask = 1u << top;
    CHECK(bkp_set_ruled_out(p, mask) == 0, "ruling refused");
    char key[8];
    bool moved = false;
    for (int waited = 0; waited < 3000 && !moved; waited += 10) {
        bkp_snapshot(p, &s);
        moved = s.reading.ruled_out == mask;
        if (!moved) sleep_ms(10);
    }
    CHECK(moved, "the analyzer never took the ruling");
    const uint32_t same = s.reading.same_key;
    size_t mark = log_mark();
    CHECK(bkp_prepare(p, 48000) == 0, "prepare at 48000 failed");
    CHECK(log_has_since(mark, "sample rate 44100 -> 48000 Hz"), "no log line for the rate change");
    CHECK(log_has_since(mark, "ruleout: 1 key(s) carried to the new analyzer"), "no log line for the carried ruling");
    CHECK(!log_has_since(mark, "ERROR ruleout"), "the carry failed");
    bkp_snapshot(p, &s);
    CHECK(s.reading.ruled_out == mask, "held reading lost the mask on the rate change: %06x", s.reading.ruled_out);
    CHECK(same == 1 && s.reading.same_key == same, "held reading went from %u readings in a row to %u on the rate change", same, s.reading.same_key);
    CHECK(bkp_set_ruled_out(p, mask | (1u << next)) == 0, "ruling the held key out was refused");
    bkp_snapshot(p, &s);
    CHECK(bk_reading_key(&s.reading) != next && s.reading.same_key == 1, "the held reading's next key took over %u readings in a row", s.reading.same_key);
    CHECK(bkp_set_ruled_out(p, mask) == 0, "bringing the held key back was refused");
    feed(p, clip(48000, 16.0, 120), 48000);
    CHECK(wait_readings(p, 5) && wait_bpm(p), "no reading from the new analyzer");
    bkp_snapshot(p, &s);
    CHECK(s.reading.ruled_out == mask, "the new analyzer's reading carries mask %06x, want %06x", s.reading.ruled_out, mask);
    CHECK(bkp_key_in_use(p, key, sizeof key) == 0 && strcmp(key, bk_key_name(next)) == 0 && strcmp(key, bk_key_name(top)) != 0,
          "key in use '%s' after the rate change, want %s", key, bk_key_name(next));
    CHECK(bkp_set_ruled_out(p, 0) == 0, "bringing the keys back was refused");
    bkp_destroy(p);
}

// ------------------------------------------------------------------ state
std::vector<uint8_t> save(bkp_instance *p) {
    std::vector<uint8_t> b(BKP_STATE_CAP);
    b.resize(bkp_state_save(p, b.data(), b.size()));
    return b;
}

void put_u32(std::vector<uint8_t> &b, size_t at, uint32_t v) {
    for (int i = 0; i < 4; i++) b[at + (size_t)i] = (uint8_t)(v >> (8 * i));
}
uint32_t fnv(const uint8_t *p, size_t n) {
    uint32_t h = 2166136261u;
    for (size_t i = 0; i < n; i++) { h ^= p[i]; h *= 16777619u; }
    return h;
}
void reseal(std::vector<uint8_t> &b) { put_u32(b, 12, fnv(b.data() + 16, b.size() - 16)); }

void test_state() {
    printf("== state blob\n");
    bkp_instance *a = make("TEST");
    CHECK(bkp_prepare(a, 44100) == 0, "prepare failed");
    feed(a, clip(44100, 14.0, 128), 44100);
    CHECK(wait_heard(a, 14.0) && wait_bpm(a), "no reading of the whole clip to save");
    bkp_set_pin(a, "Ebm");
    bkp_set_tempo_mult(a, 1);
    const std::vector<uint8_t> blob = save(a);
    CHECK(blob.size() == 189, "blob is %zu bytes", blob.size());
    CHECK(blob.size() > 4 && memcmp(blob.data(), "BKPS", 4) == 0, "magic");
    uint8_t tiny[8];
    size_t mark = log_mark();
    CHECK(bkp_state_save(a, tiny, sizeof tiny) == 0, "saved into 8 bytes");
    CHECK(log_has_since(mark, "REFUSED: state save given 8 bytes"), "no log line for a short buffer");

    // round trip into a fresh instance that never heard audio
    bkp_instance *b = make("TEST");
    char err[256];
    mark = log_mark();
    CHECK(bkp_state_load(b, blob.data(), blob.size(), err, sizeof err) == 0, "refused its own blob: %s", err);
    CHECK(log_has_since(mark, "session state restored: pin Ebm, tempo x2, last reading kept"), "no restore line");
    CHECK(save(b) == blob, "re-saved blob differs");
    bk_snapshot sa, sb;
    bkp_snapshot(a, &sa);
    bkp_snapshot(b, &sb);
    CHECK(sb.has_reading && sb.readings == 0, "restored reading not shown (has %d, readings %llu)", sb.has_reading,
          (unsigned long long)sb.readings);
    const bk_reading saved = kept_in_session(sa.reading), restored = kept_in_session(sb.reading);
    CHECK(memcmp(&saved, &restored, sizeof saved) == 0, "restored reading differs from the saved one");
    CHECK(sb.reading.has_ranking == 0, "a session state carried a ranking it has no room for");
    CHECK(sa.reading.same_key >= 1 && sb.reading.same_key == 0, "a restored reading counts %u readings in a row, the live one %u", sb.reading.same_key,
          sa.reading.same_key);
    double ba = 0, bb = 0;
    bkp_bpm_in_use(a, &ba);
    bkp_bpm_in_use(b, &bb);
    CHECK(ba == bb && bb > 0, "BPM in use after restore %.2f vs %.2f", bb, ba);
    char key[8];
    CHECK(bkp_key_in_use(b, key, sizeof key) == 0 && strcmp(key, "Ebm") == 0, "key in use after restore: %s", key);
    CHECK(bkp_state_load(b, nullptr, 0, err, sizeof err) == 0 && save(b) == blob, "an empty state changed the instance");

    // a fresh instance's blob (no pin, no reading) round-trips too
    bkp_instance *c = make("TEST");
    const std::vector<uint8_t> fresh = save(c);
    CHECK(bkp_state_load(b, fresh.data(), fresh.size(), err, sizeof err) == 0 && save(b) == fresh, "fresh blob round trip");
    CHECK(bkp_state_load(b, blob.data(), blob.size(), err, sizeof err) == 0, "reload");

    struct Bad {
        const char *name, *want;
        std::vector<uint8_t> bytes;
    };
    std::vector<Bad> bad;
    bad.push_back({"garbage", "not a Beat Key state", std::vector<uint8_t>(189, 'x')});
    bad.push_back({"cut-short-header", "cut short (no header)", std::vector<uint8_t>(blob.begin(), blob.begin() + 10)});
    bad.push_back({"cut-short", "cut short", std::vector<uint8_t>(blob.begin(), blob.end() - 1)});
    {
        std::vector<uint8_t> t = blob;
        t.push_back(0);
        bad.push_back({"trailing", "trailing bytes", t});
    }
    bad.push_back({"oversize", "over the 4096 byte cap", std::vector<uint8_t>(BKP_STATE_CAP + 1, 0)});
    {
        std::vector<uint8_t> t = blob;
        t[4] = 2;   // version 2
        bad.push_back({"newer", "saved by a newer Beat Key (state version 2", t});
    }
    {
        std::vector<uint8_t> t = blob;
        t[4] = 0;
        bad.push_back({"version-0", "damaged header", t});
    }
    {
        std::vector<uint8_t> t = blob;
        t[40] ^= 0x01;
        bad.push_back({"checksum", "damaged (checksum)", t});
    }
    {
        std::vector<uint8_t> t = blob;
        t[16 + 2] = 'H';   // pin "Hbm"
        reseal(t);
        bad.push_back({"pin", "pinned key is not a key name", t});
    }
    {
        std::vector<uint8_t> t = blob;
        t[16 + 1] = 2;     // tempo x4
        reseal(t);
        bad.push_back({"mult", "tempo multiplier 2", t});
    }
    {
        std::vector<uint8_t> t = blob;
        const double nan = NAN;
        memcpy(&t[16 + 6 + 4], &nan, 8);   // key 1 percent
        reseal(t);
        bad.push_back({"nan", "percent out of range", t});
    }
    {
        std::vector<uint8_t> t = blob;
        t[16] = 0x80;      // unknown flag
        reseal(t);
        bad.push_back({"flags", "unknown flags", t});
    }
    {
        std::vector<uint8_t> t = blob;
        const double big = 5000.0;
        memcpy(&t[16 + 6 + 36 + 9 + 96 + 1], &big, 8);   // bpm
        reseal(t);
        bad.push_back({"bpm", "out of range", t});
    }
    for (const Bad &x : bad) {
        mark = log_mark();
        CHECK(bkp_state_load(b, x.bytes.data(), x.bytes.size(), err, sizeof err) == -1, "%s accepted", x.name);
        CHECK(strstr(err, x.want) != nullptr, "%s: sentence '%s' lacks '%s'", x.name, err, x.want);
        CHECK(log_has_since(mark, "REFUSED: the session's saved state"), "%s: no log line", x.name);
        CHECK(save(b) == blob, "%s: the refusal changed the instance", x.name);
    }
    CHECK(bkp_state_load(b, nullptr, 5, err, sizeof err) == -1, "NULL bytes with a length accepted");
    bkp_destroy(c);
    bkp_destroy(b);
    bkp_destroy(a);
}

// ------------------------------------------------------------------ clip
// Feeds n channels in host-sized windows (sizes cycle, the way an AudioSuite pass may hand them).
long feed_clip(bkp_instance *p, const std::vector<std::vector<float>> &ch, size_t frames) {
    static const uint32_t sizes[] = {1024, 4096, 333, 8192, 1};
    std::vector<const float *> ptr(ch.size());
    long kept = 0;
    for (size_t at = 0, i = 0; at < frames; i++) {
        const uint32_t n = (uint32_t)std::min<size_t>(sizes[i % 5], frames - at);
        for (size_t c = 0; c < ch.size(); c++) ptr[c] = ch[c].data() + at;
        const long k = bkp_clip_add(p, ptr.data(), (int)ch.size(), n);
        if (k < 0) return -1;
        kept += k;
        at += n;
    }
    return kept;
}

bool same_reading(const bk_reading &a, const bk_reading &b) { return memcmp(&a, &b, sizeof a) == 0; }

void test_clip() {
    printf("== whole clip (AudioSuite Analyze): the core's file path, the instance's reading, every refusal\n");
    const double rate = 48000.0;
    const size_t n = (size_t)(rate * 20);
    std::vector<float> l = clip(rate, 20, 120.0), r = clip(rate, 20, 120.0);
    for (size_t i = 0; i < n; i++) r[i] = 0.6f * r[i] + 0.05f * (float)std::sin(2 * M_PI * 98.0 * (double)i / rate);
    std::vector<float> mono(n);
    for (size_t i = 0; i < n; i++) mono[i] = (l[i] + r[i]) / 2.0f;   // the core's downmix, stereo = 0.5 * (L + R)
    bkp_instance *p = make("AAX");   // loads the weights (once per process)
    bk_reading ref{};
    char err[256] = {0};
    CHECK(bk_analyze_buffer(mono.data(), n, rate, &ref, err, sizeof err) == BK_OK, "the core refused the reference: %s", err);

    CHECK(bkp_clip_state(p) == 0, "a fresh instance claims to read clips");
    bkp_use_clips(p);
    CHECK(bkp_clip_state(p) == 1, "bkp_use_clips did not take");
    char st[256];
    CHECK(bkp_status(p, st, sizeof st)[0] == 0, "a whole-clip instance has a status before any clip: '%s'", st);
    bk_snapshot s;
    bkp_snapshot(p, &s);
    CHECK(!s.has_reading, "a reading before any clip");

    size_t mark = log_mark();
    CHECK(bkp_clip_begin(p, rate, n, err, sizeof err) == 0, "begin refused: %s", err);
    uint64_t have = 1, want = 0;
    bkp_clip_progress(p, &have, &want);
    CHECK(have == 0 && want == n, "progress after begin: %llu / %llu", (unsigned long long)have, (unsigned long long)want);
    // 700 frames past the announced length: not kept
    std::vector<std::vector<float>> st2 = {l, r};
    st2[0].resize(n + 700, 0.9f);
    st2[1].resize(n + 700, 0.9f);
    CHECK(feed_clip(p, st2, n + 700) == (long)n, "frames past the announced length were kept");
    bkp_clip_progress(p, &have, &want);
    CHECK(have == n, "progress at the end: %llu", (unsigned long long)have);
    bk_reading got{};
    CHECK(bkp_clip_end(p, "AudioSuite Analyze", &got, err, sizeof err) == 0, "end refused: %s", err);
    CHECK(same_reading(got, ref), "the clip's reading is not the core's file reading of the same mono (%s %.1f / %.2f vs %s %.1f / %.2f)",
          got.keys[0].name, got.keys[0].percent, got.bpm_exact, ref.keys[0].name, ref.keys[0].percent, ref.bpm_exact);
    CHECK(log_has_since(mark, "AudioSuite Analyze: 2 ch, 20.0 s at 48000 Hz -> "), "no AudioSuite log line for the run");
    CHECK(bkp_clip_state(p) == 1, "still analyzing after the end");
    bkp_snapshot(p, &s);
    CHECK(s.has_reading && same_reading(s.reading, ref), "the instance's reading is not the clip's");
    char key[8];
    CHECK(bkp_key_in_use(p, key, sizeof key) == 0 && strcmp(key, ref.keys[0].name) == 0, "key in use '%s', want '%s'", key, ref.keys[0].name);
    double bpm = 0;
    CHECK(bkp_bpm_in_use(p, &bpm) == 0 && bpm == ref.bpm_exact, "BPM in use %.2f, want %.2f", bpm, ref.bpm_exact);

    // mono, in other windows: the same answer as the core on that channel
    CHECK(bkp_clip_begin(p, rate, n, err, sizeof err) == 0, "second begin refused: %s", err);
    CHECK(feed_clip(p, {l}, n) == (long)n, "mono clip not kept");
    bk_reading monor{}, lref{};
    CHECK(bkp_clip_end(p, "AudioSuite Analyze", &monor, err, sizeof err) == 0, "mono end refused: %s", err);
    char suffix[64], expect[64];
    const char *named[][2] = {{"C", "C"}, {"Bb", "Bb"}, {"F#", "Gb"}, {"C#m", "Dbm"}, {"F#m", "Gbm"}, {"G#m", "Abm"}, {"Ebm", "Ebm"}};
    for (const auto &k : named) {
        CHECK(bkp_set_pin(p, k[0]) == 0, "pin %s refused", k[0]);
        snprintf(expect, sizeof expect, "%.0f%s", monor.has_bpm_exact ? monor.bpm_exact : monor.bpm, k[1]);
        CHECK(bkp_clip_name_suffix(p, suffix, sizeof suffix) == 0 && !strcmp(suffix, expect), "clip name ending '%s' for %s, expected '%s'", suffix, k[0], expect);
    }
    bkp_set_pin(p, nullptr);
    CHECK(bkp_clip_name_suffix(p, suffix, 3) == -1 && !suffix[0], "a clip name ending with no room was cut short: '%s'", suffix);
    CHECK(bk_analyze_buffer(l.data(), n, rate, &lref, err, sizeof err) == BK_OK, "core refused L: %s", err);
    CHECK(same_reading(monor, lref), "a mono clip is not the core's reading of that channel");

    // the length not said: the clip grows as it comes
    CHECK(bkp_clip_begin(p, rate, 0, err, sizeof err) == 0, "begin with no length refused: %s", err);
    CHECK(feed_clip(p, {l, r}, n) == (long)n, "unannounced clip not kept whole");
    CHECK(bkp_clip_end(p, nullptr, &got, err, sizeof err) == 0 && same_reading(got, ref), "an unannounced clip read differently");

    // the session state carries a clip's reading into a live instance (reopened session)
    uint8_t blob[BKP_STATE_CAP];
    const size_t len = bkp_state_save(p, blob, sizeof blob);
    bkp_instance *q = make("AAX");
    CHECK(len > 0 && bkp_state_load(q, blob, len, err, sizeof err) == 0, "the state did not round-trip: %s", err);
    bkp_snapshot(q, &s);
    CHECK(s.has_reading && same_reading(s.reading, kept_in_session(ref)), "the restored reading is not the clip's");

    // refusals: each logged, the reading the instance had is kept, the face is told why
    mark = log_mark();
    CHECK(bkp_clip_begin(q, rate, n, err, sizeof err) == -1 && strstr(err, "plays live"), "a live instance began a clip: '%s'", err);
    CHECK(bkp_clip_begin(p, 1000.0, n, err, sizeof err) == -1 && strstr(err, "outside 8000..384000"), "rate 1000 accepted: '%s'", err);
    CHECK(bkp_clip_begin(p, rate, (uint64_t)(rate * (BKP_CLIP_MAX_SECS + 1)), err, sizeof err) == -1 && strstr(err, "reads up to"),
          "an over-long selection accepted: '%s'", err);
    const float *one[1] = {l.data()};
    CHECK(bkp_clip_add(p, one, 1, 100) == -1, "audio before a begin was kept");
    CHECK(log_has_since(mark, "audio came before the clip began"), "no log line for audio before a begin");
    CHECK(bkp_clip_end(p, "AudioSuite Analyze", &got, err, sizeof err) == -1 && strstr(err, "no clip was begun"), "end with no clip: '%s'", err);
    CHECK(bkp_clip_begin(p, rate, n, err, sizeof err) == 0, "begin after refusals refused: %s", err);
    CHECK(bkp_status(p, st, sizeof st)[0] == 0, "a new clip did not clear the last refusal: '%s'", st);
    const float *two[2] = {l.data(), r.data()};
    CHECK(bkp_clip_add(p, two, 2, 4096) == 4096, "first stereo window refused");
    CHECK(bkp_clip_add(p, one, 1, 4096) == -1, "a channel-count change mid-clip was accepted");
    CHECK(bkp_clip_add(p, two, 2, 4096) == -1, "a refused clip kept taking audio");
    CHECK(bkp_clip_end(p, "AudioSuite Analyze", &got, err, sizeof err) == -1 && strstr(err, "changed the channel count"),
          "a refused clip was read: '%s'", err);
    CHECK(log_has_since(mark, "AudioSuite Analyze REFUSED: the host changed the channel count"), "no REFUSED run line");
    CHECK(strstr(bkp_status(p, st, sizeof st), "Couldn't read the selection"), "the face is not told: '%s'", st);
    bkp_snapshot(p, &s);
    CHECK(s.has_reading && same_reading(s.reading, ref), "a refused clip changed the reading");
    const float *nul[2] = {l.data(), nullptr};
    CHECK(bkp_clip_begin(p, rate, n, err, sizeof err) == 0 && bkp_clip_add(p, nul, 2, 10) == -1, "a NULL channel was accepted");
    bkp_clip_cancel(p, "test");
    CHECK(log_has_since(mark, "whole clip dropped after 0.0 s: test"), "no log line for a cancel");
    CHECK(bkp_clip_begin(p, rate, n, err, sizeof err) == 0, "begin for the empty clip refused");
    CHECK(bkp_clip_end(p, "AudioSuite Analyze", &got, err, sizeof err) == -1 && strstr(err, "no audio"), "an empty clip was read: '%s'", err);
    std::vector<float> bad(4800, 0.1f);
    bad[100] = NAN;
    const float *b1[1] = {bad.data()};
    CHECK(bkp_clip_begin(p, rate, bad.size(), err, sizeof err) == 0 && bkp_clip_add(p, b1, 1, (uint32_t)bad.size()) == (long)bad.size(),
          "the NaN clip was not taken in");
    CHECK(bkp_clip_end(p, "AudioSuite Analyze", &got, err, sizeof err) == -1 && strstr(err, "not audio"), "a NaN clip was read: '%s'", err);

    // a whole-clip instance never prepares a live analyzer through the clip calls; NEW SONG clears its reading
    bkp_new_song(p);
    bkp_snapshot(p, &s);
    CHECK(!s.has_reading && s.readings == 0, "clear left a reading");
    bkp_destroy(q);
    bkp_destroy(p);
}

void test_clip_name() {
    printf("== AudioSuite clip name: only a clip just read is named, a set key and x2 stay with their clip\n");
    const double rate = 48000.0;
    const std::vector<float> x = clip(rate, 20, 120.0);
    std::vector<float> bad(4800, 0.1f);
    bad[100] = NAN;
    char err[256] = {0}, suffix[64], pin[8];
    bkp_instance *p = make("AAX");
    bkp_use_clips(p);
    auto analyze = [&](const std::vector<float> &a) {
        return bkp_clip_begin(p, rate, a.size(), err, sizeof err) == 0 && feed_clip(p, {a}, a.size()) == (long)a.size() &&
               bkp_clip_end(p, "AudioSuite Analyze", nullptr, err, sizeof err) == 0;
    };
    CHECK(analyze(x), "the first clip: %s", err);
    CHECK(bkp_clip_name_suffix(p, suffix, sizeof suffix) == 0, "a clip just read has no name ending");

    uint8_t blob[BKP_STATE_CAP];
    const size_t len = bkp_state_save(p, blob, sizeof blob);
    bkp_instance *q = make("AAX");
    bkp_use_clips(q);
    CHECK(len > 0 && bkp_state_load(q, blob, len, err, sizeof err) == 0, "state: %s", err);
    CHECK(bkp_clip_name_suffix(q, suffix, sizeof suffix) == -1, "a reopened session names a clip it never read: '%s'", suffix);
    bkp_destroy(q);

    CHECK(bkp_set_pin(p, "Ebm") == 0 && bkp_set_tempo_mult(p, 1) == 0, "set key and x2");
    CHECK(analyze(x), "the second clip: %s", err);
    CHECK(bkp_pin(p, pin, sizeof pin)[0] == 0, "the next clip kept the set key %s", pin);
    CHECK(bkp_tempo_mult(p) == 0, "the next clip kept the tempo factor %d", bkp_tempo_mult(p));

    double whole = 0;
    CHECK(analyze(x) && bkp_bpm_in_use(p, &whole) == 0 && bkp_set_tempo_mult(p, -1) == 0, "the third clip: %s", err);
    char half[16];
    snprintf(half, sizeof half, "%.0f", whole / 2.0);
    CHECK(bkp_clip_name_suffix(p, suffix, sizeof suffix) == 0 && std::string(suffix).rfind(half, 0) == 0,
          "/2 pressed after Analyze is not in the name: '%s', want %s", suffix, half);
    bkp_clip_rendered(p);
    CHECK(bkp_clip_name_suffix(p, suffix, sizeof suffix) == -1, "a render without a new Analyze is named '%s'", suffix);

    bk_reading other{};
    CHECK(analyze(x), "the fourth clip: %s", err);
    uint8_t own[BKP_STATE_CAP];
    const size_t own_len = bkp_state_save(p, own, sizeof own);
    CHECK(own_len > 0 && bkp_state_load(p, own, own_len, err, sizeof err) == 0, "its own state: %s", err);
    CHECK(bkp_clip_name_suffix(p, suffix, sizeof suffix) == 0, "the host handing the clip's own state back took its name away");
    bk_snapshot shown;
    bkp_snapshot(p, &shown);
    other = shown.reading;
    other.bpm = other.bpm_exact = 93.0;
    CHECK(bkp_set_reading(p, &other, "another song.wav", "a file") == 0, "import");
    CHECK(bkp_clip_name_suffix(p, suffix, sizeof suffix) == -1, "an imported file named the clip '%s'", suffix);

    bkp_instance *preset = make("AAX");
    bkp_use_clips(preset);
    CHECK(bkp_set_reading(preset, &other, "another song.wav", "a file") == 0, "preset reading");
    uint8_t saved[BKP_STATE_CAP];
    const size_t saved_len = bkp_state_save(preset, saved, sizeof saved);
    bkp_destroy(preset);
    CHECK(analyze(x) && saved_len > 0 && bkp_state_load(p, saved, saved_len, err, sizeof err) == 0, "preset: %s", err);
    CHECK(bkp_clip_name_suffix(p, suffix, sizeof suffix) == -1, "a preset named the clip '%s'", suffix);

    CHECK(!analyze(bad), "a clip of NaN was read");
    CHECK(bkp_clip_name_suffix(p, suffix, sizeof suffix) == -1, "a clip that was not read is named '%s'", suffix);
    bkp_destroy(p);
}

void test_clip_short() {
    printf("== a selection too short for a tempo: a key, no BPM, and the key alone names the clip\n");
    const double rate = 48000.0;
    const std::vector<float> x = clip(rate, 8, 120.0);
    char err[256] = {0}, suffix[64], key[8];
    bkp_instance *p = make("AAX");
    bkp_use_clips(p);
    size_t mark = log_mark();
    bk_reading r{};
    CHECK(bkp_clip_begin(p, rate, x.size(), err, sizeof err) == 0 && feed_clip(p, {x}, x.size()) == (long)x.size() &&
              bkp_clip_end(p, "AudioSuite Analyze", &r, err, sizeof err) == 0, "8 s clip: %s", err);
    CHECK(r.has_bpm == 0 && r.has_bpm_exact == 0, "an 8 s clip says it has a BPM (%d, %d, %.1f)", r.has_bpm, r.has_bpm_exact, r.bpm);
    CHECK(log_has_since(mark, "no BPM (the selection is too short for a tempo)"), "the log does not say why there is no BPM");
    double bpm = 0;
    CHECK(bkp_key_in_use(p, key, sizeof key) == 0 && !strcmp(key, "Am"), "the 8 s clip's key is '%s'", key);
    CHECK(bkp_bpm_in_use(p, &bpm) != 0, "an 8 s clip has a BPM in use: %.2f", bpm);
    CHECK(bkp_clip_name_suffix(p, suffix, sizeof suffix) == 0 && !strcmp(suffix, "Am"), "the clip name ending is '%s', want Am", suffix);
    bkp_destroy(p);
}

// ------------------------------------------------------------------ marker
void test_marker() {
    printf("== crash marker\n");
    char buf[1024];
    std::string dir = bk_log_path(buf, sizeof buf);
    dir = dir.substr(0, dir.rfind('/')) + "/running";
    mkdir(dir.c_str(), 0755);
    // a process that is surely gone: a child that exited and was reaped
    const pid_t kid = fork();
    if (kid == 0) _exit(0);
    int status = 0;
    waitpid(kid, &status, 0);
    const std::string dead = dir + "/" + std::to_string(kid) + "-AU";
    {
        std::ofstream f(dead);
        f << "host com.example.daw, Beat Key AU 0.0.0, loaded yesterday\n";
    }
    // a marker of a live process (our parent) must be left alone
    const std::string alive = dir + "/" + std::to_string(getppid()) + "-VST3";
    { std::ofstream f(alive); f << "host alive\n"; }
    const std::string ours = dir + "/" + std::to_string(getpid()) + "-MARK";

    size_t mark = log_mark();
    bkp_instance *p = make("MARK");
    CHECK(log_has_since(mark, "HOST DIED with Beat Key AU loaded: pid"), "the dead host was not reported");
    CHECK(log_has_since(mark, "host com.example.daw"), "the marker's details were not logged");
    CHECK(!exists(dead), "the dead marker is still there");
    CHECK(exists(alive), "a live process's marker was removed");
    CHECK(exists(ours), "no marker for this process while an instance is open");
    bkp_instance *q = make("MARK");
    bkp_destroy(p);
    CHECK(exists(ours), "the marker went with the first of two instances");
    mark = log_mark();
    bkp_destroy(q);
    CHECK(!exists(ours), "the marker is still there after the last instance closed");
    CHECK(!log_has_since(mark, "HOST DIED"), "a clean close was reported as a death");
    unlink(alive.c_str());
}

}  // namespace

// ------------------------------------------------------------------ midi
namespace {

// A test table (the real one is the face's, checked by vst3_harness and face_test): key k = k, k+1, k+2 + 40.
void table(uint8_t t[BKP_MIDI_KEYS][BKP_MIDI_NOTES]) {
    memset(t, 0, sizeof(uint8_t) * BKP_MIDI_KEYS * BKP_MIDI_NOTES);
    for (int k = 0; k < BKP_MIDI_KEYS; k++)
        for (int i = 0; i < 3; i++) t[k][i] = (uint8_t)(40 + k + i);
}

// The events of one block, after an audio block went through.
int block(bkp_instance *p, int takes, bkp_midi_event *ev) {
    std::vector<float> x(256, 0.0f);
    const void *in[1] = {x.data()};
    void *out[1] = {x.data()};
    bkp_process(p, in, 1, out, 1, 256, 0);
    return bkp_midi_process(p, takes, ev);
}

bool is_chord(const bkp_midi_event *ev, int n, int at, uint8_t status, int key, uint8_t vel) {
    if (at + 3 > n) return false;
    for (int i = 0; i < 3; i++) {
        const bkp_midi_event &e = ev[at + i];
        if (e.offset != 0 || e.status != status || e.note != 40 + key + i || e.velocity != vel) return false;
    }
    return true;
}

std::atomic<int> g_hooked{0};
void count_hook() { g_hooked.fetch_add(1); }

bool wait_hook(int past) {
    for (int i = 0; i < 200; i++) {
        if (g_hooked.load() > past) return true;
        sleep_ms(5);
    }
    return false;
}

void test_faces() {
    printf("== the face follows changes: a signal for each change kind, nothing when idle, nothing on the audio thread but atomics\n");
    bkp_set_change_hook(count_hook);
    bkp_instance *p = make("VST3");
    CHECK(bkp_prepare(p, 44100) == 0, "prepare");
    sleep_ms(50);

    uint64_t c = bkp_changes(p);
    int h = g_hooked.load();
    CHECK(bkp_set_pin(p, "C") == 0 && bkp_changes(p) > c, "a pin did not count as a change");
    sleep_ms(50);
    CHECK(g_hooked.load() == h, "an unwatched instance woke the change thread");

    CHECK(bkp_watch(p, 1) == 0, "watch refused");
    struct Kind { const char *name; std::function<void()> act; };
    bk_reading r{};
    snprintf(r.keys[0].name, sizeof r.keys[0].name, "Ebm");
    snprintf(r.keys[1].name, sizeof r.keys[1].name, "F#");
    snprintf(r.keys[2].name, sizeof r.keys[2].name, "C");
    r.has_bpm = 1;
    r.bpm = 93;
    uint8_t blob[BKP_STATE_CAP];
    char err[256] = {0};
    const std::vector<Kind> kinds = {
        {"unpin", [&] { bkp_set_pin(p, nullptr); }},
        {"pin", [&] { bkp_set_pin(p, "Am"); }},
        {"x2", [&] { bkp_set_tempo_mult(p, 1); }},
        {"bypass on", [&] { bkp_set_bypass(p, 1); }},
        {"bypass off", [&] { bkp_set_bypass(p, 0); }},
        {"host tempo", [&] { bkp_set_host_tempo(p, 120); }},
        {"host tempo moves", [&] { bkp_set_host_tempo(p, 121.5); }},
        {"host tempo unknown", [&] { bkp_set_host_tempo(p, NAN); }},
        {"a given reading", [&] { bkp_set_reading(p, &r, "beat.wav", "IMPORT AUDIO"); }},
        {"new song", [&] { bkp_new_song(p); }},
        {"state restored", [&] { const size_t n = bkp_state_save(p, blob, sizeof blob); bkp_state_load(p, blob, n, err, sizeof err); }},
        {"a new rate", [&] { bkp_prepare(p, 48000); }},
        {"closed (bkp_changed)", [&] { bkp_changed(p); }},
    };
    for (const Kind &k : kinds) {
        c = bkp_changes(p);
        h = g_hooked.load();
        k.act();
        CHECK(bkp_changes(p) > c, "%s: no change counted", k.name);
        CHECK(wait_hook(h), "%s: the change thread was not woken", k.name);
    }
    bkp_set_pin(p, "Am");
    bkp_set_tempo_mult(p, 1);
    sleep_ms(30);
    const std::vector<Kind> same = {
        {"the same pin", [&] { bkp_set_pin(p, "Am"); }},
        {"the same x2", [&] { bkp_set_tempo_mult(p, 1); }},
        {"the same bypass", [&] { bkp_set_bypass(p, 0); }},
        {"the same host tempo", [&] { bkp_set_host_tempo(p, 0); }},
        {"the same rate", [&] { bkp_prepare(p, 48000); }},
    };
    for (const Kind &k : same) {
        c = bkp_changes(p);
        k.act();
        CHECK(bkp_changes(p) == c, "%s counted as a change", k.name);
    }
    bkp_set_pin(p, nullptr);
    bkp_set_tempo_mult(p, 0);
    bkp_new_song(p);

    c = bkp_changes(p);
    h = g_hooked.load();
    feed(p, clip(48000, 16.0, 120), 48000);
    CHECK(wait_readings(p, 1), "no reading at 48 kHz");
    CHECK(bkp_changes(p) > c && g_hooked.load() > h, "a new reading from the core did not reach the face");

    std::vector<float> quiet(48000 * 6, 0.0f);
    feed(p, quiet, 48000);
    bk_snapshot s0;
    for (int i = 0; i < 500; i++) {
        bkp_snapshot(p, &s0);
        if (s0.silent && s0.song_why == BK_SONG_SILENCE) break;
        sleep_ms(10);
    }
    sleep_ms(300);
    bkp_snapshot(p, &s0);
    c = bkp_changes(p);
    h = g_hooked.load();
    std::vector<float> more(48000 * 3, 0.0f);
    feed(p, more, 48000);
    sleep_ms(400);
    bk_snapshot s1;
    bkp_snapshot(p, &s1);
    CHECK(s0.silent && s1.seq >= s0.seq + 4, "the core did not keep publishing through the silence (seq %llu -> %llu)",
          (unsigned long long)s0.seq, (unsigned long long)s1.seq);
    CHECK(bkp_changes(p) == c && g_hooked.load() == h, "silence streaming woke the face: %llu changes, %d hooks",
          (unsigned long long)(bkp_changes(p) - c), g_hooked.load() - h);
    printf("  silence streaming: the core published %llu snapshots, the face was woken %d times\n", (unsigned long long)(s1.seq - s0.seq),
           g_hooked.load() - h);
    sleep_ms(1000);
    CHECK(bkp_changes(p) == c && g_hooked.load() == h, "an idle instance woke the face");

    std::vector<float> l(512), o(512);
    const void *in[2] = {l.data(), l.data()};
    void *out[2] = {o.data(), o.data()};
    long mallocs = 0, locks = 0;
    h = g_hooked.load();
    c = bkp_changes(p);
    for (int i = 0; i < 64; i++) {
        tw_arm();
        bkp_process(p, in, 2, out, 2, 512, 0);
        bkp_set_bypass(p, i & 1);
        bkp_set_host_tempo(p, 100.0 + i);
        tw_disarm();
        mallocs += tw_mallocs();
        locks += tw_locks();
        sleep_ms(2);
    }
    CHECK(mallocs == 0 && locks == 0, "signalling from the audio thread allocated %ld / locked %ld times", mallocs, locks);
    CHECK(bkp_changes(p) >= c + 127 && wait_hook(h), "the audio thread's changes did not wake the face");
    printf("  audio thread: %llu changes signalled, the change thread ran the hook %d times (coalesced), 0 allocations, 0 locks\n",
           (unsigned long long)(bkp_changes(p) - c), g_hooked.load() - h);

    sleep_ms(50);
    bkp_changes_taken();
    bkp_set_bypass(p, !bkp_bypass(p));
    sleep_ms(600);
    const double late = bkp_changes_taken();
    CHECK(late >= 550 && late < 5000, "a change left waiting 600 ms measured %.0f ms", late);
    CHECK(bkp_changes_taken() == 0.0, "the wait was not reset once taken");

    CHECK(bkp_watch(p, 0) == 0, "unwatch refused");
    const size_t mark = log_mark();
    CHECK(bkp_watch(p, 0) == -1 && log_has_since(mark, "ERROR face: a face stopped watching more often than it started"),
          "an extra unwatch was not refused and logged");
    h = g_hooked.load();
    bkp_set_bypass(p, 0);
    sleep_ms(50);
    CHECK(g_hooked.load() == h, "an unwatched instance woke the change thread");
    bkp_watch(p, 1);
    bkp_destroy(p);

    bkp_instance *a = make("AAX");
    bkp_use_clips(a);
    CHECK(bkp_watch(a, 1) == 0, "clip watch");
    const std::vector<float> x = clip(44100, 12.0, 120);
    const float *one[1] = {x.data()};
    CHECK(bkp_clip_begin(a, 44100, x.size(), err, sizeof err) == 0 && bkp_clip_add(a, one, 1, (uint32_t)x.size()) == (long)x.size(), "clip: %s", err);
    c = bkp_changes(a);
    h = g_hooked.load();
    std::atomic<bool> saw_busy{false};
    std::thread watcher([&] {
        for (int i = 0; i < 4000 && !saw_busy; i++) {
            if (bkp_clip_state(a) == 2 && bkp_changes(a) > c) saw_busy = true;
            std::this_thread::sleep_for(std::chrono::microseconds(250));
        }
    });
    CHECK(bkp_clip_end(a, "AudioSuite Analyze", nullptr, err, sizeof err) == 0, "clip end: %s", err);
    watcher.join();
    CHECK(saw_busy, "the clip's analysis start was not a change while it ran");
    CHECK(bkp_changes(a) >= c + 3 && wait_hook(h), "an AudioSuite analysis did not wake the face (%llu changes)", (unsigned long long)(bkp_changes(a) - c));
    bkp_destroy(a);

    bkp_instance *q = make("VST3");
    CHECK(bkp_watch(q, 1) == 0, "ruling watch");
    CHECK(bkp_set_reading(q, &r, "beat.wav", "IMPORT AUDIO") == 0, "ruling: the given reading was refused");
    c = bkp_changes(q);
    h = g_hooked.load();
    CHECK(bkp_set_ruled_out(q, 1u << 0) == 0, "ruling a key out was refused");
    CHECK(bkp_changes(q) > c && wait_hook(h), "ruling a key out did not wake the face");
    c = bkp_changes(q);
    CHECK(bkp_set_ruled_out(q, 1u << 0) == 0 && bkp_changes(q) == c, "the same ruling counted as a change");
    h = g_hooked.load();
    CHECK(bkp_set_ruled_out(q, 0) == 0, "bringing the keys back was refused");
    CHECK(bkp_changes(q) > c && wait_hook(h), "bringing the keys back did not wake the face");
    bkp_destroy(q);

    bkp_instance *m = make("VST3-MIDI");
    uint8_t notes[BKP_MIDI_KEYS][BKP_MIDI_NOTES] = {};
    for (int k = 0; k < BKP_MIDI_KEYS; k++) notes[k][0] = (uint8_t)(48 + k / 2);
    CHECK(bkp_midi_enable(m, notes, 1, 96) == 0 && bkp_prepare(m, 44100) == 0, "midi instance");
    CHECK(bkp_watch(m, 1) == 0, "midi watch");
    bkp_midi_event ev[BKP_MIDI_EVENTS];
    mallocs = locks = 0;
    c = bkp_changes(m);
    h = g_hooked.load();
    tw_arm();
    bkp_midi_process(m, 0, ev);
    tw_disarm();
    mallocs += tw_mallocs();
    locks += tw_locks();
    CHECK(bkp_changes(m) > c && wait_hook(h), "the MIDI route did not wake the face");
    bkp_set_pin(m, "G");
    c = bkp_changes(m);
    h = g_hooked.load();
    tw_arm();
    const int sent = bkp_midi_process(m, 1, ev);
    const uint64_t after_on = bkp_changes(m);
    const int again = bkp_midi_process(m, 1, ev);
    tw_disarm();
    mallocs += tw_mallocs();
    locks += tw_locks();
    CHECK(sent == 1 && after_on > c && wait_hook(h), "the chord going out did not wake the face");
    CHECK(again == 0 && bkp_changes(m) == after_on, "a block with nothing new counted as a change");
    CHECK(mallocs == 0 && locks == 0, "the MIDI path's signal allocated %ld / locked %ld times", mallocs, locks);
    bkp_destroy(m);
    bkp_set_change_hook(nullptr);
}

void test_given() {
    printf("== a reading given to the instance (IMPORT AUDIO, ANALYZE SELECTION): shown over the live one until New Song\n");
    bk_reading r{};
    snprintf(r.keys[0].name, sizeof r.keys[0].name, "Ebm");
    snprintf(r.keys[1].name, sizeof r.keys[1].name, "F#");
    snprintf(r.keys[2].name, sizeof r.keys[2].name, "C");
    r.keys[0].percent = 81;
    r.has_bpm = 1;
    r.bpm = 93;
    r.has_bpm_exact = 1;
    r.bpm_exact = 93.02;
    bkp_instance *p = make("VST3");
    CHECK(bkp_prepare(p, 44100) == 0, "prepare");
    feed(p, clip(44100, 16.0, 120), 44100);
    CHECK(wait_readings(p, 1), "no live reading");
    char key[8], name[64];
    double bpm = 0;
    bkp_key_in_use(p, key, sizeof key);
    CHECK(!strcmp(key, "Am"), "the live key is %s", key);
    CHECK(bkp_reading_name(p, name, sizeof name)[0] == 0, "a live reading has a file name: %s", name);
    CHECK(bkp_set_reading(p, &r, "beat.wav", "IMPORT AUDIO") == 0, "the reading was refused");
    CHECK(!strcmp(bkp_reading_name(p, name, sizeof name), "beat.wav"), "the reading's name is '%s'", name);
    bkp_key_in_use(p, key, sizeof key);
    CHECK(!strcmp(key, "Ebm") && bkp_bpm_in_use(p, &bpm) == 0 && std::fabs(bpm - 93.02) < 1e-9, "in use: %s %.2f", key, bpm);
    feed(p, clip(44100, 8.0, 120), 44100);
    bk_snapshot s;
    bkp_snapshot(p, &s);
    CHECK(s.has_reading && !strcmp(s.reading.keys[0].name, "Ebm") && s.reading_song == s.song, "playback replaced the given reading (%s)", s.reading.keys[0].name);
    uint8_t notes[BKP_MIDI_KEYS][BKP_MIDI_NOTES] = {};
    for (int k = 0; k < BKP_MIDI_KEYS; k++) notes[k][0] = (uint8_t)k;
    CHECK(bkp_midi_enable(p, notes, 1, 96) == 0, "midi enable");
    bkp_midi_event ev[BKP_MIDI_EVENTS];
    CHECK(bkp_midi_process(p, 1, ev) == 1 && ev[0].note == bk_key_index("Ebm"), "the notes are not the given key's");
    uint8_t blob[BKP_STATE_CAP];
    char err[256];
    const size_t len = bkp_state_save(p, blob, sizeof blob);
    bkp_instance *q = make("AAX");
    CHECK(len > 0 && bkp_state_load(q, blob, len, err, sizeof err) == 0, "state: %s", err);
    bkp_key_in_use(q, key, sizeof key);
    CHECK(!strcmp(key, "Ebm"), "the session came back as %s", key);
    bkp_destroy(q);

    bk_reading bad = r;
    snprintf(bad.keys[1].name, sizeof bad.keys[1].name, "H");
    CHECK(bkp_set_reading(p, &bad, "x", "t") == -1, "a key that is not a key was taken");
    bad = r;
    bad.bpm = NAN;
    CHECK(bkp_set_reading(p, &bad, "x", "t") == -1, "a BPM that is not a number was taken");
    CHECK(bkp_set_reading(p, nullptr, "x", "t") == -1, "no reading was taken");
    CHECK(!strcmp(bkp_reading_name(p, name, sizeof name), "beat.wav"), "a refused reading replaced the name: '%s'", name);

    {
        bk_reading g = r;
        const int lead[3] = {bk_key_index("Ebm"), bk_key_index("F#"), bk_key_index("C")};
        bool used[24] = {};
        int at = 0;
        g.has_ranking = 1;
        for (int i = 0; i < 3; i++) { g.rank[at++] = (int8_t)lead[i]; used[lead[i]] = true; }
        for (int k = 0; k < 24; k++)
            if (!used[k]) g.rank[at++] = (int8_t)k;
        for (int i = 0; i < 24; i++) g.share[i] = i == 0 ? 80.0 : 20.0 / 23;
        CHECK(bkp_set_reading(p, &g, "ranked.wav", "IMPORT AUDIO") == 0, "the ranked reading was refused");
        CHECK(bkp_set_ruled_out(p, 1u << lead[0]) == 0, "ruling a given reading's key out was refused");
        bkp_key_in_use(p, key, sizeof key);
        CHECK(!strcmp(key, "F#"), "the given reading's key with Ebm ruled out is %s", key);
        const int moved_events = bkp_midi_process(p, 1, ev);
        CHECK(moved_events == 2 && ev[0].status == 0x80 && ev[1].status == 0x90 && ev[1].note == bk_key_index("F#"),
              "the notes did not follow the ruling (%d events)", moved_events);
        CHECK(bkp_set_ruled_out(p, 0) == 0, "bringing the keys back was refused");
        bkp_key_in_use(p, key, sizeof key);
        CHECK(!strcmp(key, "Ebm"), "the keys came back as %s", key);
    }

    bkp_new_song(p);
    CHECK(bkp_reading_name(p, name, sizeof name)[0] == 0, "New Song kept the file");
    CHECK(bkp_key_in_use(p, key, sizeof key) != 0, "New Song kept the key %s", key);
    CHECK(bkp_bpm_in_use(p, &bpm) != 0, "New Song kept the BPM %.2f", bpm);
    feed(p, clip(44100, 16.0, 120), 44100);
    bkp_key_in_use(p, key, sizeof key);
    CHECK(!strcmp(key, "Am"), "listening did not come back after New Song: %s", key);
    bkp_destroy(p);

    bkp_instance *c = make("AAX");
    bkp_use_clips(c);
    CHECK(bkp_set_reading(c, &r, "beat.wav", "IMPORT AUDIO") == 0 && bkp_key_in_use(c, key, sizeof key) == 0 && !strcmp(key, "Ebm"), "AudioSuite: %s", key);
    const std::vector<float> l = clip(44100, 20, 120.0);
    const float *one[1] = {l.data()};
    CHECK(bkp_clip_begin(c, 44100, l.size(), err, sizeof err) == 0 && bkp_clip_add(c, one, 1, (uint32_t)l.size()) == (long)l.size(), "clip: %s", err);
    CHECK(bkp_clip_end(c, "AudioSuite Analyze", nullptr, err, sizeof err) == 0, "clip end: %s", err);
    bkp_key_in_use(c, key, sizeof key);
    CHECK(!strcmp(key, "Am") && bkp_reading_name(c, name, sizeof name)[0] == 0, "Analyze after an import shows %s from '%s'", key, name);
    bkp_destroy(c);
}

void test_new_song() {
    printf("== New Song: the old song's key and BPM, the set key and x2 are gone at once\n");
    bkp_instance *p = make("TEST-MIDI");
    uint8_t t[BKP_MIDI_KEYS][BKP_MIDI_NOTES];
    table(t);
    bkp_midi_event ev[BKP_MIDI_EVENTS];
    CHECK(bkp_prepare(p, 44100) == 0 && bkp_midi_enable(p, t, 3, 90) == 0, "instance");
    feed(p, clip(44100, 16.0, 120), 44100);
    CHECK(wait_bpm(p), "no reading with a BPM");
    CHECK(bkp_midi_process(p, 1, ev) == 3, "no chord before New Song");
    CHECK(bkp_set_pin(p, "Ebm") == 0 && bkp_set_tempo_mult(p, 1) == 0, "set key and x2");
    CHECK(bkp_midi_process(p, 1, ev) == 6, "the set key's chord did not go out");

    bkp_new_song(p);
    char key[8], pin[8];
    double bpm = 0;
    bk_snapshot s;
    const int offs = bkp_midi_process(p, 1, ev);
    CHECK(offs == 3 && ev[0].status == 0x80 && bkp_midi_sounding(p) == -1, "the chord was not ended at New Song (%d events)", offs);
    bkp_snapshot(p, &s);
    CHECK(!s.has_reading, "the old reading is still there right after New Song");
    CHECK(bkp_pin(p, pin, sizeof pin)[0] == 0, "New Song kept the set key %s", pin);
    CHECK(bkp_tempo_mult(p) == 0, "New Song kept the tempo factor %d", bkp_tempo_mult(p));
    sleep_ms(300);
    CHECK(bkp_key_in_use(p, key, sizeof key) != 0, "the old key %s came back after New Song", key);
    CHECK(bkp_bpm_in_use(p, &bpm) != 0, "the old BPM %.2f came back after New Song", bpm);
    CHECK(bkp_midi_process(p, 1, ev) == 0 && bkp_midi_sounding(p) == -1, "a chord came back after New Song");

    uint8_t blob[BKP_STATE_CAP];
    char err[256] = {0};
    const size_t len = bkp_state_save(p, blob, sizeof blob);
    bkp_instance *q = make("TEST");
    CHECK(len > 0 && bkp_state_load(q, blob, len, err, sizeof err) == 0, "state: %s", err);
    bkp_snapshot(q, &s);
    CHECK(!s.has_reading && bkp_key_in_use(q, key, sizeof key) != 0 && bkp_tempo_mult(q) == 0, "the session saved the old song");
    bkp_destroy(q);
    bkp_destroy(p);
}

}  // namespace

void test_midi() {
    printf("== the MIDI variant's notes\n");
    uint8_t t[BKP_MIDI_KEYS][BKP_MIDI_NOTES];
    table(t);
    bkp_midi_event ev[BKP_MIDI_EVENTS];
    bkp_instance *p = make("TEST-MIDI");
    CHECK(bkp_prepare(p, 44100) == 0, "prepare failed");
    CHECK(!bkp_midi(p) && bkp_midi_process(p, 1, ev) == 0 && bkp_midi_route(p) == 0, "a plain instance made MIDI");

    size_t mark = log_mark();
    CHECK(bkp_midi_enable(p, t, 0, 96) == -1, "0 notes a chord accepted");
    CHECK(bkp_midi_enable(p, t, BKP_MIDI_NOTES + 1, 96) == -1, "too many notes accepted");
    CHECK(bkp_midi_enable(p, t, 3, 0) == -1 && bkp_midi_enable(p, t, 3, 128) == -1, "velocity 0 / 128 accepted");
    CHECK(bkp_midi_enable(p, nullptr, 3, 96) == -1, "no table accepted");
    {
        uint8_t bad[BKP_MIDI_KEYS][BKP_MIDI_NOTES];
        table(bad);
        bad[5][1] = 200;
        CHECK(bkp_midi_enable(p, bad, 3, 96) == -1, "note 200 accepted");
    }
    CHECK(log_has_since(mark, "REFUSED: MIDI enable") && log_has_since(mark, "note 2 is 200"), "no refusal lines");
    CHECK(!bkp_midi(p), "a refused enable left the instance MIDI");
    mark = log_mark();
    CHECK(bkp_midi_enable(p, t, 3, 90) == 0 && bkp_midi(p), "enable");
    CHECK(log_has_since(mark, "MIDI variant: the key in use goes out as notes on channel 1 (3 a chord, velocity 90; C = 40 41 42, Cm = 41 42 43)"),
          "no enable line");
    CHECK(bkp_midi_enable(p, t, 3, 90) == -1, "enabled twice");

    // a host that takes no MIDI: nothing, and the face is told
    bkp_set_pin(p, "Am");
    const int am = bk_key_index("Am"), c = bk_key_index("C");
    CHECK(block(p, 0, ev) == 0 && bkp_midi_route(p) == 2 && bkp_midi_sounding(p) == -1, "events or a held chord with no MIDI output");
    mark = log_mark();
    bkp_midi_log_route(p);
    bkp_midi_log_route(p);
    CHECK(log_has_since(mark, "MIDI out: the host gives Beat Key no MIDI output"), "no route line");

    // the pin's chord; nothing more while it stays; a change = offs then ons; bypass = offs
    int n = block(p, 1, ev);
    CHECK(n == 3 && is_chord(ev, n, 0, 0x90, am, 90) && bkp_midi_route(p) == 1 && bkp_midi_sounding(p) == am, "Am on: %d events", n);
    CHECK(block(p, 1, ev) == 0, "the same chord sent again");
    bkp_set_pin(p, "C");
    n = block(p, 1, ev);
    CHECK(n == 6 && is_chord(ev, n, 0, 0x80, am, 0) && is_chord(ev, n, 3, 0x90, c, 90) && bkp_midi_sounding(p) == c, "Am -> C: %d events", n);
    bkp_set_bypass(p, 1);
    n = block(p, 1, ev);
    CHECK(n == 3 && is_chord(ev, n, 0, 0x80, c, 0) && bkp_midi_sounding(p) == -1, "bypass: %d events", n);
    CHECK(block(p, 1, ev) == 0, "events while bypassed");
    bkp_set_bypass(p, 0);
    n = block(p, 1, ev);
    CHECK(n == 3 && is_chord(ev, n, 0, 0x90, c, 90), "after bypass: %d events", n);
    // the host stops taking MIDI, then takes it again: the chord starts again (nothing was held meanwhile)
    CHECK(block(p, 0, ev) == 0 && bkp_midi_sounding(p) == -1, "a chord held with nowhere to send it");
    n = block(p, 1, ev);
    CHECK(n == 3 && is_chord(ev, n, 0, 0x90, c, 90), "back: %d events", n);
    bkp_set_pin(p, nullptr);   // no pin, nothing heard yet (silence fed so far): offs
    n = block(p, 1, ev);
    CHECK(n == 3 && is_chord(ev, n, 0, 0x80, c, 0) && bkp_midi_sounding(p) == -1, "unpinned, no key: %d events", n);

    // a real reading: the chord is the key bkp_key_in_use names (the one rule for both)
    feed(p, clip(44100, 10.0, 120), 44100);
    CHECK(wait_readings(p, 3), "no reading after 10 s of audio");
    char key[8];
    CHECK(bkp_key_in_use(p, key, sizeof key) == 0, "no key in use after a reading");
    n = bkp_midi_process(p, 1, ev);
    const int k = bk_key_index(key);
    CHECK(k >= 0 && n == 3 && is_chord(ev, n, 0, 0x90, k, 90) && bkp_midi_sounding(p) == k, "reading %s: %d events, sounding %d", key, n,
          bkp_midi_sounding(p));

    // the path under the tripwire (live analyzer with a reading, pin changes between blocks)
    long mallocs = 0, locks = 0;
    const char *pins[] = {"", "F#m", "F#m", "Bb", "", "Eb"};
    std::vector<float> x(512, 0.0f);
    for (const char *pin : pins) {
        bkp_set_pin(p, pin);
        const void *in[1] = {x.data()};
        void *out[1] = {x.data()};
        tw_arm();
        bkp_process(p, in, 1, out, 1, 512, 0);
        (void)bkp_midi_process(p, 1, ev);
        (void)bkp_midi_route(p);
        (void)bkp_midi_sounding(p);
        tw_disarm();
        mallocs += tw_mallocs();
        locks += tw_locks();
    }
    CHECK(mallocs == 0 && locks == 0, "the MIDI path allocated %ld / locked %ld times", mallocs, locks);
    CHECK(bkp_midi_sounding(p) == bk_key_index("Eb"), "last pin's chord not held: %d", bkp_midi_sounding(p));

    mark = log_mark();
    bkp_midi_log_route(p);
    CHECK(log_has_since(mark, "MIDI out: the host takes MIDI from Beat Key"), "no route line for 'takes'");
    mark = log_mark();
    bkp_destroy(p);
    CHECK(log_has_since(mark, "chord changes sent; route at close: the host takes MIDI"), "no MIDI close line");

    // a whole-clip reading is the held one: the audio thread's chord follows it (set_held is its one writer)
    bkp_instance *q = make("TEST-MIDI");
    CHECK(bkp_prepare(q, 48000) == 0 && bkp_midi_enable(q, t, 3, 90) == 0, "clip MIDI instance");
    bkp_use_clips(q);
    const double rate = 48000.0;
    const size_t frames = (size_t)(rate * 20);
    const std::vector<float> m = clip(rate, 20, 120.0);
    char err[256] = {0};
    bk_reading got{};
    CHECK(bkp_clip_begin(q, rate, frames, err, sizeof err) == 0 && feed_clip(q, {m}, frames) == (long)frames &&
              bkp_clip_end(q, "AudioSuite Analyze", &got, err, sizeof err) == 0, "clip read refused: %s", err);
    const int ck = bk_key_index(got.keys[0].name);
    n = bkp_midi_process(q, 1, ev);
    CHECK(ck >= 0 && n == 3 && is_chord(ev, n, 0, 0x90, ck, 90), "after a clip read as %s: %d events, sounding %d", got.keys[0].name, n,
          bkp_midi_sounding(q));
    bkp_destroy(q);
}

// plugin F9: the AAX shim's size/get pairing (AAX_IACFEffectParameters.h: every GetChunkSize corresponds to the
// following GetChunk).  BeatKeyAaxChunk is the shim's one owner of it; the AAX SDK is not needed to drive it.
void test_aax_chunk() {
    printf("== AAX chunk: one GetChunkSize, one GetChunk, on every save\n");
    bkp_instance *a = make("TEST");
    BeatKeyAaxChunk c;
    const uint8_t *bytes = nullptr;
    size_t n = 0;
    CHECK(!c.take(&bytes, &n), "a GetChunk with no GetChunkSize before it served bytes");
    bkp_set_pin(a, "Ebm");
    const size_t first = c.stage(a);
    CHECK(first > 0, "the first save staged nothing");
    CHECK(c.take(&bytes, &n) && n == first && bytes != nullptr, "the paired GetChunk did not get the staged %zu bytes", first);
    const std::vector<uint8_t> saved1(bytes, bytes + n);
    CHECK(saved1 == save(a), "the first save is not the state");
    // the bug: a second GetChunk with no fresh GetChunkSize served the first save's bytes as success
    CHECK(!c.take(&bytes, &n), "a second GetChunk without its GetChunkSize was served the old bytes");
    // the next save: the state changed, a fresh pair carries the new state, never the old one
    bkp_set_pin(a, "C");
    const size_t second = c.stage(a);
    CHECK(second > 0 && c.take(&bytes, &n) && n == second, "the second pair failed");
    const std::vector<uint8_t> saved2(bytes, bytes + n);
    CHECK(saved2 == save(a) && saved2 != saved1, "the second save does not carry the new pin");
    CHECK(!c.take(&bytes, &n), "the second pair was served twice");
    bkp_destroy(a);
}

int main(int argc, char **argv) {
    if (argc < 3) {
        fprintf(stderr, "usage: bkp_test <weights.bkw> <scratch folder> [fail|passthru|tripwire|live|state|marker|clip|midi|given|faces ...]\n");
        return 2;
    }
    g_weights = argv[1];
    g_scratch = argv[2];
    const char *ld = getenv("BEATKEY_LOG_DIR");
    if (!ld || std::string(ld).find(g_scratch) != 0) {
        fprintf(stderr, "bkp_test: REFUSED: BEATKEY_LOG_DIR must point inside the scratch folder\n");
        return 2;
    }
    auto want = [&](const char *name) {
        if (argc == 3) return true;
        for (int i = 3; i < argc; i++) if (strcmp(argv[i], name) == 0) return true;
        return false;
    };
    if (want("fail")) test_fail();
    if (want("passthru")) test_passthru();
    if (want("tripwire")) test_tripwire();
    if (want("live")) { test_live(); test_ruled_across_rate(); }
    if (want("state")) { test_state(); test_aax_chunk(); }
    if (want("marker")) test_marker();
    if (want("clip")) { test_clip(); test_clip_name(); test_clip_short(); }
    if (want("midi")) { test_midi(); test_new_song(); }
    if (want("given")) test_given();
    if (want("faces")) test_faces();
    printf("bkp_test: %d checks, %d failed\n", g_checks, g_failed);
    return g_failed ? 1 : 0;
}
