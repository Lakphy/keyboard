// A residual neural reranker. Train the listwise softmax on the exact
// serving shortlist, including terms that the first pass scored too highly.
#include <algorithm>
#include <cstring>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <fstream>
#include <iostream>
#include <random>
#include <stdexcept>
#include <unordered_map>
#include <vector>

using Vector = float __attribute__((ext_vector_type(16)));
using Key = uint64_t;
constexpr int width = 16, inputs = 12, capacity = 65536;
constexpr int epochs = 1;

struct Item {
    Key word;
    float score, prior, lift, link, cue, frequency, crossing, intrinsic;
};

struct Row {
    Key history;
    uint8_t source, valid, count, label, baseline, length;
    uint16_t reserved;
    Item items[9];
};
static_assert(sizeof(Item) == 40 && sizeof(Row) == 376);

using Rows = std::vector<Row>;
using Counts = std::unordered_map<Key, unsigned>;
using Lookup = std::unordered_map<Key, int>;

void load(const char *path, Rows &train, Rows &valid) {
    std::ifstream file(path, std::ios::binary);
    if (!file) throw std::runtime_error(path);
    Row row{};
    while (file.peek() != EOF) {
        file.read(reinterpret_cast<char*>(&row), 16);
        if (row.length < 2 || row.length > 4 || row.count < 2 || row.count > 9 ||
            row.label >= row.count || row.baseline >= row.count || row.source > 2 ||
            !file.read(reinterpret_cast<char*>(row.items), row.count * sizeof(Item)))
            throw std::runtime_error("invalid training data");
        (row.valid ? valid : train).push_back(row);
    }
}

// These namespaces cannot overlap whole 2–4 character CJK words.
Key first(Key word, int length) { return word >> (16 * (length - 1)); }
Key last(Key history) { return 0x10000 | (history & 65535); }
Key pairKey(Key history) { return 0x100000000ULL | (history & 0xffffffff); }

Lookup vocabulary(const Rows &train) {
    Counts counts;
    for (auto &r : train) {
        counts[last(r.history)]++;
        counts[pairKey(r.history)]++;
        for (int i = 0; i < r.count; i++) {
            auto key = r.items[i].word;
            counts[key] += 1 + 8 * (i == r.label);
            counts[first(key, r.length)]++;
        }
    }
    std::vector<std::pair<unsigned, Key>> sorted;
    for (auto [key, count] : counts) sorted.emplace_back(count, key);
    std::sort(sorted.rbegin(), sorted.rend());
    Lookup map;
    for (auto [n, key] : sorted) {
        map.emplace(key, int(map.size()) + 1);
        if (map.size() == capacity) break;
    }
    return map;
}

// Replace packed text with two embedding IDs, so training does not need
// another full copy of the corpus or any string work in the inner loop.
void encode(Rows &rows, const Lookup &map) {
    auto id = [&](Key key) -> Key {
        auto p = map.find(key);
        return p == map.end() ? 0 : p->second;
    };
    for (auto &r : rows) {
        r.history = id(last(r.history)) | (id(pairKey(r.history)) << 32);
        for (int i = 0; i < r.count; i++) {
            Key word = r.items[i].word;
            r.items[i].word = id(word) | (id(first(word, r.length)) << 32);
        }
    }
}

struct Features {
    float values[inputs];
    Features(const Item &a, int length) : values{
        1.f, (a.frequency - 7) * .25f, (a.prior - 7) * .25f,
        (a.lift - 3) * .25f, a.link * .5f, a.cue * .25f,
        (a.crossing - 3) * .25f, (a.intrinsic - 2) * .25f,
        float(length - 2), float(a.prior == 0), float(a.cue > 0), float(a.link > 0)
    } {}
};

struct State {
    Vector row{};
    float variance = 1.f;
    void step(Vector gradient, float rate) {
        // Row-wise AdaGrad makes the first few updates of a rare term
        // meaningful without letting very common words dominate.
        float norm = 0;
        for (int i = 0; i < width; ++i) norm += gradient[i] * gradient[i];
        variance += norm / width;
        row -= (gradient + row * .003f) * (rate / std::sqrt(variance));
    }
};

