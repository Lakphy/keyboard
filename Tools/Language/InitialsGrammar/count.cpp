// Aggregate coarse lexical classes after one- and two-character suffixes.
// All training spans are read from standard input. No document IDs are kept.
#include <cstdint>
#include <array>
#include <fstream>
#include <iostream>
#include <string>
#include <vector>
#include <unordered_map>
using K = uint64_t;
using U = uint32_t;
constexpr int width = 32;
using Row = std::array<U, width>;
struct Bucket {
    size_t operator()(K key) const { return (key * 0x9e3779b97f4a7c15ULL) >> 24; }
};
std::unordered_map<K, U, Bucket> classes;
std::unordered_map<U, Row, Bucket> pairs;
std::array<Row,65536> singles{};

K word;
int length;
U pairKey, count;
void commit() {
    if (length >= 2 && length <= 4) {
        auto p = classes.find(word);
        if (p != classes.end()) {
            auto cls = p->second;
            singles[0][cls]++;
            if (count) singles[pairKey & 65535][cls]++;
            if (count > 1) pairs[pairKey][cls]++;
        }
    }
    if (length == 1) pairKey = pairKey << 16 | U(word);
    if (length > 1) pairKey = U(word);
    count += length;
    length = 0;
    word = 0;
}
void emit(U k, const Row &r) {
    U sum=0;
    for (U x : r) sum += x;
    if (k > 65535 && sum < 10) return;
    if (!sum) return;
    std::cout.write(reinterpret_cast<const char*>(&k),4);
    std::cout.write(reinterpret_cast<const char*>(r.data()),sizeof(r));
}
int main(int argc, char **argv) {
    if (argc != 2) return 1;
    std::ios::sync_with_stdio(false);
    classes.reserve(400000);
    pairs.reserve(1200000);
    std::ifstream input(argv[1]);
    K key;
    U cls;
    while (input >> key >> cls) {
        if (cls >= width) return 2;
        classes[key] = cls;
    }
    if (!input.eof() || classes.size()<10000) return 3;
    std::string line;
    while (std::getline(std::cin, line)) {
        count = pairKey = 0;
        for (size_t i=0;i<line.size();++i) {
            unsigned char byte=line[i];
            if (byte>=0xe4 && byte<=0xe9 && i+2<line.size()) {
                U ch=((byte&15)<<12)|((line[i+1]&63)<<6)|(line[i+2]&63);
                i+=2;
                if (ch>=0x4e00 && ch<0xa000) {
                    word=word<<16 | ch;
                    ++length;
                    continue;
                }
            }
            commit();
            if (byte!=' ') count = pairKey = 0;
        }
        commit();
    }
    for (U j=0;j<65536;++j) emit(j,singles[j]);
    for (auto &row:pairs) emit(row.first,row.second);
    return std::cin.bad() || std::cout.bad() ? 4:0;
}
