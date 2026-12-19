#ifndef BK_VOTES_H
#define BK_VOTES_H

#include <vector>

namespace bk {

class Votes {
public:
    explicit Votes(int classes);
    void clear();
    void add(int cls);
    long size() const { return n_; }
    int winner(int keep = -1) const;
private:
    std::vector<long> count_, first_;
    long n_ = 0;
};

}  // namespace bk

#endif
