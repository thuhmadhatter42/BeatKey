#include "votes.h"

#include <algorithm>
#include <string>

#include "error.h"

namespace bk {

Votes::Votes(int classes) : count_((size_t)classes, 0L), first_((size_t)classes, 0L) {}

void Votes::clear() {
    std::fill(count_.begin(), count_.end(), 0L);
    std::fill(first_.begin(), first_.end(), 0L);
    n_ = 0;
}

void Votes::add(int cls) {
    if (cls < 0 || cls >= (int)count_.size()) throw Error("a vote outside 0.." + std::to_string(count_.size() - 1) + " was cast");
    if (count_[(size_t)cls] == 0) first_[(size_t)cls] = n_;
    count_[(size_t)cls]++;
    n_++;
}

int Votes::winner(int keep) const {
    int best = -1;
    for (int c = 0; c < (int)count_.size(); c++) {
        const long n = count_[(size_t)c];
        if (n == 0) continue;
        if (best < 0 || n > count_[(size_t)best] || (n == count_[(size_t)best] && first_[(size_t)c] < first_[(size_t)best])) best = c;
    }
    if (best < 0) throw Error("no votes to count");
    if (keep >= 0 && keep < (int)count_.size() && count_[(size_t)keep] == count_[(size_t)best]) return keep;
    return best;
}

}  // namespace bk
