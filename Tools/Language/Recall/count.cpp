// Terminal words following literal or discontinuous contexts in two public streams.
// Temporary packed events remain in RAM. Only repeated aggregates are exported.
#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <fstream>
#include <iostream>
#include <string>
#include <unordered_map>
#include <vector>
using U = uint32_t;
using K = uint64_t;
using namespace std;

vector<U> chars;
vector<unsigned> starts;
unordered_map<K,U> ids;
vector<K> words{0};
array<vector<K>,128> shards;
U domain;
void add(U key, U word) {
    auto &v=shards[(key*2654435761u)>>25];
    v.push_back((K(key)<<32)|(word<<1)|domain);
}
K pack(size_t a,size_t b){
    K key=0;
    while(a<b) key=key<<16|chars[a++];
    return key;
}
void finish() {
    if(starts.size()>=2) {
        size_t n=starts.back(), w=chars.size()-n;
        if(n>=2 && w>=2 && w<=4) {
            auto it=ids.find(pack(n,n+w));
            if(it!=ids.end()) {
                U term=it->second, last=chars[n-1];
                add(last,term);
                add(pack(n-2,n),term);
                // Skip one to five intervening characters. Suppress duplicate
                // observations of the same feature within a training span.
                for(size_t i=2;i<n && i<=6;i++) {
                    U token=chars[n-i-1];
                    bool seen=false;
                    for(size_t k=2;k<i;k++) seen|=token==chars[n-k-1];
                    if(!seen) add(((token+0x5200)<<16)|last,term);
                }
            }
        }
    }
    chars.clear(); starts.clear();
}
void parse(const string &s,bool vocab=false) {
    bool start=true;
    for(size_t i=0;i<s.size();++i) {
        unsigned char b=s[i];
        if(b==' ') {start=true;continue;}
        if(b>=0xe4&&b<=0xe9&&i+2<s.size()){
            U c=((b&15)<<12)|((s[i+1]&63)<<6)|(s[i+2]&63);
            i+=2;
            if(c>=0x4e00 && c<0xa000){
                if(start) starts.push_back(chars.size());
                start=false;
                chars.push_back(c);
                continue;
            }
        }
        if(vocab) {chars.clear();starts.clear();return;}
        finish(); start=true;
    }
    if(vocab) {
        if(chars.size()>=2 && chars.size()<=4) {
            K w=pack(0,chars.size());
            if(ids.emplace(w,words.size()).second) words.push_back(w);
        }
        chars.clear();starts.clear();
    } else finish();
}
template<typename T> void writeNumber(T n) { cout.write((const char*)&n,sizeof(n)); }
struct Pair {K word;U chat,article;};
int main(int argc,char**argv){
    ios::sync_with_stdio(false);
    if(argc<4) return 1;
    string row;
    for(int i=2;i<argc;i++){
        ifstream input(argv[i]); if(!input) return 1;
        while(getline(input,row)){
            auto a=row.find('\t'),b=row.find('\t',a+1);
            if(a!=string::npos && b!=string::npos && row[0]!='#') parse(row.substr(a+1,b-a-1),true);
        }
    }
    if(words.size()<200000) return 2;
    while(getline(cin,row)) parse(row);
    if(cin.bad()) return 3;
    cerr<<"chat done\n";
    ifstream articles(argv[1]); if(!articles) return 4;
    domain=1;
    while(getline(articles,row)) parse(row);
    if(articles.bad()) return 5;
    cerr<<"articles done\n";
    struct Entry {U key,base,size;};
    vector<Entry> table;
    vector<unsigned char> body;
    auto append=[&](K value,unsigned bytes) {
        for(unsigned j=0;j<bytes;++j) body.push_back(uint8_t(value>>(8*j)));
    };
    vector<Pair> candidates;
    for(auto &v:shards){
        sort(v.begin(),v.end());
        for(size_t i=0;i<v.size();){
            U key=v[i]>>32;
            candidates.clear();
            U count[2]{};
            while(i<v.size() && v[i]>>32==key) {
                U id=U(v[i])>>1;
                U c[2]{};
                do {++c[v[i]&1]; ++count[v[i]&1]; ++i;}
                while(i<v.size() && v[i]>>32==key && U(v[i])>>1==id);
                if(c[0]+c[1]>=3) candidates.push_back({words[id],c[0],c[1]});
            }
            if(candidates.empty()) continue;
            size_t n=min<size_t>(key<65536?48:key>=0xa0000000?5:14,candidates.size());
            auto score=[&](const Pair &p) {
                return p.chat/(count[0]+60.)+p.article/(count[1]+45.);
            };
            partial_sort(candidates.begin(),candidates.begin()+n,candidates.end(),[&](auto a,auto b){
                return score(a)!=score(b)?score(a)>score(b):a.word<b.word;
            });
            table.push_back({key,U(body.size()),U(n)});
            for(unsigned j=0;j<n;++j) {
                auto p=candidates[j];
                append(p.word,8);
                auto quantize=[](U c,U total) -> U {
                    return c ? lround(sqrt((c-0.8)/(total+32.))*60000) : 0u;
                };
                append(quantize(p.chat,count[0]),2);
                append(quantize(p.article,count[1]),2);
            }
        }
        vector<K>().swap(v);
    }
    auto hash=[](U key){return (key*2654435761u)>>13;};
    sort(table.begin(),table.end(),[&](auto a,auto b){
        return hash(a.key)!=hash(b.key)?hash(a.key)<hash(b.key):a.key<b.key;
    });
    writeNumber(U(0x3159424b));writeNumber(U(table.size()));writeNumber(U(body.size()));
    U i=0;
    for(U j=0;j<=(1<<19);++j){
        while(i<table.size() && hash(table[i].key)<j) ++i;
        writeNumber(i);
    }
    for(auto e:table){writeNumber(e.key);writeNumber(e.base);writeNumber(e.size);}
    cout.write((char*)body.data(),body.size());
    cerr<<table.size()<<" keys, "<<body.size()/12<<" relations\n";
    return cout.bad()?6:0;
}
