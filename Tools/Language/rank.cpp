// Compile an interpolated suffix model. All sorting and probability arithmetic
// happens here. On a key press the Swift engine reads one short list.
#include <algorithm>
#include <array>
#include <cstdint>
#include <fstream>
#include <iostream>
#include <unordered_map>
#include <unordered_set>
#include <vector>

namespace {
using U = std::uint32_t;
using K = std::uint64_t;
constexpr unsigned bits = 20;
constexpr size_t buckets = size_t(1) << bits;
constexpr K multiplier = 0x9e3779b97f4a7c15ULL;
struct Choice { U word, seen, final, token; };
struct Item { U word; double score, token = 0, ending = 0; };
struct Record { K context; U offset; };
static_assert(sizeof(Choice) == 16);
struct List { std::array<Item, 12> data; size_t size = 0; };
using Table = std::unordered_map<K,List>;
K shorter(K key) {
    if (key >> 48) return key & 0xffffffffffffULL;
    if (key >> 32) return key & 0xffffffffULL;
    if (key >> 16) return key & 0xffffULL;
    return 0;
}
const List* suffix(const Table& table, K key) {
    while ((key = shorter(key))) {
        auto found = table.find(key);
        if (found != table.end()) return &found->second;
    }
    return nullptr;
}

void store(std::vector<unsigned char>& data, U word) {
    for (int i = 0; i < 4; ++i) data.push_back((word >> (8*i)) & 255);
}

// Compare boundary evidence in the same units for both lengths. The
// sixfold typing utility is already included in the base pair score.
double adjusted(const Item& a) {
    const bool pair = a.word > 65535;
    const double mass = (pair ? a.score / 6 : a.score) + 1;
    const double token = a.token / mass, ending = a.ending / mass;
    return a.score * (pair ? 1 + 1.6 * token + 3 * ending : 1 + 1.4 * token + 3 * ending);
}

// Limit competition for first place to the original four leaders. A
// well-supported whole ending should not be displaced by a common particle.
// Below first place, preserve the mix of single- and two-character options.
using Position = std::vector<Item>::iterator;
void refine(Position first, Position end, size_t size) {
    auto priority = [](const Item& a) { return adjusted(a) * (a.word > 65535 ? 1 : 1.95); };
    auto best = std::max_element(first, end, [&](const Item& a, const Item& b) {
        return priority(a) < priority(b);
    });
    if (first->word <= 65535 || best->word > 65535 || first->ending * 6 < first->score * 0.05)
        std::rotate(first, best, best + 1);

    for (size_t i = 1; i < std::min<size_t>(size, 9); ++i) {
        size_t selected = i;
        for (size_t j = i + 1; j < size; ++j) {
            if ((first[i].word > 65535) != (first[j].word > 65535)) continue;
            if (adjusted(first[j]) > adjusted(first[selected])) selected = j;
        }
        if (selected != i) std::swap(first[i], first[selected]);
    }
}

bool allowed(U word, const std::unordered_set<U>& banned) {
    return !banned.count(word & 65535) && !banned.count(word >> 16);
}
}

