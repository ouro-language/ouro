#include <stddef.h>
#include <stdint.h>

#if !defined(_WIN64) || !(defined(__x86_64__) || defined(_M_X64))
#error This fixture requires Windows x86-64.
#endif

#define BYTE_RECORD(n) \
    typedef struct { uint8_t bytes[n]; } bytes##n; \
    _Static_assert(sizeof(bytes##n) == n, "byte record width"); \
    __declspec(dllexport) bytes##n value_bytes##n(bytes##n value) \
    { \
        for (size_t i = 0; i < n; ++i) \
            value.bytes[i] ^= (uint8_t)(0x81u + 7u * i); \
        return value; \
    }

BYTE_RECORD(1)
BYTE_RECORD(2)
BYTE_RECORD(3)
BYTE_RECORD(4)
BYTE_RECORD(8)

typedef union { uint64_t bits; double number; } value_union;
_Static_assert(sizeof(value_union) == 8, "union width");

__declspec(dllexport) value_union value_union8(value_union value)
{
    value.bits ^= UINT64_C(0xff00ff00ff00ff00);
    return value;
}

#pragma pack(push, 1)
typedef struct { uint8_t tag; uint32_t word; } packed_word;
#pragma pack(pop)
_Static_assert(sizeof(packed_word) == 5 && offsetof(packed_word, word) == 1, "packed word layout");

__declspec(dllexport) packed_word value_packed5(packed_word value)
{
    value.tag += 1;
    value.word ^= UINT32_C(0xff00ff00);
    return value;
}

typedef struct { uint64_t a, b, c; } triple;
_Static_assert(sizeof(triple) == 24 && offsetof(triple, c) == 16, "three 64-bit words");

__declspec(dllexport) triple value_triple(uint64_t a, triple value, uint64_t b, uint64_t c, uint64_t d)
{
    volatile uint64_t *field = &value.a;
    *field += a + d;
    value.b ^= b;
    value.c -= c;
    return value;
}
