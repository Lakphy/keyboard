// Offline word-pair statistics for conversational and expository text.
// Partition by source word so no in-memory all-pairs matrix is needed.
#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <fstream>
#include <iostream>
#include <string>
#include <unordered_map>
#include <vector>

namespace {
using K = uint64_t;
using U = uint32_t;
constexpr size_t shards=24;
struct Word {
    K text;
    double cost;
    U seen[2]{};
};
struct Pair { U left, right, data[2][3]; };
std::array<std::ofstream,shards> files;
std::vector<Word> words(1);
std::unordered_map<K,U> dictionary;
std::vector<U> chars, tokens;
std::vector<bool> boundary;
std::vector<double> cost;
std::vector<U> nextToken;
uint64_t events=0;
int domain=0;
bool samples=false;
K pack(size_t i,size_t end) {
    if (end-i>4) return 0;
    K word=0;
    while (i<end) word=word<<16 | chars[i++];
    return word;
}
U id(K key) {
    auto it=dictionary.find(key);
    return it==dictionary.end()?0:it->second;
}
void segment() {
    size_t n=chars.size();
    // Use supplied segmentation for chat. The encyclopedia needs an
    // offline shortest-path pass based on the same frozen phonetic lexicon.
    if (!domain) {
        for (size_t i=0,end;i<n;i=end) {
            end=i+1;
            while (end<n && !boundary[end]) ++end;
            tokens.push_back(id(pack(i,end)));
        }
        return;
    }
    cost.resize(n+1);
    cost[n]=0;
    nextToken.resize(n);
    for (size_t i=n;i-- >0;) {
        K word=0;
        cost[i]=cost[i+1]+18;
        nextToken[i]=0;
        for (size_t j=i;j<std::min(i+4,n);++j) {
            word=word<<16 | chars[j];
            U w=id(word);
            if (!w) continue;
            double trial=cost[j+1]+words[w].cost;
            if (trial<cost[i]) { cost[i]=trial; nextToken[i]=w; }
        }
    }
    for (size_t i=0;i<n;) {
        U w=nextToken[i];
        tokens.push_back(w);
        i+=w ? 4-__builtin_clzll(words[w].text)/16 : 1;
    }
}
void finish() {
    if (chars.size()>=2) {
        segment();
        if (samples) {
            // Emit the preceding characters in reverse order. Unknown chat
            // words can span multiple characters, so follow the supplied
            // word boundaries even when the target has no dictionary ID.
            size_t i=0;
            for (U w:tokens) {
                if (i && w && words[w].text>65535) {
                    uint16_t previous[12]{};
                    for (size_t j=0;j<i && j<12;++j) previous[j]=chars[i-1-j];
                    std::cout.write(reinterpret_cast<char*>(&words[w].text),8);
                    std::cout.write(reinterpret_cast<char*>(previous),24);
                    ++events;
                }
                if (domain) i+=w ? 4-__builtin_clzll(words[w].text)/16 : 1;
                else { ++i; while (i<chars.size() && !boundary[i]) ++i; }
            }
            tokens.clear(); chars.clear(); boundary.clear();
            return;
        }
        for (size_t i=0;i<tokens.size();++i) {
            U w=tokens[i];
            if (!w) continue;
            ++words[w].seen[domain];
            size_t span=0;
            for (size_t j=i;j>0 && span<10 && i-j<5;) {
                U prev=tokens[--j];
                if (!prev) break;
                const bool direct=j+1==i;
                const K key=words[prev].text;
                span+=4-__builtin_clzll(key)/16;
                if (prev==w || (!direct && (key<=65535 || words[w].text<=65535))) continue;
                if (!direct && std::find(tokens.begin()+j+1,tokens.begin()+i,prev)!=tokens.begin()+i) continue;
                const K flags=(domain<<2) | (direct ? (i+1==tokens.size()) : 2);
                K event=K(prev)<<32 | K(w)<<3 | flags;
                files[prev%shards].write(reinterpret_cast<char*>(&event),8);
                ++events;
            }
        }
    }
    tokens.clear(); chars.clear(); boundary.clear();
}
void read(const std::string& line,bool vocab) {
    bool start=true;
    for (size_t i=0;i<line.size();++i) {
        auto b=static_cast<unsigned char>(line[i]);
        if (b==' ') { start=true; continue; }
        if (b>=0xe4 && b<=0xe9 && i+2<line.size()) {
            U c=((b&15)<<12)|((line[i+1]&63)<<6)|(line[i+2]&63);
            i+=2;
            if (c>=0x4e00 && c<0xa000) {
                chars.push_back(c); boundary.push_back(start); start=false; continue;
            }
        }
        if (vocab) { chars.clear(); boundary.clear(); return; }
        if (!chars.empty()) finish();
    }
    if (!vocab) finish();
}
void summarize(std::vector<K>& rows) {
    std::sort(rows.begin(),rows.end());
    for (size_t i=0,j;i<rows.size();i=j) {
        K key=rows[i]>>3;
        Pair pair{U(rows[i]>>32),U(rows[i])>>3,{}};
        j=i;
        do {
            U flag=rows[j++]&7;
            auto& c=pair.data[flag>>2];
            if ((flag&3)<2) { ++c[0]; c[1]+=flag&1; }
            else ++c[2];
        } while (j<rows.size() && rows[j]>>3==key);
        if (j-i>=3) std::cout.write(reinterpret_cast<char*>(&pair),sizeof(pair));
    }
}
}
int main(int argc,char** argv) {
    const bool written=argc>1 && std::string(argv[1])=="--segment";
    samples=argc>1 && std::string(argv[1])=="--samples";
    if (written || samples) {
        --argc; ++argv;
        std::cout.exceptions(std::ios::badbit|std::ios::failbit);
    }
    if (argc<3) return 1;
    std::ios::sync_with_stdio(false);
    std::string line;
    for (int arg=2;arg<argc;++arg) {
        std::ifstream input(argv[arg]);
        if (!input) return 1;
        while (std::getline(input,line)) {
            auto a=line.find('\t'),b=line.find('\t',a+1);
            if (a==line.npos || b==line.npos || line[0]=='#') continue;
            read(line.substr(a+1,b-a-1),true);
            K key=pack(0,chars.size());
            if (key) {
                double freq=std::max(1.0,std::stod(line.substr(b+1)));
                double value=std::log(80000000/freq);
                U w=id(key);
                if (w) words[w].cost=std::min(words[w].cost,value);
                else { dictionary[key]=words.size(); words.push_back({key,value,{}}); }
            }
            chars.clear();boundary.clear();
        }
        if (input.bad()) return 1;
    }
    if (words.size()<2) return 1;
    if (written) {
        // zh.txt has one normalized Hanzi span per line. Keep the very
        // same word boundaries when training the separate written domain.
        domain=1;
        std::ifstream input(argv[1]);
        if (!input) return 1;
        while (std::getline(input,line)) {
            read(line,true);
            if (line.size()!=3*chars.size()) return 2;
            segment();
            size_t offset=0;
            for (U token:tokens) {
                size_t size=3*(token ? 4-__builtin_clzll(words[token].text)/16 : 1);
                if (offset+size>line.size()) return 2;
                if (offset) std::cout.put(' ');
                std::cout.write(line.data()+offset,size);
                offset+=size;
            }
            if (offset!=line.size()) return 2;
            std::cout.put('\n');
            chars.clear(); boundary.clear(); tokens.clear();
        }
        return input.bad() ? 2 : 0;
    }
    if (!samples) for (size_t i=0;i<shards;++i) {
        files[i].exceptions(std::ios::badbit|std::ios::failbit);
        files[i].open("rows-"+std::to_string(i),std::ios::binary);
    }
    while (std::getline(std::cin,line)) read(line,false);
    if (std::cin.bad()) return 2;
    std::cerr<<"Chat events: "<<events<<"\n";
    domain=1;
    std::ifstream articles(argv[1]);
    if (!articles) return 1;
    while (std::getline(articles,line)) read(line,false);
    if (articles.bad()) return 2;
    std::cerr<<"All events: "<<events<<"\n";
    if (samples) return 0;
    for (auto& file:files) file.close();
    std::cout.exceptions(std::ios::badbit|std::ios::failbit);
    U count=words.size();
    std::cout.write(reinterpret_cast<char*>(&count),4);
    std::cout.write(reinterpret_cast<char*>(words.data()),words.size()*sizeof(Word));
    for (size_t i=0;i<shards;++i) {
        auto path="rows-"+std::to_string(i);
        std::ifstream input(path,std::ios::binary|std::ios::ate);
        input.exceptions(std::ios::badbit|std::ios::failbit);
        auto bytes=input.tellg();
        std::vector<K> rows(size_t(bytes)/8);
        input.seekg(0);
        if (bytes) input.read(reinterpret_cast<char*>(rows.data()),bytes);
        input.close(); std::remove(path.c_str());
        summarize(rows);
    }
}
