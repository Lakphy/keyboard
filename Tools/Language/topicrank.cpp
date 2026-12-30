// Offline scorer. KBS1 uses sorted trigger buckets and quantized, bounded
// lists of lexical continuations. Only aggregates are exported.
#include <algorithm>
#include <cassert>
#include <cmath>
#include <cstdint>
#include <fstream>
#include <iostream>
#include <unordered_set>
#include <vector>

namespace {
using K=uint64_t;
using U=uint32_t;
constexpr K multiplier=0x9e3779b97f4a7c15ULL;
constexpr U bits=16;
struct Word { K text; double cost; U seen[2]; };
struct Pair { U left,right,data[2][3]; };
struct Relation { K word; double adjacent,topic,merit; };
struct Entry { K key; U position; uint16_t size,support; };
static_assert(sizeof(Word)==24 && sizeof(Pair)==32 && sizeof(Entry)==16);
std::vector<Word> words;
std::vector<Entry> entries;
std::vector<uint8_t> payload;
std::vector<Relation> items;
std::unordered_set<U> blocked;
double totals[2];
bool allowed(K key) {
    for (;key;key>>=16) if (blocked.count(key & 65535)) return false;
    return true;
}
template<typename T> void add(T value) {
    for (size_t i=0;i<sizeof(T);++i) payload.push_back(uint8_t(value>>(i*8)));
}
double information(double p,double prior) {
    return std::min(7.0,std::max(0.0,std::log(p/prior)));
}
void candidate(const Pair& pair) {
    auto& a=words[pair.left];
    auto& b=words[pair.right];
    if (!allowed(b.text)) return;
    double adjacent=0,topic=0,lift=0;
    for (int d=0;d<2;++d) {
        auto c=pair.data[d];
        if (!a.seen[d] || !b.seen[d]) continue;
        // Each source has its own base rate. Downweight unusually common
        // targets, and avoid very high PMI on infrequent pairs.
        double prior=(b.seen[d]+30)/(totals[d]+1);
        double p=std::max(0.0,c[0]+0.85*c[1]-1.5)/(a.seen[d]+42.);
        double direct=p*(d ? 0.72 : 1.0);
        adjacent=std::max(adjacent,direct)+0.3*std::min(adjacent,direct);
        if (a.text<=65535 || b.text<=65535) continue;
        double distant=std::max(0.0,c[2]+0.25*c[0]-2.)/(a.seen[d]+52.);
        double mi=information(distant,2*prior);
        double relation=distant*mi/(mi+2.0);
        topic=std::max(topic,relation)+0.25*std::min(topic,relation);
        lift=std::max(lift,information(p,prior));
    }
    if (b.text<=65535) adjacent*=0.35;
    double merit=std::max(adjacent*(1+0.12*lift),topic);
    if (merit>0.000035) items.push_back({b.text,adjacent,topic,merit});
}
void flush(U id) {
    if (!id || items.empty()) return;
    const auto& w=words[id];
    const auto support=w.seen[0]+w.seen[1];
    size_t k=std::min<size_t>(items.size(),support>=12000?192:support>=1200?80:36);
    std::partial_sort(items.begin(),items.begin()+k,items.end(),[](auto a,auto b){
        return a.merit==b.merit ? a.word<b.word : a.merit>b.merit;
    });
    entries.push_back({w.text,U(payload.size()),uint16_t(k),uint16_t(std::min(65535u,support))});
    for (size_t i=0;i<k;++i) {
        auto quantize=[](double x){return uint16_t(std::round(std::sqrt(std::min(x,1.0))*65535));};
        add(items[i].word); add(quantize(items[i].adjacent)); add(quantize(items[i].topic));
    }
    items.clear();
}
U bucket(K key) { return (key*multiplier)>>(64-bits); }
}
int main(int argc,char** argv) {
    if (argc!=4) return 1;
    std::ifstream in(argv[1],std::ios::binary),filter(argv[2]);
    std::ofstream out(argv[3],std::ios::binary);
    if (!in || !out || !filter) return 1;
    for (U ch;filter>>ch;) blocked.insert(ch);
    if (blocked.empty()) return 2;
    in.exceptions(std::ios::badbit|std::ios::failbit);
    out.exceptions(std::ios::badbit|std::ios::failbit);
    U n;
    in.read(reinterpret_cast<char*>(&n),4);
    if (n<2 || n>1000000) return 3;
    words.resize(n);
    in.read(reinterpret_cast<char*>(words.data()),n*sizeof(Word));
    for (const auto& w:words) for (int d=0;d<2;++d) totals[d]+=w.seen[d];
    U current=0;
    while (in.peek()!=EOF) {
        Pair p;
        in.read(reinterpret_cast<char*>(&p),sizeof(p));
        if (!p.left || p.left>=n || !p.right || p.right>=n) return 4;
        if (current!=p.left) { flush(current); current=p.left; }
        candidate(p);
    }
    flush(current);
    if (entries.empty() || !totals[0] || !totals[1]) return 5;
    std::sort(entries.begin(),entries.end(),[](auto a,auto b){
        return bucket(a.key)==bucket(b.key)?a.key<b.key:bucket(a.key)<bucket(b.key);
    });
    std::vector<U> offsets((1u<<bits)+1);
    for (auto& e:entries) ++offsets[bucket(e.key)+1];
    for (size_t i=1;i<offsets.size();++i) {
        if (offsets[i]>64) return 6;
        offsets[i]+=offsets[i-1];
    }
    size_t begin=24+offsets.size()*4+16*entries.size(),size=begin+payload.size();
    if (size>UINT32_MAX) return 7;
    U header[]={0x3153424b,U(size),bits,U(entries.size()),U(begin),0};
    out.write(reinterpret_cast<char*>(header),24);
    out.write(reinterpret_cast<char*>(offsets.data()),offsets.size()*4);
    out.write(reinterpret_cast<char*>(entries.data()),entries.size()*16);
    out.write(reinterpret_cast<char*>(payload.data()),payload.size());
    std::cerr<<entries.size()<<" source words, "<<payload.size()/12<<" relations, "<<size<<" bytes\n";
}
