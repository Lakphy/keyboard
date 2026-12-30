// Offline counts for next-character and complete two-character continuations.
// One record per split. Shard by the newest Hanzi to bound peak memory.
#include <algorithm>
#include <array>
#include <cstdint>
#include <cstdio>
#include <fstream>
#include <iostream>
#include <string>
#include <unordered_map>
#include <unordered_set>
#include <vector>

namespace {
using U = std::uint32_t;
using K = std::uint64_t;
constexpr int shards = 24;
constexpr U bos = 0x3000;
struct Split {
    K suffix; // most recent scalar first (high bits)
    U pair;   // high half = first successor, low half = optional second
    U flags;
};
struct Counts { U seen = 0, final = 0, token = 0; };
struct Choice { U word; Counts hits; };
static_assert(sizeof(Split) == 16 && sizeof(Choice) == 16);
std::array<std::ofstream, shards> out;
std::unordered_set<U> vocabulary;
std::vector<U> span;
std::vector<bool> start;
std::uint64_t positions;

void emit() {
    K suffix = K(bos) << 48;
    for (size_t i = 1; i < span.size(); ++i) {
        suffix = (suffix >> 16) | (K(span[i-1]) << 48);
        bool last = i + 1 == span.size();
        bool penultimate = i + 2 == span.size();
        U pair = (span[i] << 16) | (last ? 0 : span[i+1]);
        bool firstBoundary = last || start[i+1];
        bool secondBoundary = !last && (penultimate || start[i+2]);
        U flags = last | (penultimate << 1) | ((start[i] && firstBoundary) << 2)
            | ((start[i] && !firstBoundary && secondBoundary) << 3);
        Split item{suffix, pair, flags};
        out[span[i-1] % shards].write(reinterpret_cast<const char*>(&item), sizeof item);
        ++positions;
    }
    span.clear();
    start.clear();
}

void read(std::string const& line, bool terms) {
    bool boundary = true;
    for (size_t i = 0; i < line.size(); ++i) {
        auto b = static_cast<unsigned char>(line[i]);
        if (b == ' ') { boundary = true; continue; }
        if (b >= 0xe4 && b <= 0xe9 && i + 2 < line.size()) {
            U scalar = ((b & 15) << 12) | ((line[i+1] & 63) << 6) | (line[i+2] & 63);
            i += 2;
            if (scalar >= 0x4e00 && scalar < 0xa000) {
                span.push_back(scalar);
                start.push_back(boundary);
                boundary = false;
                continue;
            }
        }
        if (!terms && !span.empty()) emit();
        boundary = true;
    }
    if (terms) {
        if (span.size() == 2) vocabulary.insert((span[0] << 16) | span[1]);
        span.clear();
        start.clear();
    } else emit();
}

void summarize(std::vector<Split>& all) {
    std::sort(all.begin(), all.end(), [](Split a, Split b) { return a.suffix < b.suffix; });
    std::unordered_map<U, Counts> values;
    std::vector<Choice> keep;
    for (int order = 1; order <= 4; ++order) {
        auto shift = (4-order) * 16;
        for (size_t j = 0, end; j < all.size(); j = end) {
            K prefix = all[j].suffix >> shift;
            end = j+1;
            while (end < all.size() && all[end].suffix >> shift == prefix) ++end;
            U total = static_cast<U>(end-j);
            if (!(prefix & 65535) || total < 15) continue;
            K key = 0;
            for (int k = 0; k < order; ++k, prefix >>= 16)
                key = (key << 16) | (prefix & 65535);
            values.clear();
            for (auto p = j; p < end; ++p) {
                auto item = all[p];
                auto& a = values[item.pair >> 16];
                ++a.seen;
                a.final += item.flags & 1;
                a.token += (item.flags >> 2) & 1;
                if ((item.pair & 65535) && vocabulary.count(item.pair)) {
                    auto& b = values[item.pair];
                    ++b.seen;
                    b.final += (item.flags >> 1) & 1;
                    b.token += (item.flags >> 3) & 1;
                }
            }
            keep.clear();
            for (auto& [word, hits] : values) {
                if (hits.seen < 3) continue;
                keep.push_back({word,hits});
            }
            if (keep.empty()) continue;
            std::sort(keep.begin(),keep.end(),[](auto a, auto b) {
                auto score = [](Counts c) { return c.seen + 4*c.final + c.token; };
                auto x = score(a.hits), y = score(b.hits);
                return x == y ? a.word < b.word : x > y;
            });
            U length = std::min<size_t>(order == 1 ? 500 : 80, keep.size());
            std::cout.write(reinterpret_cast<const char*>(&key),8);
            std::cout.write(reinterpret_cast<const char*>(&total),4);
            std::cout.write(reinterpret_cast<const char*>(&length),4);
            std::cout.write(reinterpret_cast<const char*>(keep.data()),length * sizeof(Choice));
        }
    }
}
}

int main(int argc, char** argv) {
    std::ios::sync_with_stdio(false);
    std::string line;
    for (int i = 1; i < argc; ++i) {
        std::ifstream file(argv[i]);
        if (!file) return 1;
        while (std::getline(file, line)) {
            auto first = line.find('\t');
            if (first == line.npos || line[0] == '#') continue;
            auto end = line.find('\t', first+1);
            if (end == first+7) read(line.substr(first+1, 6),true);
        }
    }
    if (vocabulary.empty()) return 1;
    for (int i = 0; i < shards; ++i) {
        out[i].exceptions(std::ios::failbit | std::ios::badbit);
        out[i].open("split-" + std::to_string(i), std::ios::binary);
    }
    while (std::getline(std::cin,line)) read(line, false);
    if (std::cin.bad()) return 1;
    std::cerr << positions << " split points, " << vocabulary.size() << " two-Hanzi terms\n";
    for (auto& file : out) file.close();
    std::cout.exceptions(std::ios::failbit | std::ios::badbit);
    for (int i = 0; i < shards; ++i) {
        auto path = "split-" + std::to_string(i);
        std::ifstream file(path,std::ios::binary | std::ios::ate);
        file.exceptions(std::ios::failbit | std::ios::badbit);
        auto bytes = file.tellg();
        std::vector<Split> items(bytes / sizeof(Split));
        file.seekg(0);
        file.read(reinterpret_cast<char*>(items.data()),bytes);
        file.close();
        std::remove(path.c_str());
        summarize(items);
    }
}
