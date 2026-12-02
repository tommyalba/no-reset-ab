def is_sorted(xs):
    # BUG: returns True for descending lists too
    return all(xs[i] <= xs[i+1] for i in range(len(xs)-1)) or \
           all(xs[i] >= xs[i+1] for i in range(len(xs)-1))
