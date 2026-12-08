// Trial-division prime count below 2000: dominated by REMU, so it shows the
// cost of the iterative divider.
int main(void) {
    int count = 0;
    for (unsigned n = 2; n < 2000; n++) {
        int prime = 1;
        for (unsigned d = 2; d * d <= n; d++)
            if (n % d == 0) { prime = 0; break; }
        count += prime;
    }
    return count;
}