int main(int argc,char** argv) {
    if (argc != 4) return 1;
    std::ifstream in(argv[1],std::ios::binary), filter(argv[2]);
    std::ofstream out(argv[3],std::ios::binary);
    if (!in || !filter || !out) return 1;
    in.exceptions(std::ios::failbit | std::ios::badbit);
    out.exceptions(std::ios::failbit | std::ios::badbit);
    std::unordered_set<U> banned;
    for (U code; filter >> code;) banned.insert(code);
    Table previous;
    std::vector<Record> records;
    std::vector<unsigned char> lists;
    std::vector<U> starts(buckets+1);
    std::vector<Choice> inputs;
    std::vector<Item> items;
    int shard = -1;
    while (in.peek() != EOF) {
        K key;
        U total, length;
        in.read(reinterpret_cast<char*>(&key),8);
        in.read(reinterpret_cast<char*>(&total),4);
        in.read(reinterpret_cast<char*>(&length),4);
        if (length > 500 || !length || !key || !total) return 2;
        inputs.resize(length);
        in.read(reinterpret_cast<char*>(inputs.data()),sizeof(Choice)*length);
        // follow.cpp groups by the most recent character modulo 24, then
        // by ascending context length. A backoff row is always available first.
        int group = int((key & 65535) % 24);
        if (group != shard) { previous.clear(); shard = group; }
        if (total < 17) continue;
        const List* prior = suffix(previous,key);
        // Discount weak counts. A token boundary and a clause ending are
        // distinct evidence, even for the same displayed string.
        double smoothing = std::min(1.6 * total, 38.0 + 0.05 * total);
        items.clear();
        if (prior) {
            for (size_t i=0;i<prior->size;i++) {
                const auto& a = prior->data[i];
                items.push_back({a.word, a.score*smoothing, a.token*smoothing, a.ending*smoothing});
            }
        }
        size_t inherited = items.size();
        for (auto& e : inputs) {
            if (e.seen < 3 || !allowed(e.word,banned)) continue;
            double evidence = e.seen - 1.5 + 4.5*e.final + 0.5*e.token;
            // Completing a whole word saves more typing. Discount a single
            // character if it almost always starts a longer token instead.
            if (e.word > 65535) evidence *= 6;
            else if (10.0 * e.final + e.token < e.seen * 0.15) evidence *= 0.65;
            size_t i=0;
            while (i<inherited && items[i].word != e.word) ++i;
            if (i < inherited) {
                items[i].score += evidence;
                items[i].token += e.token;
                items[i].ending += e.final;
            } else items.push_back({e.word, evidence, double(e.token), double(e.final)});
        }
        if (items.empty()) continue;
        List list;
        list.size = std::min<size_t>(items.size(),12);
        std::partial_sort(items.begin(),items.begin()+list.size,items.end(),[](auto a, auto b) {
            return a.score==b.score ? a.word<b.word : a.score>b.score;
        });
        // Favour useful whole words in the row, but allow a high-confidence
        // single character to win the default selection at a smaller margin.
        auto end = items.begin()+std::min<size_t>(list.size,4);
        auto best = std::max_element(items.begin(),end,[](auto a, auto b) {
            auto score = [](Item i) { return i.word > 65535 ? i.score : i.score*1.5; };
            return score(a) < score(b);
        });
        std::rotate(items.begin(),best,best+1);
        // For very frequent contexts the direct estimate is already stable.
        // Keep the full shortlist because it also confirms curated phrases
        // that are below the first few places in the empirical distribution.
        if (total < 10000) refine(items.begin(), end, list.size);
        bool same = prior && std::min<size_t>(9,prior->size)==std::min<size_t>(9,list.size);
        for (size_t i=0;i<list.size;i++) {
            // Pass raw interpolated counts to the longer suffix. Applying
            // the displayed rank bonus recursively would count it twice.
            const double mass = smoothing + total;
            list.data[i] = {items[i].word, items[i].score / mass,
                            items[i].token / mass, items[i].ending / mass};
            if (i<9 && same && prior->data[i].word != items[i].word) same = false;
        }
        if (key < (K(1)<<48)) previous.emplace(key,list);
        if (same) continue;
        auto bucket = (key*multiplier) >> (64-bits);
        ++starts[bucket+1];
        records.push_back({key, static_cast<U>(lists.size())});
        lists.push_back(static_cast<unsigned char>(std::min<size_t>(9,list.size)));
        for (size_t i=0;i<std::min<size_t>(9,list.size);i++) store(lists,list.data[i].word);
    }
    for (size_t i=1;i<=buckets;i++) {
        if (starts[i]>128) return 3;
        starts[i]+=starts[i-1];
    }
    U offset = static_cast<U>(24 + starts.size()*4 + records.size()*12);
    U size = static_cast<U>(offset+lists.size());
    U header[6]={0x3157424b,size,bits,static_cast<U>(records.size()),offset,0};
    out.write(reinterpret_cast<const char*>(header),24);
    out.write(reinterpret_cast<const char*>(starts.data()),starts.size()*4);
    std::vector<unsigned char> index(records.size()*12);
    for (const auto& row:records) {
        size_t bucket = (row.context*multiplier) >> (64-bits);
        size_t p = 12*starts[bucket]++;
        for (int i=0;i<8;i++) index[p+i]=(row.context >> (8*i)) & 255;
        for (int i=0;i<4;i++) index[p+8+i]=((row.offset+offset) >> (8*i)) & 255;
    }
    out.write(reinterpret_cast<const char*>(index.data()),index.size());
    out.write(reinterpret_cast<const char*>(lists.data()),lists.size());
    out.close();
    std::cerr << records.size() << " contexts, " << size << " bytes\n";
}