struct Metric {
    int n = 0, base = 0, best = 0, win = 0, loss = 0, changed = 0;
    double nll = 0;
    void add(const Row &r, int prediction, int promoted, double value) {
        n++;
        nll += value;
        base += r.baseline == r.label;
        best += prediction == r.label;
        changed += r.baseline != promoted;
        win += r.baseline != r.label && promoted == r.label;
        loss += r.baseline == r.label && promoted != r.label;
    }
    void print() const {
        if (!n) return;
        std::printf("rows %d  NLL %.5f  top1 %d -> %d  gated %d (+%d -%d, %d changes)\n",
                    n, nll/n, base, best, base + win - loss, win, loss, changed);
    }
};

struct Net {
    std::vector<State> vectors{capacity + 1};
    State dense[inputs];
    Vector sum[inputs]{};
    int pending = 0;
    static constexpr Vector signs = { .5f,.5f,.5f,.5f,.5f,.5f,.5f,.5f,
                                     -.5f,-.5f,-.5f,-.5f,-.5f,-.5f,-.5f,-.5f };
    Net() {
        std::mt19937 gen(287);
        for (auto &x : dense)
            for (int k = 0; k < width; k++)
                x.row[k] = (int(gen() % 4096) - 2048) * .0001f;
    }
    Vector embed(Key ids, float a, float b) const {
        return vectors[uint32_t(ids)].row * a + vectors[ids >> 32].row * b;
    }
    void update(Key ids, Vector grad, float a, float b, float rate) {
        if (uint32_t(ids)) vectors[uint32_t(ids)].step(grad * a, rate);
        if (ids >> 32) vectors[ids >> 32].step(grad * b, rate);
    }
    void flush(float rate) {
        if (!pending) return;
        for (int j = 0; j < inputs; j++) {
            dense[j].step(sum[j] * (1.f / std::sqrt(float(pending))), rate);
            sum[j] = Vector{};
        }
        pending = 0;
    }
    template<bool training>
    void step(const Row &r, float rate, Metric *metrics) {
        Vector context = embed(r.history, .8f, .6f);
        float logits[9], probs[9];
        Vector hidden[9];
        int best = 0;
        for (int i = 0; i < r.count; ++i) {
            const Item &a = r.items[i];
            auto features = Features(a, r.length);
            Vector x = context + embed(a.word, 1.f, .6f);
            for (int j = 0; j < inputs; ++j) x += dense[j].row * features.values[j];
            hidden[i] = __builtin_elementwise_max(x, Vector{});
            auto weighted = hidden[i] * signs;
            float score = 0;
            for (int j = 0; j < width; ++j) score += weighted[j];
            logits[i] = a.score + score;
            if (logits[i] > logits[best]) best = i;
        }
        float total = 0.f;
        for (int i = 0; i < r.count; ++i)
            total += probs[i] = std::exp(logits[i] - logits[best]);
        if constexpr (training) {
            Vector historyGradient{};
            for (int i = 0; i < r.count; ++i) {
                auto &a = r.items[i];
                Vector grad = (hidden[i] > Vector{}) ? signs : Vector{};
                grad *= probs[i] / total - float(i == r.label);
                historyGradient += grad;
                update(a.word, grad, 1.f, .6f, rate);
                auto features = Features(a, r.length);
                for (int j = 0; j < inputs; ++j)
                    sum[j] += grad * features.values[j];
            }
            update(r.history, historyGradient, .8f, .6f, rate);
            if (++pending == 32) flush(rate);
        } else {
            int promoted = r.baseline;
            if (r.items[0].cue < 6.5f && r.items[promoted].cue < 6.5f) {
                float threshold = logits[promoted] + .25f;
                for (int i = 0; i < std::min<int>(5, r.count); ++i) {
                    if (r.items[i].link > 0 && r.items[0].score - r.items[i].score <= 3 &&
                        logits[i] > threshold) {
                        threshold = logits[i];
                        promoted = i;
                    }
                }
            }
            double nll = std::log(total) + logits[best] - logits[r.label];
            metrics[r.source].add(r,best,promoted,nll);
            metrics[3].add(r,best,promoted,nll);
        }
    }
    void evaluate(const Rows &valid) {
        Metric metrics[4];
        for (auto &r : valid) step<false>(r, 0, metrics);
        for (const auto &metric : metrics) metric.print();
        std::fflush(stdout);
    }
    void save(const Lookup &map, const char *path) const;
};

