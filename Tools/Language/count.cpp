// Offline only. Count every 1..4-character window once without keeping a
// hash table of millions of singleton strings. Temporary shards are removed.
#include <algorithm>
#include <array>
#include <cstdint>
#include <cstdio>
#include <fstream>
#include <iostream>
#include <string>
#include <vector>

using Key = std::uint64_t;
constexpr int shards = 16;
std::array<std::ofstream, shards> files;
Key history = 0;

void add(unsigned value) {
    // Most recent character first so all suffixes share one sorted prefix.
    history = (history >> 16) | (Key(value) << 48);
    files[value % shards].write(reinterpret_cast<const char*>(&history), 8);
}

// Two reserved codes identify the beginning and end of a run. They are
// scoring features, never Hanzi or displayable prediction candidates.
void finish() {
    if (history) add(0x3001);
    history = 0;
}

int main() {
    std::ios::sync_with_stdio(false);
    for (int i = 0; i < shards; ++i) {
        files[i].exceptions(std::ios::failbit | std::ios::badbit);
        files[i].open("shard-" + std::to_string(i), std::ios::binary);
    }
    // Input is UTF-8. JSON quotes, field boundaries, non-Hanzi characters
    // and punctuation break a span. LCCC uses ASCII spaces for segmentation.
    std::string line;
    std::uint64_t rows = 0;
    while (std::getline(std::cin, line)) {
        ++rows;
        history = 0;
        for (size_t i = 0; i < line.size(); ++i) {
            auto byte = static_cast<unsigned char>(line[i]);
            if (byte == ' ') continue;
            if (byte >= 0xe4 && byte <= 0xe9 && i + 2 < line.size()) {
                unsigned value = ((byte & 15) << 12) | ((line[i + 1] & 63) << 6) | (line[i + 2] & 63);
                i += 2;
                if (value >= 0x4e00 && value < 0xa000) {
                    if (!history) add(0x3000);
                    add(value);
                    continue;
                }
            }
            finish();
        }
        finish();
    }
    if (std::cin.bad()) return 1;
    std::cerr << rows << " source rows\n";
    for (auto& file : files) file.close();
    std::cout.exceptions(std::ios::failbit | std::ios::badbit);
    for (int i = 0; i < shards; ++i) {
        auto path = "shard-" + std::to_string(i);
        std::ifstream file(path, std::ios::binary | std::ios::ate);
        file.exceptions(std::ios::failbit | std::ios::badbit);
        auto bytes = file.tellg();
        std::vector<Key> keys(bytes / 8);
        file.seekg(0);
        file.read(reinterpret_cast<char*>(keys.data()), bytes);
        file.close();
        std::remove(path.c_str());
        std::sort(keys.begin(), keys.end());
        constexpr unsigned keep[] = {1, 3, 7, 12};
        for (unsigned length = 1; length <= 4; ++length) {
            int shift = (4 - length) * 16;
            for (size_t j = 0, end; j < keys.size(); j = end) {
                Key prefix = keys[j] >> shift;
                end = j + 1;
                while (end < keys.size() && (keys[end] >> shift) == prefix) ++end;
                if ((prefix & 65535) && end - j >= keep[length - 1]) {
                    Key word = 0;
                    for (unsigned k = 0; k < length; ++k, prefix >>= 16)
                        word = (word << 16) | (prefix & 65535);
                    auto count = static_cast<std::uint32_t>(end - j);
                    std::cout.write(reinterpret_cast<const char*>(&word), 8);
                    std::cout.write(reinterpret_cast<const char*>(&count), 4);
                }
            }
        }
    }
}
