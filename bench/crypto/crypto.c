/* Compile for the guest with an Alpine AArch64 C compiler and -lcrypto. */
#include <openssl/crypto.h>
#include <openssl/evp.h>
#include <openssl/provider.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/auxv.h>
#include <time.h>

static unsigned char input[16384], output[sizeof(input) + EVP_MAX_BLOCK_LENGTH];
static unsigned char key[16], iv[12];

static void check(int ok)
{
    if (!ok) {
        fputs("crypto benchmark failed\n", stderr);
        exit(1);
    }
}

static void hex(char *dest, const unsigned char *src, size_t n)
{
    for (size_t i = 0; i < n; i++)
        sprintf(dest + 2 * i, "%02x", src[i]);
}

static void gcm(const EVP_CIPHER *cipher, size_t size, size_t repetitions, char *tag)
{
    unsigned char bytes[16];
    int written;
    EVP_CIPHER_CTX *ctx = EVP_CIPHER_CTX_new();
    check(ctx && EVP_EncryptInit_ex(ctx, cipher, NULL, key, iv));
    for (size_t i = 0; i < repetitions; i++)
        check(EVP_EncryptUpdate(ctx, output, &written, input, (int)size) && written == (int)size);
    check(EVP_EncryptFinal_ex(ctx, output + written, &written));
    check(EVP_CIPHER_CTX_ctrl(ctx, EVP_CTRL_GCM_GET_TAG, sizeof(bytes), bytes));
    hex(tag, bytes, sizeof(bytes));
    EVP_CIPHER_CTX_free(ctx);
}

static void sha(const EVP_MD *md, const void *buf, size_t size, size_t repetitions, char *digest)
{
    EVP_MD_CTX *ctx = EVP_MD_CTX_new();
    unsigned char bytes[EVP_MAX_MD_SIZE];
    unsigned int length;
    check(ctx && EVP_DigestInit_ex(ctx, md, NULL));
    for (size_t i = 0; i < repetitions; i++)
        check(EVP_DigestUpdate(ctx, buf, size));
    check(EVP_DigestFinal_ex(ctx, bytes, &length) && length == 32);
    hex(digest, bytes, length);
    EVP_MD_CTX_free(ctx);
}

static double seconds(void)
{
    struct timespec t;
    check(clock_gettime(CLOCK_MONOTONIC, &t) == 0);
    return t.tv_sec + t.tv_nsec / 1e9;
}

int main(int argc, char **argv)
{
    const size_t rounds = 256;
    int aes = argc == 2 && !strcmp(argv[1], "gcm");
    if (!aes && !(argc == 2 && !strcmp(argv[1], "sha256")))
        return 2;
    EVP_CIPHER *cipher = EVP_CIPHER_fetch(NULL, "AES-128-GCM", NULL);
    EVP_MD *md = EVP_MD_fetch(NULL, "SHA256", NULL);
    check(cipher && md);
    char result[65], ciphertext[33];
    gcm(cipher, 16, 1, result);
    hex(ciphertext, output, 16);
    check(!strcmp(ciphertext, "0388dace60b6a392f328c2b971b2fe78"));
    check(!strcmp(result, "ab6e47d42cec13bdf53a67b21257bddf"));
    sha(md, "abc", 3, 1, result);
    check(!strcmp(result, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"));
    printf("library=%s provider=%s hwcap=%lx\n", OpenSSL_version(OPENSSL_VERSION),
           OSSL_PROVIDER_get0_name(aes ? EVP_CIPHER_get0_provider(cipher) : EVP_MD_get0_provider(md)),
           getauxval(AT_HWCAP));
    /* Resolve offsets of code sampled during this invocation, even with ASLR. */
    FILE *maps = fopen("/proc/self/maps", "r");
    if (maps) {
        char line[512];
        while (fgets(line, sizeof(line), maps))
            if (strstr(line, "r-x") && strstr(line, "libcrypto"))
                printf("code %s", line);
        fclose(maps);
    }
    for (int pass = 0; pass <= 3; pass++) {
        size_t count = pass ? rounds : 16;
        double start = seconds();
        if (aes)
            gcm(cipher, sizeof(input), count, result);
        else
            sha(md, input, sizeof(input), count, result);
        double elapsed = seconds() - start;
        const char *expected = aes
            ? (pass ? "f0bb00cf0390938fe97e244038d5e343" : "1c566a60a978a81878881ccaf3fd0e9c")
            : (pass ? "bb9f8df61474d25e71fa00722318cd387396ca1736605e1248821cc0de3d3af8"
                    : "8a39d2abd3999ab73c34db2476849cddf303ce389b35826850f9a700589b4a90");
        check(!strcmp(result, expected));
        printf("algorithm=%s pass=%d bytes=%zu seconds=%.6f result=%s\n",
               argv[1], pass, count * sizeof(input), elapsed, result);
        fflush(stdout);
    }
    EVP_MD_free(md);
    EVP_CIPHER_free(cipher);
    return 0;
}
