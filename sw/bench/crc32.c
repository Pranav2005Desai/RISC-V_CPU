// Bitwise CRC-32 over 1 KiB: shifts, XOR and short branches.
static unsigned char buf[1024];

int main(void) {
    for (int i = 0; i < 1024; i++) buf[i] = (unsigned char)(i * 7 + 3);
    unsigned crc = 0xFFFFFFFFu;
    for (int i = 0; i < 1024; i++) {
        crc ^= buf[i];
        for (int k = 0; k < 8; k++)
            crc = (crc >> 1) ^ (0xEDB88320u & -(crc & 1u));
    }
    return (int)~crc;
}
