// Pruned conditional word memory. Keep four suffix orders, a lexical anchor,
// two registers and a separate estimate of clause-final continuations.
#include <algorithm>
#include <array>
#include <cassert>
#include <cmath>
#include <cstdint>
#include <fstream>
#include <iostream>
#include <string>
#include <vector>

namespace {
using K=uint64_t;
using U=uint32_t;
using H=uint16_t;
constexpr U buckets=1<<20;
constexpr K magic=0x3158424b; // KBX1
constexpr K anchorFlag=0xffff000000000000ull;
constexpr K maxBytes=93000000;
struct Event { K history; U anchor,tag; };
struct Edge { U word; H chat,article,terminal,support; };
struct Entry { K key; U first,n; float merit; };
struct Count { U chat=0,article=0,terminal=0; U all()const{return chat+article;} };
struct Word { U id; Count count; float priority; };
std::vector<Edge> edges;
std::vector<Entry> entries;
std::vector<K> vocabulary;
std::vector<Word> terms;
std::array<U,5> keysByType{},linksByType{};
U bucket(K key) {
    return U((key*11400714819323198485ull)>>44);
}
template<class T> std::vector<T> load(const std::string& name) {
    std::ifstream file(name,std::ios::ate|std::ios::binary);
    file.exceptions(std::ios::badbit|std::ios::failbit);
    auto bytes=file.tellg();
    if (bytes<0 || bytes%sizeof(T)) throw std::runtime_error("truncated input");
    std::vector<T> values(size_t(bytes)/sizeof(T));
    file.seekg(0); if(bytes) file.read(reinterpret_cast<char*>(values.data()),bytes);
    return values;
}

void group(K key,const U *a,const U *b,U depth) {
    // Share the history across registers, but never make a singleton an output.
    U floor=depth==0 ? 4 : depth==4 ? 4 : 3;
    if(b-a<floor) return;
    Count base;
    terms.clear();
    while(a!=b) {
        U id=*a>>2;
        Count c;
        do {
            if(*a&2) c.article++;
            else c.chat++;
            c.terminal+=*a&1;
            ++a;
        } while(a!=b && *a>>2==id);
        base.article+=c.article; base.chat+=c.chat; base.terminal+=c.terminal;
        if(c.all()>=floor) terms.push_back({id,c,0});
    }
    if(terms.empty()) return;
    double strength=depth==0 ? 48 : depth>=3 ? 16 : 24;
    auto score=[&](U count,U size){
        return count ? (count-0.65)/(size+strength) : 0.;
    };
    for(auto &item:terms) {
        auto c=item.count;
        item.priority=float(0.85*score(c.chat,base.chat)+0.58*score(c.article,base.article)+
                            score(c.terminal,base.terminal)+0.4*score(c.all(),base.all()));
    }
    U limit=std::min<size_t>(terms.size(),std::array<U,5>{4,32,18,8,5}[depth]);
    std::partial_sort(terms.begin(),terms.begin()+limit,terms.end(),[](auto &x,auto &y) {
        return x.priority!=y.priority ? x.priority>y.priority : x.id<y.id;
    });
    float merit=std::array<float,5>{0.54f,10.f,4.f,1.4f,1.f}[depth]*
                (0.9f+0.1f*std::min(terms[0].priority,1.f))*
                std::sqrt(float(terms[0].count.all()*1.0+0.8*terms[0].count.terminal));
    entries.push_back({key,U(edges.size()),limit,merit});
    auto quantize=[&](U c,U size){return H(std::lround(65535*std::sqrt(score(c,size))));};
    for(U j=0;j<limit;++j) {
        auto w=terms[j]; auto c=w.count;
        edges.push_back({w.id,quantize(c.chat,base.chat),quantize(c.article,base.article),
                         quantize(c.terminal,base.terminal),H(std::min(65535u,c.all()))});
    }
}

// Each shard is small enough to use a fresh contiguous end-of-history postings
// list for each order. Stable IDs and deterministic tie-breaks keep it repeatable.
struct Pair { K key; U tag; };
void aggregate(const std::vector<Event>& examples) {
    std::vector<Pair> rows;
    std::vector<U> tags;
    rows.reserve(examples.size());
    for(U d=0;d<=4;d++) {
        rows.clear();
        K mask=d ? ~0ull>>((4-d)*16) : 0;
        for(auto &e:examples) {
            K key=e.history&mask;
            if(!d) {
                if(!e.anchor) continue;
                key=anchorFlag|(K(e.anchor)<<16)|(e.history&65535);
            } else if((key>>((d-1)*16))==0) continue;
            rows.push_back({key,e.tag});
        }
        std::sort(rows.begin(),rows.end(),[](auto &a,auto &b){
            return a.key!=b.key ? a.key<b.key : a.tag<b.tag;
        });
        for(size_t i=0,j;i<rows.size();i=j) {
            j=i+1;
            while(j<rows.size() && rows[j].key==rows[i].key) ++j;
            if(j-i<3) continue;
            tags.clear();
            for(size_t k=i;k<j;k++) tags.push_back(rows[k].tag);
            group(rows[i].key,tags.data(),tags.data()+tags.size(),d);
        }
    }
}
template<typename T> void write(T x) {std::cout.write(reinterpret_cast<char*>(&x),sizeof(x));}

void emit() {
    std::cerr<<"Unpruned keys "<<entries.size()<<" links "<<edges.size()<<"\n";
    std::sort(entries.begin(),entries.end(),[](auto &x,auto &y){
        return x.merit!=y.merit ? x.merit>y.merit : x.key<y.key;
    });
    K bytes=32+4*(buckets+1);
    U n=0,m=0;
    std::vector<U> ids(vocabulary.size());
    std::vector<K> words;
    for(auto &item:entries) {
        if(bytes+16+item.n*20>maxBytes) break;
        bytes+=16+item.n*12;
        for(U i=item.first;i<item.first+item.n;i++) {
            auto word=edges[i].word;
            if(word>=ids.size()) throw std::runtime_error("invalid target id");
            if(!ids[word]) {
                words.push_back(vocabulary[word]);
                ids[word]=words.size();
                bytes+=8;
            }
        }
        U d=(item.key&anchorFlag)==anchorFlag?0:4-__builtin_clzll(item.key)/16;
        keysByType[d]++; linksByType[d]+=item.n;
        ++n; m+=item.n;
    }
    entries.resize(n);
    if (words.size()<32000 || !n) throw std::runtime_error("too few observations");
    std::sort(entries.begin(),entries.end(),[](auto &x,auto &y){
        U a=bucket(x.key),b=bucket(y.key);
        return a!=b ? a<b : x.key<y.key;
    });
    U maximum=0;
    write(U(magic)); write(U(words.size())); write(n); write(m);
    write(U(buckets)); write(U(bytes)); write(U(0)); write(U(0));
    U pos=0,last=0;
    for(U b=0;b<=buckets;b++) {
        while(pos<n && bucket(entries[pos].key)<b) ++pos;
        write(pos);
        maximum=std::max(maximum,pos-last); last=pos;
    }
    assert(maximum<=64);
    U index=0;
    for(auto &e:entries) {
        write(e.key); write(index); write(e.n);
        index+=e.n;
    }
    for(K w:words) write(w);
    for(auto &e:entries) {
        for(U i=e.first;i<e.first+e.n;i++){
            auto edge=edges[i];
            edge.word=ids[edge.word]-1;
            write(edge);
        }
    }
    std::cerr<<"KBX1 "<<bytes<<" bytes "<<words.size()<<" words "<<n<<" keys "<<m<<" links max bucket "<<maximum<<"\n";
    for(U i=0;i<=4;i++) std::cerr<<"order "<<i<<" keys "<<keysByType[i]<<" links "<<linksByType[i]<<"\n";
}
}

int main() {
    static_assert(sizeof(Edge)==12 && sizeof(Event)==16);
    std::ios::sync_with_stdio(false);
    std::cout.exceptions(std::ios::badbit|std::ios::failbit);
    vocabulary=load<K>("words");
    for(U i=0;i<64;i++){
        aggregate(load<Event>("events-"+std::to_string(i)));
        if(i%8==7) std::cerr<<"shard "<<i+1<<" keys "<<entries.size()<<" links "<<edges.size()<<"\n";
    }
    emit();
}
