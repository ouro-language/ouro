#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0600
#endif
#include <stddef.h>
#include <windows.h>

struct thread_probe {
    volatile LONG counter;
    volatile LONG ready;
    volatile LONG released;
};

_Static_assert(sizeof(void *) == 8 && sizeof(struct thread_probe) == 12, "Win64 probe layout");
_Static_assert(offsetof(struct thread_probe, counter) == 0, "atomic cell starts at byte zero");

static BOOL wait_for(volatile LONG *word, LONG expected)
{
    ULONGLONG start = GetTickCount64();
    while (InterlockedCompareExchange(word, 0, 0) != expected) {
        if (GetTickCount64() - start >= 10000)
            return FALSE;
        Sleep(1);
    }
    return TRUE;
}

static DWORD WINAPI count_words(void *data)
{
    struct thread_probe *probe = data;
    InterlockedIncrement(&probe->ready);
    if (!wait_for(&probe->released, 1))
        return 0;
    for (unsigned index = 0; index < 20000; ++index)
        InterlockedIncrement(&probe->counter);
    return GetCurrentThreadId();
}

static DWORD WINAPI return_status(void *data)
{
    return data == NULL ? STILL_ACTIVE : 0;
}

__declspec(dllexport) LPTHREAD_START_ROUTINE WINAPI ouro_probe_thread_entry(void)
{
    return count_words;
}

__declspec(dllexport) LPTHREAD_START_ROUTINE WINAPI ouro_probe_status_entry(void)
{
    return return_status;
}

__declspec(dllexport) DWORD WINAPI ouro_probe_thread_release(struct thread_probe *probe)
{
    BOOL ready = wait_for(&probe->ready, 2);
    InterlockedExchange(&probe->released, 1);
    return ready ? 1 : 0;
}

__declspec(dllexport) DWORD WINAPI ouro_probe_handle_count(void)
{
    DWORD count = 0;
    return GetProcessHandleCount(GetCurrentProcess(), &count) ? count : 0;
}
