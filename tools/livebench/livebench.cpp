#include <cstdio>
#include <cstdlib>
#include <fstream>
#include <sstream>
#include <stdexcept>
#include <string>
#include <vector>

#include "../../core/include/beatkey.h"
#include "../../core/src/live.h"

namespace {

std::vector<float> read_pcm(const std::string &path) {
    std::ifstream f(path, std::ios::binary | std::ios::ate);
    if (!f) throw std::runtime_error("cannot open " + path);
    const std::streamsize bytes = f.tellg();
    f.seekg(0);
    std::vector<float> x((size_t)bytes / sizeof(float));
    if (bytes && !f.read((char *)x.data(), bytes)) throw std::runtime_error("cannot read " + path);
    return x;
}

const char *grid_name(bk::Grid g) {
    switch (g) {
    case bk::Grid::Same: return "\"same\"";
    case bk::Grid::Phase: return "\"phase\"";
    case bk::Grid::Tempo: return "\"tempo\"";
    default: return "null";
    }
}

struct Clock {
    double t = 0;
    int song = -1;
};

void write(FILE *o, const Clock &c, const bk::LiveEvent &e) {
    switch (e.type) {
    case bk::LiveEvent::Reading: {
        const bk::LiveReading &r = e.reading;
        fprintf(o, "{\"ev\":\"reading\",\"t\":%.2f,\"song\":%d,\"key\":\"%s\",\"pct\":%ld,", c.t, c.song,
                r.keys[0].name.c_str(), (long)r.keys[0].percent);
        if (r.has_bpm) fprintf(o, "\"bpm\":%.1f,\"exact\":%.2f,", r.bpm, r.bpm_exact);
        else fprintf(o, "\"bpm\":null,\"exact\":null,");
        fprintf(o, "\"secs\":%.1f}\n", r.secs);
        break;
    }
    case bk::LiveEvent::Reset: fprintf(o, "{\"ev\":\"reset\",\"t\":%.2f,\"song\":%d}\n", c.t, c.song); break;
    case bk::LiveEvent::Silence: fprintf(o, "{\"ev\":\"silence\",\"t\":%.2f,\"song\":%d}\n", c.t, c.song); break;
    case bk::LiveEvent::Sound: fprintf(o, "{\"ev\":\"sound\",\"t\":%.2f,\"song\":%d}\n", c.t, c.song); break;
    case bk::LiveEvent::Boundary:
        fprintf(o, "{\"ev\":\"boundary\",\"t\":%.2f,\"song\":%d,\"disappeared\":%.3f,\"harmonic\":%.3f,\"grid\":%s,\"bpm_ref\":%.2f}\n",
                c.t, c.song, e.scores.disappeared, e.scores.harmonic, grid_name(e.scores.grid), e.scores.bpm_ref);
        break;
    }
}

}  // namespace

int main(int argc, char **argv) {
    if (argc != 5) {
        fprintf(stderr, "usage: livebench <weights.bkw> <songs.tsv> <pcm folder> <out.jsonl>\n");
        return 2;
    }
    char err[512];
    if (bk_load_weights(argv[1], err, sizeof err) != BK_OK) {
        fprintf(stderr, "livebench: REFUSED: %s\n", err);
        return 1;
    }
    const double gaps[4] = {0.0, 1.5, 3.5, 5.0};
    const double rate = 44100.0;
    FILE *o = fopen(argv[4], "w");
    if (!o) {
        fprintf(stderr, "livebench: cannot write %s\n", argv[4]);
        return 1;
    }
    std::ifstream songs(argv[2]);
    std::vector<std::string> ids;
    for (std::string line; std::getline(songs, line);)
        if (!line.empty()) ids.push_back(line.substr(0, line.find('\t')));
    if (ids.empty()) {
        fprintf(stderr, "livebench: no songs in %s\n", argv[2]);
        return 1;
    }
    bk::LiveAnalyzer live(rate);
    const size_t chunk = bk::LiveAnalyzer::chunk_samples(rate);
    std::vector<float> stream, buf;
    std::vector<int> owner;
    for (size_t i = 0; i < ids.size(); i++) {
        const double gap = i ? gaps[(i - 1) % 4] : 0.0;
        stream.insert(stream.end(), (size_t)(gap * rate), 0.0f);
        owner.insert(owner.end(), (size_t)(gap * rate), -1);
        fprintf(o, "{\"ev\":\"song\",\"t\":%.2f,\"song\":%zu,\"id\":\"%s\",\"gap_before\":%.1f}\n",
                (double)stream.size() / rate, i, ids[i].c_str(), gap);
        const std::vector<float> x = read_pcm(std::string(argv[3]) + "/" + ids[i] + ".f32");
        stream.insert(stream.end(), x.begin(), x.end());
        owner.insert(owner.end(), x.size(), (int)i);
    }
    std::vector<bk::LiveEvent> events;
    Clock c;
    for (size_t start = 0; start < stream.size(); start += chunk) {
        const size_t n = std::min(chunk, stream.size() - start);
        live.push(stream.data() + start, n, events);
        c.t = (double)(start + n) / rate;
        c.song = owner[start + n - 1];
        for (const bk::LiveEvent &e : events) write(o, c, e);
        events.clear();
    }
    live.finish(events);
    for (const bk::LiveEvent &e : events) write(o, c, e);
    fclose(o);
    return 0;
}