int main(int argc, char **argv) {
    if (argc != 4) return 1;
    Rows train, valid;
    train.reserve(1900000);
    valid.reserve(250000);
    load(argv[1], train, valid);
    load(argv[2], train, valid);
    if (train.size() != 1790262 || valid.size() != 198980)
        throw std::runtime_error("unexpected training split");
    auto map = vocabulary(train);
    std::cout << "Training " << train.size() << " validation " << valid.size()
              << " embeddings " << map.size() << std::endl;
    encode(train, map);
    encode(valid, map);
    Net model;
    std::mt19937 gen(278933);
    std::vector<int> order;
    for (int i = 0; i < int(train.size()); i++) order.push_back(i);
    for (int epoch = 0; epoch < epochs; ++epoch) {
        for (int i = int(order.size()) - 1; i > 0; --i)
            std::swap(order[i], order[gen() % (i + 1)]);
        float rate = .045f / std::sqrt(1.f + .5f * epoch);
        for (auto id : order) model.step<true>(train[id], rate, nullptr);
        model.flush(rate);
        std::cout << "Epoch " << epoch + 1 << std::endl;
        model.evaluate(valid);
    }
    model.save(map, argv[3]);
}

static int bucket(Key key) { return int((key * 0x9e3779b97f4a7c15ULL) >> 48); }

void Net::save(const Lookup &map, const char *path) const {
    if (map.size() != capacity) throw std::runtime_error("incomplete vocabulary");
    std::vector<Key> keys;
    for (auto [key, id] : map) keys.push_back(key);
    std::sort(keys.begin(), keys.end(), [](Key a, Key b) {
        if (bucket(a) != bucket(b)) return bucket(a) < bucket(b);
        return a < b;
    });
    // KBN1, little endian. Header, feature projections, bucket boundaries
    // plus 4 bytes of padding, then keyed FP16 embeddings. Offsets in the
    // directory are relative to the start of the embedding table, in rows.
    std::vector<char> data;
    auto put = [&](auto item) {
        auto p = reinterpret_cast<const char*>(&item);
        data.insert(data.end(), p, p + sizeof(item));
    };
    put(0x314e424bU);
    put(0U);
    put(capacity);
    put(width);
    put(inputs);
    put(0U);
    put(Key(0));
    for (const auto &x : dense) put(x.row);
    uint32_t row = 0;
    for (int i = 0; i < capacity; ++i) {
        put(row);
        while (row < capacity && bucket(keys[row]) == i) row++;
    }
    put(row);
    put(0U);
    for (auto key : keys) {
        put(key);
        Vector v = vectors[map.at(key)].row;
        for (int i = 0; i < width; i++) put(_Float16(v[i]));
    }
    uint64_t check = 0xcbf29ce484222325ULL;
    for (size_t i = 32; i < data.size(); i += 8) {
        uint64_t x;
        std::memcpy(&x, &data[i], sizeof(x));
        check = (check ^ x) * 0x100000001b3ULL;
    }
    uint32_t bytes = uint32_t(data.size());
    std::memcpy(&data[4], &bytes, 4);
    std::memcpy(&data[24], &check, 8);
    std::ofstream file(path, std::ios::binary);
    file.exceptions(std::ios::failbit | std::ios::badbit);
    file.write(data.data(), data.size());
    file.close();
}
