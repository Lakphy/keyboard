// Build the static conditional word lists. Little-endian hosts only.
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <fstream>
#include <iostream>
#include <unordered_set>
#include <vector>

namespace {
using K = uint64_t;
using U = uint32_t;
constexpr int bits = 19;
constexpr size_t buckets = 1 << bits;
constexpr K multiplier = 0x9e3779b97f4a7c15ULL;
struct Count { K term; U hits, final; };
struct Item { K term; double score; };
struct Row { K key; U offset; };
static_assert(sizeof(Count)==16);
template<class T> void add(std::vector<uint8_t>& dest, T value) {
    for (size_t i=0;i<sizeof(T);++i) dest.push_back(uint8_t(value>>(8*i)));
}
K decode(K term, const std::unordered_set<U>& blocked) {
    K result=0;
    for (int j=0;j<4 && term;++j, term>>=15) {
        U c=(term&32767)+0x4dff;
        if (c<0x4e00 || c>=0xa000 || blocked.count(c)) return 0;
        result|=K(c)<<(16*j);
    }
    return term==0 && result>65535 ? result : 0;
}
}

int main(int argc, char** argv) {
    if (argc!=4) return 1;
    std::ifstream in(argv[1],std::ios::binary), filter(argv[2]);
    std::ofstream out(argv[3],std::ios::binary);
    if (!in || !filter || !out) return 1;
    in.exceptions(std::ios::badbit | std::ios::failbit);
    out.exceptions(std::ios::badbit | std::ios::failbit);
    std::unordered_set<U> blocked;
    for (U c;filter>>c;) blocked.insert(c);
    if (blocked.empty()) return 1;
    U magic;
    in.read(reinterpret_cast<char*>(&magic),4);
    if (magic!=0x31434c4b) return 2;
    char prior[0xa000-0x4e00];
    in.read(prior,sizeof(prior));
    std::vector<U> offsets(buckets+1);
    std::vector<Row> rows;
    std::vector<uint8_t> lists;
    Count counts[64];
    while (in.peek()!=EOF) {
        K key;
        U total,n;
        in.read(reinterpret_cast<char*>(&key),8);
        in.read(reinterpret_cast<char*>(&total),4);
        in.read(reinterpret_cast<char*>(&n),4);
        if (!n || n>64 || !total || key>>48>2) return 2;
        in.read(reinterpret_cast<char*>(counts),sizeof(Count)*n);
        const bool direct=(key>>48)==0;
        const bool topic=(key>>48)==1;
        if (total<(direct ? 16U : 48U)) continue;
        Item items[64];
        size_t length=0;
        for (size_t i=0;i<n;++i) {
            auto a=counts[i];
            if (a.final>a.hits || a.hits>total) return 2;
            if (a.hits<(direct ? 8U : 12U)) continue;
            K word=decode(a.term,blocked);
            if (!word || word==key) continue;
            // One whole-token observation carries four units of evidence.
            // Terminal bonus is weaker than the character model's because a
            // committed boundary is often well inside a sentence.
            double score=(a.hits - 4.0 + a.final*1.25)/(total+(direct ? 84.0 : 180.0));
            items[length++]={word,score};
        }
        if (!length) continue;
        size_t top=std::min<size_t>(length,direct ? 12 : topic ? 6 : 7);
        std::partial_sort(items,items+top,items+length,[](Item a,Item b) {
            return a.score==b.score ? a.term<b.term : a.score>b.score;
        });
        ++offsets[((key*multiplier)>>(64-bits))+1];
        rows.push_back({key,static_cast<U>(lists.size())});
        lists.push_back(uint8_t(top));
        // Reliability controls how much shorter suffixes contribute.
        lists.push_back(uint8_t(std::round(255.0*total/(total+160.0))));
        for (size_t i=0;i<top;++i) {
            add(lists,items[i].term);
            add(lists,uint16_t(std::max(1.0,std::round(std::sqrt(items[i].score)*40000.0))));
        }
    }
    if (rows.empty()) return 3;
    for (size_t i=1;i<=buckets;++i) {
        if (offsets[i]>128) return 3;
        offsets[i]+=offsets[i-1];
    }
    size_t beginning=24+offsets.size()*4+rows.size()*12;
    size_t bytes=beginning+lists.size()+sizeof(prior);
    if (bytes>UINT32_MAX) return 4;
    U header[]={0x3154424b,U(bytes),bits,U(rows.size()),U(beginning),U(bytes-sizeof(prior))};
    out.write(reinterpret_cast<char*>(header),24);
    out.write(reinterpret_cast<char*>(offsets.data()),offsets.size()*4);
    std::vector<uint8_t> index(rows.size()*12);
    for (const auto& r:rows) {
        size_t pos=12*offsets[(r.key*multiplier)>>(64-bits)]++;
        for (int j=0;j<8;++j) index[pos+j]=uint8_t(r.key>>(8*j));
        for (int j=0;j<4;++j) index[pos+8+j]=uint8_t((r.offset+beginning)>>(8*j));
    }
    out.write(reinterpret_cast<char*>(index.data()),index.size());
    out.write(reinterpret_cast<char*>(lists.data()),lists.size());
    out.write(prior,sizeof(prior));
    out.close();
    std::cerr << rows.size() << " keys, " << bytes << " bytes\n";
}
