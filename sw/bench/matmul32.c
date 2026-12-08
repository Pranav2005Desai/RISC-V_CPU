// 32x32 integer matrix multiply: 12 KiB working set, larger than the
// default data cache, with a column walk through b (stride 128 bytes).
#define N 32
static int a[N][N], b[N][N], c[N][N];

int main(void) {
    unsigned seed = 3;
    for (int i = 0; i < N; i++)
        for (int j = 0; j < N; j++) {
            seed = seed * 1103515245u + 12345u;
            a[i][j] = (int)(seed >> 16) & 0xFF;
            seed = seed * 1103515245u + 12345u;
            b[i][j] = (int)(seed >> 16) & 0xFF;
        }
    for (int i = 0; i < N; i++)
        for (int j = 0; j < N; j++) {
            int s = 0;
            for (int k = 0; k < N; k++) s += a[i][k] * b[k][j];
            c[i][j] = s;
        }
    int sum = 0;
    for (int i = 0; i < N; i++)
        for (int j = 0; j < N; j++) sum ^= c[i][j] + i * j;
    return sum;
}
