/* SPDX-License-Identifier: GPL-3.0-only
 * A pending BASS connect must survive the Lua/Lanes state that requested it.
 * Only this native thread blocks; the lane polls and can always finalize.
 */
#define WIN32_LEAN_AND_MEAN
#include <windows.h>

typedef DWORD (WINAPI *create_fn)(const char *, DWORD, DWORD, void *, void *);
typedef BOOL (WINAPI *free_fn)(DWORD);
typedef BOOL (WINAPI *device_fn)(DWORD);
typedef BOOL (WINAPI *cancel_fn)(void *);
typedef int (WINAPI *error_fn)(void);
typedef BOOL (WINAPI *config_fn)(DWORD, DWORD);

static LONG pending_jobs = 0;

typedef struct connect_job {
    CRITICAL_SECTION lock;
    LONG references;
    BOOL cancelled, done;
    DWORD stream, device;
    int error;
    char *url;
    HMODULE bass, module;
    create_fn create;
    free_fn release;
    device_fn set_device;
    cancel_fn cancel;
    error_fn get_error;
    config_fn set_config;
} connect_job;

static void drop_reference(connect_job *job) {
    if (InterlockedDecrement(&job->references) != 0) return;
    DeleteCriticalSection(&job->lock);
    if (job->bass) FreeLibrary(job->bass);
    HeapFree(GetProcessHeap(), 0, job->url);
    HeapFree(GetProcessHeap(), 0, job);
    InterlockedDecrement(&pending_jobs);
}

static DWORD WINAPI connect_thread(void *argument) {
    connect_job *job = argument;
    HMODULE module = job->module;
    DWORD stream = 0;
    int error = 46;
    EnterCriticalSection(&job->lock);
    BOOL cancelled = job->cancelled;
    LeaveCriticalSection(&job->lock);
    if (!cancelled) {
        if (job->set_device(job->device)) {
            /* Only this private thread; older BASS rejects the thread flag. */
            BOOL timeout_set = job->set_config && job->set_config(0x40000000 | 11, 5000);
            stream = job->create(job->url, 0, 0, NULL, job);
            error = stream ? 0 : job->get_error();
            if (timeout_set) job->set_config(0x40000000 | 11, 0);
        } else error = job->get_error();
    }
    EnterCriticalSection(&job->lock);
    if (!job->cancelled) {
        job->stream = stream;
        stream = 0;
    }
    job->error = error;
    job->done = TRUE;
    LeaveCriticalSection(&job->lock);
    if (stream) job->release(stream);
    drop_reference(job);
    /* Keep this DLL mapped until the thread has left its last instruction. */
    FreeLibraryAndExitThread(module, 0);
    return 0;
}

__declspec(dllexport) connect_job *WINAPI RadioConnectStart(const char *dll, const char *url, DWORD device) {
    connect_job *job = HeapAlloc(GetProcessHeap(), HEAP_ZERO_MEMORY, sizeof(*job));
    if (!job) return NULL;
    InterlockedIncrement(&pending_jobs);
    InitializeCriticalSection(&job->lock);
    job->references = 1;
    job->bass = LoadLibraryA(dll);
    if (job->bass) {
        job->create = (create_fn)GetProcAddress(job->bass, "BASS_StreamCreateURL");
        job->release = (free_fn)GetProcAddress(job->bass, "BASS_StreamFree");
        job->set_device = (device_fn)GetProcAddress(job->bass, "BASS_SetDevice");
        job->cancel = (cancel_fn)GetProcAddress(job->bass, "BASS_StreamCancel");
        job->get_error = (error_fn)GetProcAddress(job->bass, "BASS_ErrorGetCode");
        job->set_config = (config_fn)GetProcAddress(job->bass, "BASS_SetConfig");
    }
    SIZE_T size = lstrlenA(url) + 1;
    job->url = HeapAlloc(GetProcessHeap(), 0, size);
    if (!job->url || !job->create || !job->release || !job->set_device || !job->cancel || !job->get_error) {
        drop_reference(job);
        return NULL;
    }
    lstrcpyA(job->url, url);
    if (!GetModuleHandleExA(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS,
            (const char *)&RadioConnectStart, &job->module)) {
        drop_reference(job);
        return NULL;
    }
    job->device = device;
    InterlockedIncrement(&job->references);
    HANDLE thread = CreateThread(NULL, 0, connect_thread, job, 0, NULL);
    if (!thread) {
        FreeLibrary(job->module);
        drop_reference(job);
        drop_reference(job);
        return NULL;
    }
    CloseHandle(thread);
    return job;
}

/* A successful poll transfers the stream exactly once to the caller. */
__declspec(dllexport) BOOL WINAPI RadioConnectPoll(connect_job *job, DWORD *stream, int *error) {
    EnterCriticalSection(&job->lock);
    BOOL done = job->done;
    if (done) {
        *stream = job->stream;
        *error = job->error;
        job->stream = 0;
    }
    LeaveCriticalSection(&job->lock);
    return done;
}

__declspec(dllexport) void WINAPI RadioConnectRelease(connect_job *job) {
    EnterCriticalSection(&job->lock);
    job->cancelled = TRUE;
    DWORD stream = job->stream;
    job->stream = 0;
    LeaveCriticalSection(&job->lock);
    job->cancel(job);
    if (stream) job->release(stream);
    drop_reference(job);
}

/* Diagnostics can verify late cleanup after the requesting Lua state closes. */
__declspec(dllexport) LONG WINAPI RadioConnectPending(void) {
    return InterlockedCompareExchange(&pending_jobs, 0, 0);
}

BOOL WINAPI DllMain(HINSTANCE module, DWORD reason, void *reserved) {
    (void)reserved;
    if (reason == DLL_PROCESS_ATTACH) DisableThreadLibraryCalls(module);
    return TRUE;
}
