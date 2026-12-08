// Insertion sort of 256 integers: data-dependent branches and loads.
#define N 256
static int v[N];

int main(void) {
    unsigned seed = 7;
    for (int i = 0; i < N; i++) {
        seed = seed * 1664525u + 1013904223u;
        v[i] = (int)seed;
    }
    for (int i = 1; i < N; i++) {
        int x = v[i], j = i - 1;
        while (j >= 0 && v[j] > x) {
            v[j + 1] = v[j];
            j--;
        }
        v[j + 1] = x;
    }
    int ok = 1;
    for (int i = 1; i < N; i++) ok &= v[i - 1] <= v[i];
    return ok ? v[N / 2] : -1;
}
