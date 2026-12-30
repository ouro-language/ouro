#include <stdint.h>

#if defined(_WIN64)
#define WIN32_LEAN_AND_MEAN
#include <windows.h>

typedef char ouro_win64_atomic_widths[
	(sizeof(LONG) == sizeof(uint32_t) && sizeof(LONG64) == sizeof(uint64_t)) ? 1 : -1];

__declspec(dllexport) LONG ouro_atomic_load32(volatile LONG *cell)
{
	return InterlockedCompareExchange(cell, 0, 0);
}

__declspec(dllexport) void ouro_atomic_store32(volatile LONG *cell, LONG value)
{
	InterlockedExchange(cell, value);
}

__declspec(dllexport) LONG ouro_atomic_fetch_add32(volatile LONG *cell, LONG delta)
{
	return InterlockedExchangeAdd(cell, delta);
}

__declspec(dllexport) LONG ouro_atomic_compare_exchange32(volatile LONG *cell, LONG expected, LONG desired)
{
	return InterlockedCompareExchange(cell, desired, expected);
}

__declspec(dllexport) LONG64 ouro_atomic_load64(volatile LONG64 *cell)
{
	return InterlockedCompareExchange64(cell, 0, 0);
}

__declspec(dllexport) void ouro_atomic_store64(volatile LONG64 *cell, LONG64 value)
{
	InterlockedExchange64(cell, value);
}

__declspec(dllexport) LONG64 ouro_atomic_fetch_add64(volatile LONG64 *cell, LONG64 delta)
{
	return InterlockedExchangeAdd64(cell, delta);
}

__declspec(dllexport) LONG64 ouro_atomic_compare_exchange64(volatile LONG64 *cell, LONG64 expected, LONG64 desired)
{
	return InterlockedCompareExchange64(cell, desired, expected);
}
#endif
