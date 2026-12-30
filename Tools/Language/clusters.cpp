// Small spherical k-means for the no-key shortlist. Only the output vectors
// are used. Input is a frequency-sorted list of KBR1 records.
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <vector>

namespace {
constexpr int K=128;
struct Word {
    uint64_t key;
    uint16_t frequency, prior;
    float scale;
    int8_t value[128];
};
struct Vector {
    float v[128]{};
    void normalize(int n) {
        float norm=0;
        for (int i=0;i<n;++i) norm+=v[i]*v[i];
        float inv=1/std::sqrt(std::max(0.000001f,norm));
        for (int i=0;i<n;++i) v[i]*=inv;
    }
};
}
int main(int argc,char** argv) {
    if (argc!=2) return 1;
    const int n=std::atoi(argv[1]);
    if (n<=0 || n>128) return 1;
    Word word;
    std::vector<Vector> vectors;
    while (std::fread(&word,16+n,1,stdin)==1) {
        Vector x;
        for (int i=0;i<n;++i) x.v[i]=word.value[i];
        x.normalize(n);
        vectors.push_back(x);
    }
    if (std::ferror(stdin) || vectors.size()<K) return 2;
    std::vector<Vector> centers(vectors.begin(),vectors.begin()+K);
    std::vector<int> labels(vectors.size());
    for (int step=0;step<12;++step) {
        std::vector<Vector> sums(K);
        for (size_t i=0;i<vectors.size();++i) {
            float best=-2;
            for (int j=0;j<K;++j) {
                float dot=0;
                for (int d=0;d<n;++d) dot+=vectors[i].v[d]*centers[j].v[d];
                if (dot>best) { best=dot; labels[i]=j; }
            }
            for (int d=0;d<n;++d) sums[labels[i]].v[d]+=vectors[i].v[d];
        }
        for (int j=0;j<K;++j) sums[j].normalize(n);
        centers.swap(sums);
    }
    for (auto& center:centers) if (std::fwrite(center.v,4,n,stdout)!=size_t(n)) return 3;
    if (std::fwrite(labels.data(),4,labels.size(),stdout)!=labels.size()) return 3;
}
