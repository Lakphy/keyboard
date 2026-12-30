// Streaming offline reducer for Google Books Simplified Chinese v3 bigrams.
// books.py supplies a strictly Han-only vocabulary and checks the source files.
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <iostream>
#include <string>
#include <unordered_map>
#include <vector>

namespace {
struct Word {
    std::string text;
    bool eligible;
    std::uint64_t left = 0, right = 0;
    int kept = 0;
};
struct Pair {
    Word *left, *right;
    std::uint64_t mass;
    int score = 0;
};
std::unordered_map<std::string, Word> words;
std::vector<Pair> pairs;
std::uint64_t total;

void read(char* line) {
    auto tab = std::strchr(line, '\t');
    if (!tab || tab - line > 25) return;  // 4 Hanzi, space, 4 Hanzi
    *tab = 0;
    auto space = std::strchr(line, ' ');
    if (!space || std::strchr(line, '_')) return;  // exclude all POS variants
    *space = 0;
    auto a = words.find(line);
    if (a == words.end()) return;
    auto b = words.find(space + 1);
    if (b == words.end()) return;
    auto& left = a->second;
    auto& right = b->second;

    // A row has one year,match_count,volume_count triple per field. Repeated
    // mentions in the same book should not amplify a phrase. Weight the more
    // recent decade 1.5x, require independent evidence across several years.
    std::uint64_t documents = 0, years = 0, peak = 0, mass = 0;
    while (tab) {
        char* entry = tab + 1;
        tab = std::strchr(entry, '\t');
        if (*entry != '2' || entry[1] != '0') continue;
        const auto length = tab ? std::size_t(tab - entry) : std::strlen(entry);
        if (length < 8 || entry[4] != ',') return;
        auto comma = std::strchr(entry + 5, ',');
        if (!comma || (tab && comma > tab)) return;
        std::uint64_t count = std::strtoul(comma + 1, nullptr, 10);
        if (!count) continue;
        ++years;
        documents += count;
        peak = std::max(peak, count);
        mass += (entry[2] == '0' ? 2 : 3) * count;
    }
    // Include common function words and weak pairs in the marginals. Only
    // suppress them when deciding which continuations to offer to the user.
    total += mass;
    left.left += mass;
    right.right += mass;
    if (!left.eligible || !right.eligible || &left == &right ||
        (left.text.size() == 3 && right.text.size() == 3)) return;
    if (years < 5 || documents < 24 || peak * 10 > documents * 7) return;
    // A lone successor is often a broken word boundary. Require independent
    // evidence that the joined string is a complete entry in our lexicon.
    if (right.text.size() == 3 && !words.count(left.text + right.text)) return;
    pairs.push_back({&left, &right, mass});
}

int weight(const Pair& p) {
    // Shrink sparse histories and cap lift. Pure PMI rewards rare accidents,
    // while raw counts over-promote generic continuations after common words.
    double conditional = double(p.mass) / (p.left->left + 300);
    double lift = conditional * total / (p.right->right + 100);
    if (conditional < 0.0025 || lift < 6) return 0;
    auto score = std::lround(70 * std::log1p(p.mass / 2.0)
        + 75 * std::log1p(std::min(lift, 400.0)) + 65 * std::log(conditional));
    return score < 160 ? 0 : int(std::min(1000L, score));
}
}

int main(int argc, char** argv) {
    if (argc != 2) return 1;
    std::ifstream vocabulary(argv[1]);
    std::string token;
    int eligible;
    while (vocabulary >> token >> eligible) {
        words.emplace(token, Word{token, eligible != 0});
    }
    if (words.empty() || !vocabulary.eof()) return 1;
    char line[65536];
    while (std::fgets(line, sizeof(line), stdin)) {
        if (!std::strchr(line, '\n') && !std::feof(stdin)) return 1;
        read(line);
    }
    if (std::ferror(stdin) || !total) return 1;
    for (auto& pair : pairs) pair.score = weight(pair);
    pairs.erase(std::remove_if(pairs.begin(), pairs.end(),
        [](const Pair& pair) { return !pair.score; }), pairs.end());
    std::sort(pairs.begin(), pairs.end(), [](const Pair& a, const Pair& b) {
        if (a.score != b.score) return a.score > b.score;
        if (a.left != b.left) return a.left->text < b.left->text;
        return a.right->text < b.right->text;
    });
    std::size_t rows = 0, histories = 0;
    std::cout.exceptions(std::ios::failbit | std::ios::badbit);
    for (auto& p : pairs) {
        if (p.left->kept >= 10) continue;
        if (p.left->kept == 0) ++histories;
        ++p.left->kept;
        ++rows;
        std::cout << p.left->text << '\t' << p.right->text << '\t' << p.score << '\n';
    }
    std::cerr << rows << " book pairs for " << histories << " histories\n";
    return rows ? 0 : 1;
}
