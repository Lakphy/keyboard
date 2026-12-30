// Produce compact little-endian events. A shard contains all examples having
// the same last character. Only scratch files contain per-occurrence features.
#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <fstream>
#include <iostream>
#include <string>
#include <vector>

namespace {
using U = uint32_t;
using K = uint64_t;
struct Node { K word=0; U id=0; };
std::array<Node,1<<20> entries;
std::array<std::ofstream,64> shards;
std::vector<double> costs(1,18);
std::vector<K> words(1,0);
std::vector<U> text, starts, ends;
std::vector<double> total;
K samples[3]{}, terminal[3]{};
int source=0;

Node& findEntry(K key) {
    U p=(key*11400714819323198485ull)>>44;
    while (entries[p].word && entries[p].word!=key) p=(p+1)&(entries.size()-1);
    return entries[p];
}
K pack(U a,U end) {
    K key=0;
    while(a<end) key=key<<16|text[a++];
    return key;
}

void segment(U n) {
    total.resize(n+1); ends.resize(n);
    total[n]=0;
    for(U i=n;i--;) {
        total[i]=18+total[i+1];
        ends[i]=i+1;
        K key=0;
        for(U j=i;j<std::min(i+4,n);j++) {
            key=key<<16|text[j];
            U id=findEntry(key).id;
            if(!id) continue;
            double t=costs[id]+total[j+1];
            if(t<total[i]) { total[i]=t; ends[i]=j+1; }
        }
    }
    starts.clear();
    for(U i=0;i<n;i=ends[i]) starts.push_back(i);
}

void flushSpan() {
    U n=text.size();
    if (n>=3) {
        if(source) segment(n);
        starts.push_back(n);
        for(U i=1;i+1<starts.size();i++) {
            U pos=starts[i], end=starts[i+1];
            if(end-pos<2 || end-pos>4) continue;
            U id=findEntry(pack(pos,end)).id;
            if(!id) continue;
            // Use the nearest non-adjacent full word in the last nine
            // characters. The decoder visits every possible such bigram.
            U anchor=0;
            for(U j=i-1;j && pos-starts[j-1]<=9;--j) {
                if(starts[j]-starts[j-1]==2) {
                    anchor=U(pack(starts[j-1],starts[j]));
                    break;
                }
            }
            K h=pack(pos>4?pos-4:0,pos);
            U tag=(id<<2)|((source>0)<<1)|(end==n);
            auto &file=shards[(U(text[pos-1])*2654435761u)>>26];
            file.write(reinterpret_cast<const char*>(&h),8);
            file.write(reinterpret_cast<const char*>(&anchor),4);
            file.write(reinterpret_cast<const char*>(&tag),4);
            ++samples[source];
            terminal[source]+=(end==n);
        }
    }
    text.clear(); starts.clear();
}
void read(const std::string &s,bool vocab=false) {
    bool start=true;
    for(size_t i=0;i<s.size();++i) {
        unsigned char b=s[i];
        if(b==' ' && !source) {start=true;continue;}
        if(b>=0xe4 && b<=0xe9 && i+2<s.size()){
            U c=((b&15)<<12)|((s[i+1]&63)<<6)|(s[i+2]&63);
            i+=2;
            if(c>=0x4e00 && c<0xa000){
                if(start) starts.push_back(text.size());
                start=false; text.push_back(c);
                continue;
            }
        }
        if(vocab) {text.clear();starts.clear();return;}
        if(!text.empty()) flushSpan();
        start=true;
    }
    if(!vocab && !text.empty()) flushSpan();
}
}

int main(int argc,char** argv) {
    if(argc<5) return 1;
    std::ios::sync_with_stdio(false);
    std::cin.tie(nullptr);
    std::string line;
    for(int i=3;i<argc;++i) {
        std::ifstream input(argv[i]); if(!input) return 1;
        while(std::getline(input,line)){
            auto a=line.find('\t'),b=line.find('\t',a+1);
            if(a==line.npos || b==line.npos || line[0]=='#') continue;
            read(line.substr(a+1,b-a-1),true);
            if(!text.empty() && text.size()<=4) {
                K key=pack(0,text.size());
                double cost=std::log(80000000/std::max(1.,std::stod(line.substr(b+1))));
                auto &slot=findEntry(key);
                if(!slot.id){
                    if(words.size()>=750000) return 2;
                    slot={key,U(words.size())};
                    words.push_back(key); costs.push_back(cost);
                } else costs[slot.id]=std::min(cost,costs[slot.id]);
            }
            text.clear(); starts.clear();
        }
        if(input.bad()) return 1;
    }
    if(words.size()<200000) return 2;
    std::ofstream table("words",std::ios::binary);
    table.write(reinterpret_cast<char*>(words.data()),8*words.size());
    table.close();
    if(!table) return 3;
    for(size_t i=0;i<shards.size();i++) {
        shards[i].exceptions(std::ios::badbit|std::ios::failbit);
        shards[i].open("events-"+std::to_string(i),std::ios::binary);
    }
    while(std::getline(std::cin,line)) read(line);
    if(std::cin.bad()) return 4;
    std::cerr<<"chat "<<samples[0]<<" terminal "<<terminal[0]<<"\n";
    for(source=1;source<=2;source++) {
        std::ifstream input(argv[source]); if(!input) return 5;
        while(std::getline(input,line)) read(line);
        if(input.bad()) return 6;
        std::cerr<<argv[source]<<" "<<samples[source]<<" terminal "<<terminal[source]<<"\n";
    }
    for(auto &s:shards) s.close();
    return 0;
}
