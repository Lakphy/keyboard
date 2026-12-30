// Built only by prepare.sh. No sockets, filesystem writes, prompts in argv,
// sampling or conversation history. One row per request, independent sequences.
#include <llama.h>
#include <Accelerate/Accelerate.h>
#include <algorithm>
#include <cmath>
#include <iomanip>
#include <iostream>
#include <memory>
#include <numeric>
#include <stdexcept>
#include <string>
#include <vector>

namespace {
constexpr int maxTokens = 512, maxSequences = 128;
struct Word {
    std::vector<llama_token> tokens;
    std::vector<int> logits;
};
struct Row {
    std::string left;
    std::vector<llama_token> prefix;
    std::vector<Word> words;
    int required = 0;
    int root = -1;
};

bool han(const std::string &s, size_t limit) {
    if (s.empty() || s.size() % 3 != 0 || s.size() > 3 * limit) return false;
    for (size_t i = 0; i < s.size(); i += 3) {
        unsigned char a = s[i], b = s[i+1], c = s[i+2];
        if (a < 0xe4 || a > 0xe9 || b < 0x80 || b > 0xbf || c < 0x80 || c > 0xbf ||
            (a == 0xe4 && b < 0xb8)) return false;
    }
    return true;
}
std::vector<llama_token> encode(const llama_vocab *vocab, const std::string &text) {
    std::vector<llama_token> ids(text.size()+1);
    int n = llama_tokenize(vocab, text.data(), (int)text.size(), ids.data(), (int)ids.size(), false, false);
    if (n <= 0) throw std::runtime_error("tokenization");
    ids.resize(n);
    return ids;
}
Row parse(const llama_vocab *vocab, const std::string &line) {
    Row row;
    size_t start = 0;
    for (;;) {
        const auto end = line.find('\t', start);
        const auto text = line.substr(start, end - start);
        if (!start) {
            if (!han(text, 48)) throw std::runtime_error("context");
            row.left = text;
            row.prefix = encode(vocab, text);
            row.required = (int)row.prefix.size();
        } else {
            if (row.words.size() >= 24 || !han(text, 4)) throw std::runtime_error("candidate");
            // Commit boundaries are explicit. A candidate cannot change the
            // tokenization of the already confirmed prefix.
            row.words.push_back({encode(vocab, text), {}});
            row.required += (int)row.words.back().tokens.size() - 1;
        }
        if (end == std::string::npos) break;
        start = end + 1;
    }
    return row;
}
struct Batch {
    llama_batch b = llama_batch_init(maxTokens, 0, maxSequences);
    ~Batch() { llama_batch_free(b); }
    int next = 0;
    std::vector<int> outputs;
    std::vector<Row> rows;
    bool fits(const Row &r) const {
        return r.required + b.n_tokens <= maxTokens &&
               next + std::max(1, (int)r.words.size()) <= maxSequences;
    }
    void add(Row row) {
        int count = std::max(1, (int)row.words.size());
        auto append = [&](llama_token token, int pos, int seq, int nseq, bool need) {
            int i = b.n_tokens++;
            b.token[i] = token;
            b.pos[i] = pos;
            b.n_seq_id[i] = nseq;
            std::iota(b.seq_id[i], b.seq_id[i] + nseq, seq);
            b.logits[i] = need;
            if (need) outputs.push_back(i);
            return i;
        };
        int length = (int)row.prefix.size();
        for (int i=0; i<length; ++i)
            row.root = append(row.prefix[i], i, next, count, i == length-1);
        for (int i=0; i<(int)row.words.size(); ++i) {
            auto &w = row.words[i];
            w.logits.push_back(row.root);
            for (int j=0; j+1<(int)w.tokens.size(); ++j)
                w.logits.push_back(append(w.tokens[j], length+j, next+i, 1, true));
        }
        next += count;
        rows.push_back(std::move(row));
    }
    void run(llama_context *ctx, const llama_vocab *vocab, bool live) {
        if (rows.empty()) return;
        llama_memory_clear(llama_get_memory(ctx), false);
        if (llama_decode(ctx, b)) throw std::runtime_error("inference");
        int n = llama_vocab_n_tokens(vocab);
        std::vector<float> sums(b.n_tokens, 0), scratch(n);
        std::vector<const float *> scores(b.n_tokens, nullptr);
        for (int i : outputs) {
            const auto *values = llama_get_logits_ith(ctx, i);
            if (!values) throw std::runtime_error("missing output");
            scores[i] = values;
            float largest, total;
            vDSP_maxv(values, 1, &largest, n);
            float negative = -largest;
            vDSP_vsadd(values, 1, &negative, scratch.data(), 1, n);
            vvexpf(scratch.data(), scratch.data(), &n);
            vDSP_sve(scratch.data(), 1, &total, n);
            sums[i] = largest + std::log(total);
            if (!std::isfinite(sums[i])) throw std::runtime_error("invalid logits");
        }
        for (const auto &r : rows) {
            if (!live) std::cout << r.left;
            else std::cout << "v1";
            for (auto &w : r.words) {
                double score = 0;
                for (size_t j = 0; j < w.tokens.size(); ++j)
                    score += scores[w.logits[j]][w.tokens[j]] - sums[w.logits[j]];
                std::cout << '\t' << score;
            }
            if (live) {
                std::cout << "\t#";
                // Optional discovery beyond the supplied row. Restrict new
                // words to complete Chinese tokens, not arbitrary generations.
                std::vector<int> ids(n);
                std::iota(ids.begin(), ids.end(), 0);
                const auto *root = scores[r.root];
                std::partial_sort(ids.begin(), ids.begin()+64, ids.end(),
                    [&](int a, int b) { return root[a] > root[b]; });
                int found = 0;
                for (int i=0; i<64 && found<12; ++i) {
                    char bytes[12];
                    int k = llama_token_to_piece(vocab, ids[i], bytes, sizeof(bytes), 0, false);
                    if (k < 6 || k > 12) continue;
                    std::string word(bytes, k);
                    if (!han(word, 4)) continue;
                    std::cout << '\t' << word << '\t' << root[ids[i]] - sums[r.root];
                    ++found;
                }
            }
            std::cout << '\n';
        }
        std::cout.flush();
        b.n_tokens = next = 0;
        outputs.clear();
        rows.clear();
    }
};
}
int main(int argc, char **argv) {
    if (argc != 3) return 2;
    const bool live = std::string(argv[1]) == "--live";
    if (!live && std::string(argv[1]) != "--teacher") return 2;
    llama_log_set([](ggml_log_level, const char *, void *) {}, nullptr);
    llama_backend_init();
    try {
        auto mp = llama_model_default_params();
        mp.n_gpu_layers = 99;
        auto model = std::unique_ptr<llama_model, decltype(&llama_model_free)>(
            llama_model_load_from_file(argv[2], mp), llama_model_free);
        if (!model) throw std::runtime_error("weights");
        const auto *vocab = llama_model_get_vocab(model.get());
        if (llama_vocab_n_tokens(vocab) < 100000) throw std::runtime_error("vocabulary");
        auto cp = llama_context_default_params();
        cp.n_ctx = cp.n_batch = cp.n_ubatch = maxTokens;
        cp.n_seq_max = maxSequences;
        cp.kv_unified = true;
        cp.n_threads = cp.n_threads_batch = live ? 2 : 4;
        auto ctx = std::unique_ptr<llama_context, decltype(&llama_free)>(
            llama_init_from_model(model.get(), cp), llama_free);
        if (!ctx) throw std::runtime_error("context initialization");
        std::cout << std::fixed << std::setprecision(6);
        Batch batch;
        if (live) std::cout << "ready-v1" << std::endl;
        std::string line;
        while (std::getline(std::cin, line)) {
            if (line.size() > 512) throw std::runtime_error("input too long");
            Row row = parse(vocab, line);
            if (!batch.fits(row)) batch.run(ctx.get(), vocab, live);
            if (!batch.fits(row)) throw std::runtime_error("row too large");
            batch.add(std::move(row));
            if (live) batch.run(ctx.get(), vocab, true);
        }
        batch.run(ctx.get(), vocab, live);
    } catch (const std::exception &ex) {
        if (!live) std::cerr << "Qwen scoring failed: " << ex.what() << '\n';
        return 1;
    }
    llama_backend_free();
    return 0;
}
