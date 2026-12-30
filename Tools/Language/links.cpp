// Training only. Accumulate dictionary words following a suffix, a word
// separated by a short gap, and the combination of both. No sentence is saved.
#include <algorithm>
#include <array>
#include <cstdint>
#include <fstream>
#include <iostream>
#include <string>
#include <unordered_set>
#include <vector>

namespace {
using K = uint64_t;
using U = uint32_t;
constexpr size_t shards = 32;
constexpr K topic = K(1) << 48, gap = K(2) << 48;
constexpr K multiplier = 0x9e3779b97f4a7c15ULL;
struct Event { K context, term; };
struct Count { K term; U hits, final; };
static_assert(sizeof(Event)==16 && sizeof(Count)==16);
std::array<std::ofstream, shards> files;
std::unordered_set<K> dictionary;
std::vector<U> span;
std::vector<bool> boundary;
uint64_t tokens = 0, rows = 0;
// Written backoff only looks up two- and three-character literal suffixes.
bool adjacentOnly = false;
constexpr size_t alphabet = 0xa000 - 0x4e00;
std::array<U,alphabet> seenChar{}, standalone{}, terminal{};

K pack(size_t first, size_t end) {
    K key=0;
    while (first<end) key=(key<<16) | span[first++];
    return key;
}

void emit(K key, K word) {
    Event e{key,word};
    files[(key*multiplier)>>59].write(reinterpret_cast<const char*>(&e),sizeof(e));
    ++rows;
}

void finish() {
    size_t n=span.size();
    for (size_t i=1; i<n; ++i) {
        size_t pos=span[i]-0x4e00;
        ++seenChar[pos];
        if (i+1==n) ++terminal[pos];
        if (boundary[i] && (i+1==n || boundary[i+1])) ++standalone[pos];
    }
    for (size_t i=1; i+1<n; ++i) {
        if (!boundary[i]) continue;
        // Prefer whole segmented words. A dictionary compound made of
        // multiple consecutive tokens contributes weaker evidence.
        for (size_t width=2; width<=4 && i+width<=n; ++width) {
            if (i+width!=n && !boundary[i+width]) continue;
            K w = pack(i,i+width);
            if (!dictionary.count(w)) continue;
            bool whole = true;
            for (size_t j=i+1;j<i+width;++j) whole &= !boundary[j];
            // Fifteen bits per Hanzi leave room for two boundary flags.
            K value = 0;
            for (size_t j=i;j<i+width;++j) value = (value<<15) | (span[j]-0x4dff);
            value = (value<<2) | (whole ? 2 : 0) | (i+width==n);
            ++tokens;
            for (size_t length=adjacentOnly ? 2 : 1;length<=3 && length<=i;++length)
                emit(pack(i-length,i),value);
            if (adjacentOnly) continue;
            // Conditioned triggers are lexical units, not arbitrary
            // overlapping substrings. Training uses explicit boundaries.
            K seen[8];
            size_t used = 0;
            for (size_t end=i-1; end>0 && i-end<=6; --end) {
                if (!boundary[end]) continue;
                size_t first = end-1;
                if (!boundary[first] && first>0) --first;
                if (!boundary[first]) continue;
                K token=pack(first,end);
                if (std::find(seen,seen+used,token)!=seen+used) continue;
                seen[used++]=token;
                emit(gap | (token<<16) | span[i-1],value);
                if (token>65535) emit(topic | token,value);
            }
        }
    }
    span.clear();
    boundary.clear();
}

void read(const std::string& line, bool vocab) {
    bool start=true;
    for (size_t i=0;i<line.size();++i) {
        auto b=static_cast<unsigned char>(line[i]);
        if (b==' ') { start=true; continue; }
        if (b>=0xe4 && b<=0xe9 && i+2<line.size()) {
            U c = ((b & 15)<<12) | ((line[i+1] & 63)<<6) | (line[i+2] & 63);
            i+=2;
            if (c>=0x4e00 && c<0xa000) {
                span.push_back(c);
                boundary.push_back(start);
                start=false;
                continue;
            }
        }
        if (vocab) { span.clear(); boundary.clear(); return; }
        if (!span.empty()) finish();
        start=true;
    }
    if (vocab) {
        if (span.size()>=2 && span.size()<=4) dictionary.insert(pack(0,span.size()));
        span.clear();
        boundary.clear();
    } else finish();
}

void summarize(std::vector<Event>& data) {
    std::sort(data.begin(),data.end(),[](auto a,auto b) {
        return a.context!=b.context ? a.context < b.context : a.term < b.term;
    });
    std::vector<Count> counts;
    for (size_t i=0,j;i<data.size();i=j) {
        K key=data[i].context;
        j=i;
        counts.clear();
        U total=0;
        while (j<data.size() && data[j].context==key) {
            K word=data[j].term>>2;
            U hits=0,final=0,seen=0;
            do {
                U flags=data[j].term&3;
                U weight=(flags&2) ? 4 : 1;
                hits+=weight;
                if (flags&1) final+=weight;
                ++seen;
                ++j;
            } while (j<data.size() && data[j].context==key && data[j].term>>2==word);
            total+=hits;
            if (seen>=2) counts.push_back({word,hits,final});
        }
        if (counts.empty() || total<12) continue;
        U size=static_cast<U>(std::min<size_t>(counts.size(),64));
        std::partial_sort(counts.begin(),counts.begin()+size,counts.end(),[](Count a,Count b) {
            U x=a.hits+a.final,y=b.hits+b.final;
            return x==y ? a.term<b.term : x>y;
        });
        std::cout.write(reinterpret_cast<char*>(&key),8);
        std::cout.write(reinterpret_cast<char*>(&total),4);
        std::cout.write(reinterpret_cast<char*>(&size),4);
        std::cout.write(reinterpret_cast<char*>(counts.data()),size*sizeof(Count));
    }
}
}

