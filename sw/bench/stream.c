// Sequential read-modify-write over a 16 KiB array, 4 passes: capacity misses
// whenever the data cache is smaller than the array; long lines help.
#define N 4096
static int v[N];

int main(void) {
    for (int i = 0; i < N; i++) v[i] = i;
    int sum = 0;
    for (int pass = 0; pass < 4; pass++)
        for (int i = 0; i < N; i++) {
            v[i] = v[i] * 3 + pass;
            sum += v[i];
        }
    return sum;
}
