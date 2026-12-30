#include <stdint.h>

#if defined(__x86_64__) || defined(_M_X64)
#include <emmintrin.h>
#include <string.h>

#ifdef _WIN64
#define OURO_SIMD_EXPORT __declspec(dllexport)
#else
#define OURO_SIMD_EXPORT
#endif

enum simd_operation {
	U32_ADD, U32_SUB, U32_MUL, U32_AND, U32_OR, U32_XOR,
	F32_ADD, F32_SUB, F32_MUL, F32_DIV
};

enum simd_status {
	SIMD_OK, SIMD_COUNT_OVERFLOW, SIMD_INVALID_LEFT, SIMD_INVALID_RIGHT,
	SIMD_INVALID_OUTPUT, SIMD_PARTIAL_OVERLAP, SIMD_INVALID_OPERATION
};

static int buffer_fits(const void *p, size_t capacity, size_t bytes)
{
	return p != NULL && bytes <= capacity && bytes - 1 <= UINTPTR_MAX - (uintptr_t)p;
}

static int partial_overlap(const void *a, const void *b, size_t bytes)
{
	uintptr_t x = (uintptr_t)a;
	uintptr_t y = (uintptr_t)b;
	return x != y && (x < y ? y - x : x - y) < bytes;
}

static __m128i multiply_u32(__m128i a, __m128i b)
{
	__m128i even = _mm_mul_epu32(a, b);
	__m128i odd = _mm_mul_epu32(_mm_srli_si128(a, 4), _mm_srli_si128(b, 4));
	return _mm_unpacklo_epi32(_mm_shuffle_epi32(even, _MM_SHUFFLE(2, 0, 2, 0)),
				 _mm_shuffle_epi32(odd, _MM_SHUFFLE(2, 0, 2, 0)));
}

#define SIMD_APPLY(expression) do { \
	for (size_t offset = 0; offset < bytes; offset += 16) { \
		__m128i a, b, result; \
		memcpy(&a, left + offset, 16); \
		memcpy(&b, right + offset, 16); \
		result = (expression); \
		memcpy(output + offset, &result, 16); \
	} \
	return SIMD_OK; \
} while (0)

#define SIMD_FLOAT(operation) _mm_castps_si128(operation(_mm_castsi128_ps(a), _mm_castsi128_ps(b)))

OURO_SIMD_EXPORT uint32_t ouro_simd_apply(uint32_t operation, size_t vectors,
	const unsigned char *left, size_t left_bytes, const unsigned char *right, size_t right_bytes,
	unsigned char *output, size_t output_bytes)
{
	size_t bytes;
	if (operation > F32_DIV)
		return SIMD_INVALID_OPERATION;
	if (vectors == 0)
		return SIMD_OK;
	if (vectors > SIZE_MAX / 16)
		return SIMD_COUNT_OVERFLOW;
	bytes = 16 * vectors;
	if (!buffer_fits(left, left_bytes, bytes))
		return SIMD_INVALID_LEFT;
	if (!buffer_fits(right, right_bytes, bytes))
		return SIMD_INVALID_RIGHT;
	if (!buffer_fits(output, output_bytes, bytes))
		return SIMD_INVALID_OUTPUT;
	if (partial_overlap(output, left, bytes) || partial_overlap(output, right, bytes))
		return SIMD_PARTIAL_OVERLAP;

	switch (operation) {
	case U32_ADD: SIMD_APPLY(_mm_add_epi32(a, b));
	case U32_SUB: SIMD_APPLY(_mm_sub_epi32(a, b));
	case U32_MUL: SIMD_APPLY(multiply_u32(a, b));
	case U32_AND: SIMD_APPLY(_mm_and_si128(a, b));
	case U32_OR:  SIMD_APPLY(_mm_or_si128(a, b));
	case U32_XOR: SIMD_APPLY(_mm_xor_si128(a, b));
	case F32_ADD: SIMD_APPLY(SIMD_FLOAT(_mm_add_ps));
	case F32_SUB: SIMD_APPLY(SIMD_FLOAT(_mm_sub_ps));
	case F32_MUL: SIMD_APPLY(SIMD_FLOAT(_mm_mul_ps));
	case F32_DIV: SIMD_APPLY(SIMD_FLOAT(_mm_div_ps));
	default: return SIMD_INVALID_OPERATION;
	}
}
#endif
