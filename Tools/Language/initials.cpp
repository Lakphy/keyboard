// Discriminative, left-context-only abbreviation training. No autoregressive
// decoder. The negatives are other words with identical first letters, or
// global corpus draws, sampled in proportion to the training unigram counts.
// The logit learned this way is a lift relative to the empirical unigram.
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <fstream>
#include <stdexcept>
#include <string>
#include <iostream>
#include <vector>

namespace {
using U = uint32_t;
using K = uint64_t;
constexpr int width=96;
struct Row { K word; uint16_t left[12]; };
struct Word { K key; U group=0, count=0; };
struct Vec { float v[width]{}; };
struct Example { U id; uint16_t h[12]; };
static_assert(sizeof(Row)==32 && sizeof(Word)==16);
std::vector<Word> words(1);
constexpr U shift=20;
U slots[1<<shift];
U locate(K k) {
    U s = (k*0x9e3779b97f4a7c15ULL) >> (64-shift);
    while (slots[s] && words[slots[s]].key!=k) s=(s+1)&((1<<shift)-1);
    return s;
}
U id(K key) { return slots[locate(key)]; }
K state=0x18353757;
U randomIndex(U n) {
    state ^= state<<13; state ^= state>>7; state ^= state<<17;
    return (K(U(state>>32))*n)>>32;
}
std::vector<Vec> embedding, target;
std::vector<U> uses;
std::vector<Example> samples;
struct Group { U offset=0, size=0; };
std::vector<Group> groups(1);
std::vector<U> pool;
void load(const char* vocab,const char* input) {
    std::ifstream dict(vocab);
    K key; U group;
    while (dict>>key>>group) {
        if (!key || words.size()>700000 || group>700000 || id(key)) throw std::runtime_error("bad vocabulary");
        if (groups.size()<=group) groups.resize(group+1);
        slots[locate(key)]=words.size();
        words.push_back({key,group});
    }
    if (!dict.eof() || words.size()<2) throw std::runtime_error("missing vocabulary");
    std::ifstream data(input,std::ios::binary|std::ios::ate);
    auto size=data.tellg();
    if (size<=0 || size%sizeof(Row)) throw std::runtime_error("bad sample length");
    samples.reserve(size/sizeof(Row));
    data.seekg(0);
    Row row;
    while (data.read(reinterpret_cast<char*>(&row),sizeof(row))) {
        U w=id(row.word);
        if (!w || !words[w].group) continue;
        words[w].count++;
        groups[words[w].group].size++;
        Example e{w};
        std::copy(row.left,row.left+12,e.h);
        samples.push_back(e);
    }
    if (!data.eof() || samples.empty()) throw std::runtime_error("bad training input");
    U start=0;
    for (auto& g:groups) { g.offset=start; start+=g.size; }
    auto cursor=groups;
    pool.resize(start);
    for (U w=1;w<words.size();++w) {
        auto& p=cursor[words[w].group].offset;
        std::fill_n(pool.begin()+p,words[w].count,w);
        p+=words[w].count;
    }
    embedding.resize(3*words.size()+2*65536);
    uses.resize(embedding.size());
    target.resize(words.size());
    for (auto& x:embedding) for (float& v:x.v) v=(int(randomIndex(10001))-5000)*0.000007f;
    std::cerr<<samples.size()<<" training positions, "<<words.size()<<" words\n";
}
inline void axpy(Vec& dst,const Vec& src,float a) {
    for (int j=0;j<width;++j) dst.v[j]+=src.v[j]*a;
}
inline float dot(const Vec& a,const Vec& b) {
    float v=0;
    for (int j=0;j<width;++j) v+=a.v[j]*b.v[j];
    return v;
}
// Keep local suffixes distinct from bag features. The same distant feature
// table is shared at every preceding offset, with a distance discount.
void step(const Example& e,float eta) {
    struct Input { U index; float weight; };
    Input inputs[32];
    U n=0;
    auto add=[&](U index,float weight) {
        if (index) inputs[n++]={index,weight};
    };
    auto h=e.h;
    U offset=words.size();
    add(id(h[0]),0.76f);
    if (h[1]) {
        add(3*offset+h[1],0.50f);
        K suffix=K(h[1])<<16|h[0];
        add(id(suffix),0.81f);
        if (h[2]) {
            add(id(K(h[2])<<32|suffix),0.63f);
            add(3*offset+65536+h[2],0.35f);
            U w=id(K(h[2])<<16|h[1]);
            if (w) add(2*offset+w,0.50f);
        }
    }
    for (U i=1;i<12 && h[i];++i) {
        float f=1.0f/(1+0.10f*i);
        U w=id(h[i]);
        if (w) add(w+offset,0.35f*f);
        if (i+1<12 && h[i+1]) {
            w=id(K(h[i+1])<<16|h[i]);
            if (w) add(w+offset,0.61f*f);
        }
    }
    Vec x,dx;
    for (U i=0;i<n;++i) {
        auto f=inputs[i];
        ++uses[f.index];
        axpy(x,embedding[f.index],f.weight);
    }
    constexpr U k=10;
    U ys[k]={e.id};
    Group g=groups[words[e.id].group];
    bool global=randomIndex(2)==0 || words[e.id].count==g.size;
    for (U i=1;i<k;++i) {
        ys[i]=global ? pool[randomIndex(pool.size())] : pool[g.offset+randomIndex(g.size)];
    }
    float scores[k],maxLog=-1e10f,z=0;
    for (U i=0;i<k;++i) {
        scores[i]=dot(x,target[ys[i]]);
        maxLog=std::max(maxLog,scores[i]);
    }
    for (auto& s:scores) { s=std::exp(s-maxLog); z+=s; }
    for (U i=0;i<k;++i) {
        float a=eta*((i==0)-scores[i]/z);
        axpy(dx,target[ys[i]],a);
    }
    for (U i=0;i<k;++i) axpy(target[ys[i]],x,eta*((i==0)-scores[i]/z));
    for (U i=0;i<n;++i) axpy(embedding[inputs[i].index],dx,inputs[i].weight);
}
void save(const char* path) {
    std::ofstream out(path,std::ios::binary);
    out.exceptions(std::ios::badbit|std::ios::failbit);
    auto write=[&](K key,U counter,U field,const Vec& v) {
        Word row{key,field,counter};
        out.write(reinterpret_cast<char*>(&row),sizeof(row));
        out.write(reinterpret_cast<const char*>(&v),sizeof(v));
    };
    for (U i=1;i<words.size();++i) {
        auto w=words[i];
        if (w.count) write(w.key,w.count,0,target[i]);
        for (U j=0;j<3;++j) {
            U at=i+j*words.size();
            if (uses[at]) write(w.key,uses[at],j==2 ? 5 : j+1,embedding[at]);
        }
    }
    for (U i=1;i<65536;++i) {
        U at=i+3*words.size();
        if (uses[at]) write(i,uses[at],3,embedding[at]);
        at+=65536;
        if (uses[at]) write(i,uses[at],6,embedding[at]);
    }
}
}
int main(int argc,char** argv) {
    if (argc!=5) return 1;
    load(argv[1],argv[2]);
    int epochs=std::stoi(argv[4]);
    // Shuffle small blocks to interleave domains without random reads over
    // the full training file. Deterministic single-writer SGD.
    std::vector<U> offsets;
    for (U at=0;at<samples.size();at+=64) offsets.push_back(at);
    for (int epoch=1;epoch<=epochs;++epoch) {
        for (U i=offsets.size();i>1;--i) std::swap(offsets[i-1],offsets[randomIndex(i)]);
        U done=0;
        for (U start:offsets) {
            float progress=(epoch-1+float(done++)/offsets.size())/epochs;
            float eta=0.051f*(1.0f-0.9f*progress);
            for (U i=start;i<std::min<U>(samples.size(),start+64);++i) step(samples[i],eta);
        }
        std::cerr<<"epoch "<<epoch<<"\n";
    }
    save(argv[3]);
}