int main(int argc,char** argv) {
    std::ios::sync_with_stdio(false);
    std::string line;
    adjacentOnly=argc>1 && std::string(argv[1])=="--adjacent-only";
    for (int arg=adjacentOnly ? 2 : 1;arg<argc;++arg) {
        std::ifstream file(argv[arg]);
        if (!file) return 1;
        while (std::getline(file,line)) {
            auto a=line.find('\t'), b=line.find('\t',a+1);
            if (a==line.npos || b==line.npos || line[0]=='#') continue;
            read(line.substr(a+1,b-a-1),true);
        }
        if (file.bad()) return 1;
    }
    if (dictionary.empty()) return 2;
    for (size_t i=0;i<shards;++i) {
        files[i].exceptions(std::ios::failbit|std::ios::badbit);
        files[i].open("pairs-"+std::to_string(i),std::ios::binary);
    }
    while (std::getline(std::cin,line)) read(line,false);
    if (std::cin.bad()) return 3;
    for (auto& f:files) f.close();
    std::cerr << tokens << " terms, " << rows << " events\n";
    std::cout.exceptions(std::ios::failbit|std::ios::badbit);
    std::cout.write("KLC1",4);
    for (size_t i=0;i<alphabet;++i) {
        double rate=seenChar[i]<20 ? 0.35 : (standalone[i]+0.5*terminal[i])/seenChar[i];
        std::cout.put(static_cast<char>(std::min(255.0,rate*255.0+0.5)));
    }
    for (size_t i=0;i<shards;++i) {
        auto path="pairs-"+std::to_string(i);
        std::ifstream input(path,std::ios::binary|std::ios::ate);
        input.exceptions(std::ios::failbit|std::ios::badbit);
        size_t size=input.tellg();
        if (size%sizeof(Event)) return 4;
        std::vector<Event> events(size/sizeof(Event));
        input.seekg(0);
        if (size) input.read(reinterpret_cast<char*>(events.data()),size);
        input.close();
        std::remove(path.c_str());
        summarize(events);
    }
}
