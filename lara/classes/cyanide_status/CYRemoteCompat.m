//
//  CYRemoteCompat.m
//  lara — compatibility layer for ported status/theming/system tweaks.
//  Uses lara's RemoteCall primitive; contains no exploit code.
//

#import "CYRemoteCompat.h"
#import "../../kexploit/TaskRop/RemoteCall.h"
#import "../../kexploit/krw_bridge.h"
#import "../../kexploit/utils.h"
#import "../../kexploit/pe/apfs.h"

#import <objc/runtime.h>
#import <objc/message.h>
#import <dlfcn.h>
#import <pthread.h>
#import <stdarg.h>
#import <stdio.h>
#import <stdlib.h>
#import <string.h>
#import <unistd.h>
#import <errno.h>

NSString * const kSettingsSnowBoardLiteEnabled = @"SnowBoardLiteEnabled";
NSString * const kSettingsSnowBoardLiteSelectedThemeID = @"SnowBoardLiteSelectedThemeID";

static RemoteCall *gCYProc = nil;
static bool gCYProcOwned = false;
static pthread_mutex_t gCYProcLock = PTHREAD_MUTEX_INITIALIZER;
static pthread_mutex_t gCYCallLock = PTHREAD_MUTEX_INITIALIZER;
static pthread_mutex_t gCYSettleLock = PTHREAD_MUTEX_INITIALIZER;
static pthread_mutex_t gCYCacheLock = PTHREAD_MUTEX_INITIALIZER;

static useconds_t gCYSettleUS = 0;
static int gCYSettleMode = 0;
static bool gCYVarRW = false;
static bool gCYQuiesced = false;
static bool gCYLastCallOK = false;
static bool gCYLastMainOK = false;
static bool gCYLastMainSent = false;
static bool gCYLastAsyncMaybe = false;
static uint64_t gCYTotalCalls = 0;
static uint64_t gCYMainCalls = 0;
static uint64_t gCYMainWaitUS = 0;
static uint64_t gCYSettleCount = 0;
static uint64_t gCYSettleSleptUS = 0;
static uint64_t gCYMsgCount = 0;
static RemoteCallInitFailure gCYFailure = RemoteCallInitFailureNone;
static uint32_t gCYFailurePid = 0;

static __thread bool t_last_ok = false;
static __thread bool t_main_ok = false;
static __thread bool t_main_sent = false;
static __thread bool t_async_maybe = false;

#define CY_CACHE_CAP 256
#define CY_CACHE_NAME 128
typedef struct {
    uint64_t owner;
    char name[CY_CACHE_NAME];
    uint64_t value;
} CYObjCCacheEntry;
static CYObjCCacheEntry gCYSelCache[CY_CACHE_CAP];
static CYObjCCacheEntry gCYClassCache[CY_CACHE_CAP];
static int gCYSelNext = 0;
static int gCYClassNext = 0;

static void cy_cache_clear(void)
{
    pthread_mutex_lock(&gCYCacheLock);
    memset(gCYSelCache, 0, sizeof(gCYSelCache));
    memset(gCYClassCache, 0, sizeof(gCYClassCache));
    gCYSelNext = gCYClassNext = 0;
    pthread_mutex_unlock(&gCYCacheLock);
}

static uint64_t cy_cache_lookup(CYObjCCacheEntry *cache, uint64_t owner, const char *name)
{
    if (!owner || !name || !name[0] || strlen(name) >= CY_CACHE_NAME) return 0;
    uint64_t v = 0;
    pthread_mutex_lock(&gCYCacheLock);
    for (int i = 0; i < CY_CACHE_CAP; i++) {
        if (cache[i].owner == owner && cache[i].value && strcmp(cache[i].name, name) == 0) {
            v = cache[i].value;
            break;
        }
    }
    pthread_mutex_unlock(&gCYCacheLock);
    return v;
}

static void cy_cache_store(CYObjCCacheEntry *cache, int *next, uint64_t owner, const char *name, uint64_t value)
{
    if (!owner || !value || !name || !name[0] || strlen(name) >= CY_CACHE_NAME) return;
    pthread_mutex_lock(&gCYCacheLock);
    int slot = -1;
    for (int i = 0; i < CY_CACHE_CAP; i++) {
        if (cache[i].owner == owner && strcmp(cache[i].name, name) == 0) { slot = i; break; }
    }
    if (slot < 0) {
        for (int i = 0; i < CY_CACHE_CAP; i++) {
            if (!cache[i].value || cache[i].owner != owner) { slot = i; break; }
        }
    }
    if (slot < 0) { slot = *next; *next = (*next + 1) % CY_CACHE_CAP; }
    cache[slot].owner = owner;
    strncpy(cache[slot].name, name, CY_CACHE_NAME - 1);
    cache[slot].name[CY_CACHE_NAME - 1] = '\0';
    cache[slot].value = value;
    pthread_mutex_unlock(&gCYCacheLock);
}

static uint64_t cy_proc_generation(void)
{
    if (!gCYProc) return 0;
    uint64_t p = (uint64_t)(uintptr_t)(__bridge void *)gCYProc;
    return (p ^ ((uint64_t)(uint32_t)gCYProc.pid << 32)) | 1ULL;
}

void cy_set_external_proc(RemoteCall *proc)
{
    pthread_mutex_lock(&gCYProcLock);
    if (gCYProc != proc) cy_cache_clear();
    gCYProc = proc;
    gCYProcOwned = false;
    gCYFailure = RemoteCallInitFailureNone;
    gCYLastCallOK = (proc != nil);
    pthread_mutex_unlock(&gCYProcLock);
}

void cy_set_var_rw(int ready)
{
    gCYVarRW = ready != 0;
}

// Wait for any in-flight ported RemoteCall (NSBar/StatBar timers etc.) and
// detach the external process pointer before the session is destroyed.
// Without this, background teardown could race an in-flight call and leave
// SpringBoard/lara wedged.
void cy_clear_external_proc(void)
{
    pthread_mutex_lock(&gCYCallLock);
    pthread_mutex_lock(&gCYProcLock);
    gCYProc = nil;
    gCYProcOwned = false;
    gCYQuiesced = false;
    cy_cache_clear();
    gCYLastCallOK = false;
    pthread_mutex_unlock(&gCYProcLock);
    pthread_mutex_unlock(&gCYCallLock);
}

// Wait for any in-flight ported RemoteCall (NSBar/StatBar timers etc.) and
// block new calls without destroying the SpringBoard RemoteCall session.
// The exploit/KRW state and the synthetic RemoteCall worker survive app
// backgrounding; only the app's timer run loop is suspended by iOS.
void cy_quiesce_external_proc(void)
{
    pthread_mutex_lock(&gCYCallLock);
    gCYQuiesced = true;
    pthread_mutex_unlock(&gCYCallLock);
}

void cy_resume_external_proc(void)
{
    pthread_mutex_lock(&gCYCallLock);
    gCYQuiesced = false;
    pthread_mutex_unlock(&gCYCallLock);
}

static void cy_note_error(RemoteCall *proc, NSString *before)
{
    NSString *after = proc.lastError;
    bool ok = true;
    if (after && ![after isEqualToString:before ?: @""]) {
        // lara sets lastError on failed remote calls.
        if (after.length > 0) ok = false;
    }
    t_last_ok = ok && (proc != nil);
    t_main_ok = t_last_ok;
    gCYLastCallOK = t_last_ok;
}

static uint64_t r_call_stable(int timeout, const char *fnName,
                              uint64_t a0, uint64_t a1, uint64_t a2, uint64_t a3,
                              uint64_t a4, uint64_t a5, uint64_t a6, uint64_t a7)
{
    if (!fnName) { t_last_ok = false; return 0; }
    void *sym = dlsym(RTLD_DEFAULT, fnName);
    if (!sym) {
        t_last_ok = false;
        gCYLastCallOK = false;
        return 0;
    }
    pthread_mutex_lock(&gCYCallLock);
    RemoteCall *proc = gCYProc;
    if (!proc || gCYQuiesced) {
        pthread_mutex_unlock(&gCYCallLock);
        t_last_ok = false;
        gCYLastCallOK = false;
        return 0;
    }
    uint64_t args[8] = { a0, a1, a2, a3, a4, a5, a6, a7 };
    NSString *before = proc.lastError;
    __atomic_fetch_add(&gCYTotalCalls, 1, __ATOMIC_RELAXED);
    uint64_t ret = [proc doRemoteCallStableWithTimeout:timeout
                                           functionName:(char *)fnName
                                        functionPointer:sym
                                                   args:args
                                               argCount:8];
    cy_note_error(proc, before);
    pthread_mutex_unlock(&gCYCallLock);
    return ret;
}

uint64_t do_remote_call_stable(int timeout, const char *name,
                               uint64_t x0, uint64_t x1, uint64_t x2, uint64_t x3,
                               uint64_t x4, uint64_t x5, uint64_t x6, uint64_t x7)
{
    return r_call_stable(timeout, name, x0, x1, x2, x3, x4, x5, x6, x7);
}

uint64_t do_remote_call_stable_addr(int timeout, uint64_t pcAddr, const char *name,
                                    uint64_t x0, uint64_t x1, uint64_t x2, uint64_t x3,
                                    uint64_t x4, uint64_t x5, uint64_t x6, uint64_t x7)
{
    pthread_mutex_lock(&gCYCallLock);
    RemoteCall *proc = gCYProc;
    if (!proc || gCYQuiesced) {
        pthread_mutex_unlock(&gCYCallLock);
        t_last_ok = false;
        gCYLastCallOK = false;
        return 0;
    }
    uint64_t args[8] = { x0, x1, x2, x3, x4, x5, x6, x7 };
    NSString *before = proc.lastError;
    __atomic_fetch_add(&gCYTotalCalls, 1, __ATOMIC_RELAXED);
    uint64_t ret = [proc doRemoteCallStableWithTimeout:timeout
                                           functionName:(char *)(name ?: "rc")
                                        functionPointer:(void *)(uintptr_t)pcAddr
                                                   args:args
                                               argCount:8];
    cy_note_error(proc, before);
    pthread_mutex_unlock(&gCYCallLock);
    return ret;
}

int init_remote_call(const char *process, bool useMigFilterBypass)
{
    if (!process || !process[0]) {
        gCYFailure = RemoteCallInitFailureProcessMissing;
        return -1;
    }
    gCYFailure = RemoteCallInitFailureNone;
    gCYFailurePid = 0;
    if (!ds_is_ready()) {
        gCYFailure = RemoteCallInitFailureKRWUnavailable;
        return -1;
    }
    if (proc_find_by_name(process) == 0) {
        gCYFailure = RemoteCallInitFailureProcessMissing;
        return -1;
    }
    RemoteCall *proc = [[RemoteCall alloc] initWithProcess:@(process)
                                         useMigFilterBypass:useMigFilterBypass];
    if (!proc) {
        gCYFailure = RemoteCallInitFailureOther;
        return -1;
    }
    pthread_mutex_lock(&gCYProcLock);
    if (gCYProcOwned && gCYProc) {
        [gCYProc destroyRemoteCall];
    }
    gCYProc = proc;
    gCYProcOwned = true;
    cy_cache_clear();
    gCYLastCallOK = true;
    pthread_mutex_unlock(&gCYProcLock);
    return 0;
}

int init_remote_call_with_first_exception_timeout(const char *process, bool useMigFilterBypass, int timeoutMS)
{
    (void)timeoutMS;
    return init_remote_call(process, useMigFilterBypass);
}

int init_remote_call_original_thread_only_with_first_exception_timeout(const char *process, bool useMigFilterBypass, int timeoutMS)
{
    (void)timeoutMS;
    return init_remote_call(process, useMigFilterBypass);
}

int destroy_remote_call(void)
{
    pthread_mutex_lock(&gCYProcLock);
    RemoteCall *proc = gCYProc;
    bool owned = gCYProcOwned;
    gCYProc = nil;
    gCYProcOwned = false;
    cy_cache_clear();
    pthread_mutex_unlock(&gCYProcLock);
    if (proc && owned) {
        [proc destroyRemoteCall];
    }
    gCYLastCallOK = false;
    return 0;
}

void abandon_remote_call(void)
{
    pthread_mutex_lock(&gCYProcLock);
    gCYProc = nil;
    gCYProcOwned = false;
    cy_cache_clear();
    pthread_mutex_unlock(&gCYProcLock);
    gCYLastCallOK = false;
}

bool remote_call_has_local_state(void) { return gCYProc != nil; }
void remote_call_set_next_init_target_threads(const char *process, int count) { (void)process; (void)count; }
void remote_call_set_next_init_original_thread(void) { rc_set_next_init_no_synthetic(1); }
void remote_call_set_verbose(bool on) { (void)on; }
int remote_call_last_init_injected(void) { return 1; }
uint64_t remote_call_last_init_trap_ms(void) { return 0; }
int remote_call_current_pid(void) { RemoteCall *p = gCYProc; return p ? p.pid : 0; }
uint64_t remote_call_current_process_generation(void) { return cy_proc_generation(); }
bool remote_call_current_success(void) { return gCYProc != nil && gCYLastCallOK; }
bool remote_call_last_call_ok(void) { return gCYLastCallOK; }
uint64_t remote_call_total_calls(void) { return gCYTotalCalls; }
bool remote_call_uses_vphone_bridge(void) { return false; }
RemoteCallInitFailure remote_call_last_init_failure(void) { return gCYFailure; }
uint32_t remote_call_last_init_failure_pid(void) { return gCYFailurePid; }

const char *remote_call_init_failure_description(RemoteCallInitFailure failure)
{
    switch (failure) {
        case RemoteCallInitFailureNone: return "none";
        case RemoteCallInitFailureKRWUnavailable: return "kernel access is not ready";
        case RemoteCallInitFailureProcessMissing: return "process not running";
        case RemoteCallInitFailureInvalidTask: return "invalid task";
        case RemoteCallInitFailureExceptionPort: return "exception port unavailable";
        case RemoteCallInitFailureTaskGuard: return "task guard unavailable";
        case RemoteCallInitFailureLocalThread: return "local thread setup failed";
        case RemoteCallInitFailureNoTargetThreads: return "no target threads";
        case RemoteCallInitFailureFirstExceptionTimeout: return "first exception timed out";
        case RemoteCallInitFailureLifecycleGated: return "app left foreground";
        case RemoteCallInitFailureHelperWedged: return "remote-call helper wedged";
        default: return "remote call init failed";
    }
}

bool remote_read(uint64_t src, void *dst, uint64_t size)
{
    RemoteCall *p = gCYProc;
    if (!p || !dst) return false;
    return [p remoteRead:src to:dst size:size];
}
uint64_t remote_read64(uint64_t src)
{
    RemoteCall *p = gCYProc;
    if (!p) return 0;
    return [p remoteRead64From:src];
}
bool remote_write(uint64_t dst, const void *src, uint64_t size)
{
    RemoteCall *p = gCYProc;
    if (!p || !src) return false;
    return [p remote_write:dst from:src size:size];
}
bool remote_write64(uint64_t dst, uint64_t val)
{
    RemoteCall *p = gCYProc;
    if (!p) return false;
    return [p remote_write64:dst value:val];
}
bool remote_writeStr(uint64_t dst, const char *str)
{
    RemoteCall *p = gCYProc;
    if (!p || !str) return false;
    return [p remote_write:dst string:str];
}

void log_user(const char *fmt, ...)
{
    va_list ap;
    va_start(ap, fmt);
    vprintf(fmt, ap);
    va_end(ap);
    fflush(stdout);
}

bool r_last_call_ok(void) { return t_last_ok; }
bool r_last_main_ok(void) { return t_main_ok; }
bool r_last_main_sent(void) { return t_main_sent; }
bool r_last_async_maybe_ran(void) { return t_async_maybe; }

static void r_settle_for(const char *selName)
{
    (void)selName;
    useconds_t us = 0;
    pthread_mutex_lock(&gCYSettleLock);
    gCYMsgCount++;
    if (gCYSettleMode != 2 && gCYSettleUS) {
        us = gCYSettleUS;
        gCYSettleCount++;
        gCYSettleSleptUS += us;
    }
    pthread_mutex_unlock(&gCYSettleLock);
    if (us) usleep(us);
}

uint32_t r_settle_us(uint32_t usec)
{
    pthread_mutex_lock(&gCYSettleLock);
    uint32_t old = (uint32_t)gCYSettleUS;
    gCYSettleUS = (useconds_t)usec;
    pthread_mutex_unlock(&gCYSettleLock);
    return old;
}
void r_settle_set_mode(int mode) { gCYSettleMode = mode; }
int r_settle_get_mode(void) { return gCYSettleMode; }
void r_perf_report(const char *label) { (void)label; }
void r_perf_reset(void) { gCYTotalCalls = 0; gCYMsgCount = 0; gCYSettleCount = 0; gCYSettleSleptUS = 0; }
uint64_t r_perf_round_trips(void) { return gCYTotalCalls; }
void r_perf_snapshot(RPerfSnapshot *out)
{
    if (!out) return;
    out->rcCalls = gCYTotalCalls;
    out->mainCalls = gCYMainCalls;
    out->mainWaitUS = gCYMainWaitUS;
    out->settleSleptUS = gCYSettleSleptUS;
}

bool r_is_objc_ptr(uint64_t ptr) { return ptr >= 0x100000000ULL; }

uint64_t r_dlsym_call(int timeout, const char *fnName,
                      uint64_t a0, uint64_t a1, uint64_t a2, uint64_t a3,
                      uint64_t a4, uint64_t a5, uint64_t a6, uint64_t a7)
{
    return r_call_stable(timeout, fnName, a0, a1, a2, a3, a4, a5, a6, a7);
}

uint64_t r_alloc_str(const char *s)
{
    if (!s) return 0;
    uint64_t len = strlen(s) + 1;
    uint64_t buf = r_call_stable(R_TIMEOUT, "malloc", len, 0, 0, 0, 0, 0, 0, 0);
    if (buf) remote_writeStr(buf, s);
    return buf;
}

void r_free(uint64_t ptr)
{
    if (!ptr) return;
    r_call_stable(R_TIMEOUT, "free", ptr, 0, 0, 0, 0, 0, 0, 0);
}

uint64_t r_sel(const char *name)
{
    if (!name) return 0;
    uint64_t owner = cy_proc_generation();
    uint64_t cached = cy_cache_lookup(gCYSelCache, owner, name);
    if (cached) return cached;
    uint64_t s = r_alloc_str(name);
    if (!s) return 0;
    uint64_t sel = r_call_stable(R_TIMEOUT, "sel_registerName", s, 0, 0, 0, 0, 0, 0, 0);
    r_free(s);
    cy_cache_store(gCYSelCache, &gCYSelNext, owner, name, sel);
    return sel;
}

uint64_t r_class(const char *name)
{
    if (!name) return 0;
    uint64_t owner = cy_proc_generation();
    uint64_t cached = cy_cache_lookup(gCYClassCache, owner, name);
    if (cached) return cached;
    uint64_t s = r_alloc_str(name);
    if (!s) return 0;
    uint64_t c = r_call_stable(R_TIMEOUT, "objc_getClass", s, 0, 0, 0, 0, 0, 0, 0);
    r_free(s);
    cy_cache_store(gCYClassCache, &gCYClassNext, owner, name, c);
    return c;
}

uint64_t r_msg(uint64_t obj, uint64_t sel,
               uint64_t a0, uint64_t a1, uint64_t a2, uint64_t a3)
{
    if (!obj || !sel) { t_last_ok = false; return 0; }
    return r_call_stable(R_TIMEOUT, "objc_msgSend", obj, sel, a0, a1, a2, a3, 0, 0);
}

uint64_t r_msg2(uint64_t obj, const char *selName,
                uint64_t a0, uint64_t a1, uint64_t a2, uint64_t a3)
{
    if (!obj || !selName) return 0;
    uint64_t sel = r_sel(selName);
    if (!sel) return 0;
    r_settle_for(selName);
    return r_msg(obj, sel, a0, a1, a2, a3);
}

static uint64_t r_msg_retained_return(uint64_t obj, uint64_t sel,
                                      uint64_t a0, uint64_t a1, uint64_t a2, uint64_t a3)
{
    if (!obj || !sel) return 0;
    uint64_t ret = r_msg(obj, sel, a0, a1, a2, a3);
    if (!t_last_ok || !r_is_objc_ptr(ret)) return 0;
    uint64_t retainSel = r_sel("retain");
    if (!retainSel) return 0;
    uint64_t retained = r_msg(ret, retainSel, 0, 0, 0, 0);
    if (!t_last_ok || !r_is_objc_ptr(retained)) return 0;
    return retained;
}

static uint64_t r_method_signature(uint64_t obj, uint64_t sel)
{
    if (!r_is_objc_ptr(obj) || !sel) return 0;
    uint64_t sigSel = r_sel("methodSignatureForSelector:");
    if (!sigSel) return 0;
    uint64_t sig = r_msg_retained_return(obj, sigSel, sel, 0, 0, 0);
    return r_is_objc_ptr(sig) ? sig : 0;
}

static void r_invoke_on_main_wait(uint64_t inv, uint64_t performSel, uint64_t invokeSel)
{
    uint64_t t0 = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW);
    r_msg(inv, performSel, invokeSel, 0, 1, 0);
    uint64_t t1 = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW);
    __atomic_fetch_add(&gCYMainCalls, 1, __ATOMIC_RELAXED);
    __atomic_fetch_add(&gCYMainWaitUS, (t1 - t0) / 1000, __ATOMIC_RELAXED);
}

static bool r_write_remote_arg(uint64_t remoteBuf, const void *arg, size_t argSize, size_t remoteSize)
{
    if (!remoteBuf || remoteSize == 0) return false;
    uint8_t stackBuf[64];
    void *local = stackBuf;
    if (remoteSize > sizeof(stackBuf)) {
        local = calloc(1, remoteSize);
        if (!local) return false;
    } else {
        memset(stackBuf, 0, remoteSize);
    }
    if (arg && argSize) memcpy(local, arg, argSize < remoteSize ? argSize : remoteSize);
    bool ok = remote_write(remoteBuf, local, remoteSize);
    if (local != stackBuf) free(local);
    return ok;
}

uint64_t r_msg_main_raw(uint64_t obj, uint64_t sel,
                        const void *a0, size_t a0Size,
                        const void *a1, size_t a1Size,
                        const void *a2, size_t a2Size,
                        const void *a3, size_t a3Size)
{
    t_main_sent = false;
    t_main_ok = false;
    if (!r_is_objc_ptr(obj) || !sel) { t_last_ok = false; return 0; }
    uint64_t sig = r_method_signature(obj, sel);
    if (!r_is_objc_ptr(sig)) { t_last_ok = false; return 0; }
    uint64_t NSInvocation = r_class("NSInvocation");
    if (!r_is_objc_ptr(NSInvocation)) { r_msg(sig, r_sel("release"), 0,0,0,0); return 0; }
    uint64_t inv = r_msg_retained_return(NSInvocation, r_sel("invocationWithMethodSignature:"), sig, 0, 0, 0);
    if (!r_is_objc_ptr(inv)) { r_msg(sig, r_sel("release"), 0,0,0,0); return 0; }

    uint64_t numArgs = r_msg2(sig, "numberOfArguments", 0,0,0,0);
    uint64_t maxUserArgs = (numArgs > 2) ? (numArgs - 2) : 0;
    if (maxUserArgs > 4) maxUserArgs = 4;
    bool argsOK = t_last_ok;
    r_msg2(inv, "setTarget:", obj, 0,0,0);
    argsOK = argsOK && t_last_ok;
    r_msg2(inv, "setSelector:", sel, 0,0,0);
    argsOK = argsOK && t_last_ok;

    const void *argData[4] = { a0, a1, a2, a3 };
    size_t argSizes[4] = { a0Size, a1Size, a2Size, a3Size };
    for (uint64_t i = 0; argsOK && i < maxUserArgs; i++) {
        size_t argBufLen = (argSizes[i] > 8) ? argSizes[i] : 8;
        uint64_t argBuf = r_call_stable(R_TIMEOUT, "malloc", argBufLen, 0,0,0,0,0,0,0);
        if (!argBuf) { argsOK = false; break; }
        if (r_write_remote_arg(argBuf, argData[i], argSizes[i], argBufLen)) {
            r_msg2(inv, "setArgument:atIndex:", argBuf, i + 2, 0, 0);
            if (!t_last_ok) argsOK = false;
        } else {
            argsOK = false;
        }
        r_free(argBuf);
    }
    if (!argsOK) {
        r_msg2(inv, "release", 0,0,0,0);
        r_msg(sig, r_sel("release"), 0,0,0,0);
        return 0;
    }
    r_msg2(inv, "retainArguments", 0,0,0,0);
    if (!t_last_ok) {
        r_msg2(inv, "release", 0,0,0,0);
        r_msg(sig, r_sel("release"), 0,0,0,0);
        return 0;
    }
    uint64_t performSel = r_sel("performSelectorOnMainThread:withObject:waitUntilDone:");
    uint64_t invokeSel = r_sel("invoke");
    if (!performSel || !invokeSel) {
        r_msg2(inv, "release", 0,0,0,0);
        r_msg(sig, r_sel("release"), 0,0,0,0);
        return 0;
    }
    t_main_sent = true;
    r_invoke_on_main_wait(inv, performSel, invokeSel);
    if (!t_last_ok) {
        t_main_ok = false;
        r_msg2(inv, "release", 0,0,0,0);
        r_msg(sig, r_sel("release"), 0,0,0,0);
        return 0;
    }
    uint64_t ret = 0;
    bool retOK = true;
    uint64_t retLen = r_msg2(sig, "methodReturnLength", 0,0,0,0);
    if (!t_last_ok) retOK = false;
    if (retLen > 0) {
        uint64_t retBufLen = (retLen > 8) ? retLen : 8;
        uint64_t retBuf = r_call_stable(R_TIMEOUT, "malloc", retBufLen, 0,0,0,0,0,0,0);
        retOK = retOK && retBuf && remote_write64(retBuf, 0);
        if (retOK) {
            r_msg2(inv, "getReturnValue:", retBuf, 0,0,0);
            retOK = t_last_ok;
            if (retOK) ret = remote_read64(retBuf);
        }
        if (retBuf) r_free(retBuf);
    }
    r_msg2(inv, "release", 0,0,0,0);
    r_msg(sig, r_sel("release"), 0,0,0,0);
    t_main_ok = retOK;
    return ret;
}

uint64_t r_msg2_main_raw(uint64_t obj, const char *selName,
                         const void *a0, size_t a0Size,
                         const void *a1, size_t a1Size,
                         const void *a2, size_t a2Size,
                         const void *a3, size_t a3Size)
{
    if (!obj || !selName) { t_main_ok = false; return 0; }
    uint64_t sel = r_sel(selName);
    if (!sel) { t_main_ok = false; return 0; }
    r_settle_for(selName);
    return r_msg_main_raw(obj, sel, a0, a0Size, a1, a1Size, a2, a2Size, a3, a3Size);
}

uint64_t r_msg_main(uint64_t obj, uint64_t sel,
                    uint64_t a0, uint64_t a1, uint64_t a2, uint64_t a3)
{
    uint64_t args[4] = { a0, a1, a2, a3 };
    return r_msg_main_raw(obj, sel,
                          &args[0], 8, &args[1], 8, &args[2], 8, &args[3], 8);
}

uint64_t r_msg2_main(uint64_t obj, const char *selName,
                     uint64_t a0, uint64_t a1, uint64_t a2, uint64_t a3)
{
    if (!obj || !selName) { t_main_ok = false; return 0; }
    uint64_t sel = r_sel(selName);
    if (!sel) { t_main_ok = false; return 0; }
    r_settle_for(selName);
    return r_msg_main(obj, sel, a0, a1, a2, a3);
}

static bool r_msg2_main_async_args(uint64_t obj, const char *selName,
                                   const void *const argData[4], const size_t argSizes[4])
{
    t_async_maybe = false;
    if (!r_is_objc_ptr(obj) || !selName) return false;
    uint64_t sel = r_sel(selName);
    if (!sel) return false;
    r_settle_for(selName);
    uint64_t sig = r_method_signature(obj, sel);
    if (!r_is_objc_ptr(sig)) return false;
    uint64_t NSInvocation = r_class("NSInvocation");
    if (!r_is_objc_ptr(NSInvocation)) return false;
    uint64_t inv = r_msg_retained_return(NSInvocation, r_sel("invocationWithMethodSignature:"), sig, 0,0,0);
    if (!r_is_objc_ptr(inv)) return false;
    uint64_t numArgs = r_msg2(sig, "numberOfArguments", 0,0,0,0);
    bool argsOK = t_last_ok;
    uint64_t maxUserArgs = (numArgs > 2) ? (numArgs - 2) : 0;
    if (maxUserArgs > 4) maxUserArgs = 4;
    r_msg2(inv, "setTarget:", obj, 0,0,0);
    argsOK = argsOK && t_last_ok;
    r_msg2(inv, "setSelector:", sel, 0,0,0);
    argsOK = argsOK && t_last_ok;
    for (uint64_t i = 0; argsOK && i < maxUserArgs; i++) {
        size_t argBufLen = (argSizes[i] > 8) ? argSizes[i] : 8;
        uint64_t argBuf = r_call_stable(R_TIMEOUT, "malloc", argBufLen, 0,0,0,0,0,0,0);
        if (!argBuf) { argsOK = false; break; }
        if (r_write_remote_arg(argBuf, argData[i], argSizes[i], argBufLen)) {
            r_msg2(inv, "setArgument:atIndex:", argBuf, i + 2, 0,0);
            if (!t_last_ok) argsOK = false;
        } else argsOK = false;
        r_free(argBuf);
    }
    if (argsOK) {
        r_msg2(inv, "retainArguments", 0,0,0,0);
        argsOK = t_last_ok;
    }
    uint64_t performSel = r_sel("performSelectorOnMainThread:withObject:waitUntilDone:");
    uint64_t invokeSel = r_sel("invoke");
    if (!argsOK || !performSel || !invokeSel) {
        r_msg2(inv, "release", 0,0,0,0);
        return false;
    }
    r_msg(inv, performSel, invokeSel, 0, 0, 0);
    bool ok = t_last_ok;
    t_async_maybe = !ok;
    r_msg2(inv, "release", 0,0,0,0);
    return ok;
}

bool r_msg2_main_async(uint64_t obj, const char *selName,
                       uint64_t a0, uint64_t a1, uint64_t a2, uint64_t a3)
{
    const uint64_t args[4] = { a0, a1, a2, a3 };
    const void *const data[4] = { &args[0], &args[1], &args[2], &args[3] };
    const size_t sizes[4] = { 8, 8, 8, 8 };
    return r_msg2_main_async_args(obj, selName, data, sizes);
}

bool r_msg2_main_raw_async(uint64_t obj, const char *selName,
                           const void *a0, size_t a0Size,
                           const void *a1, size_t a1Size,
                           const void *a2, size_t a2Size,
                           const void *a3, size_t a3Size)
{
    const void *const data[4] = { a0, a1, a2, a3 };
    const size_t sizes[4] = { a0Size, a1Size, a2Size, a3Size };
    return r_msg2_main_async_args(obj, selName, data, sizes);
}

bool r_msg2_main_struct_ret(uint64_t obj, const char *selName,
                            void *outBuf, size_t outSize,
                            const void *a0, size_t a0Size,
                            const void *a1, size_t a1Size,
                            const void *a2, size_t a2Size,
                            const void *a3, size_t a3Size)
{
    t_main_ok = false;
    if (!r_is_objc_ptr(obj) || !selName || !outBuf || outSize == 0) return false;
    uint64_t sel = r_sel(selName);
    if (!sel) return false;
    r_settle_for(selName);
    uint64_t sig = r_method_signature(obj, sel);
    if (!r_is_objc_ptr(sig)) return false;
    uint64_t NSInvocation = r_class("NSInvocation");
    if (!r_is_objc_ptr(NSInvocation)) { r_msg(sig, r_sel("release"), 0,0,0,0); return false; }
    uint64_t inv = r_msg_retained_return(NSInvocation, r_sel("invocationWithMethodSignature:"), sig, 0,0,0);
    if (!r_is_objc_ptr(inv)) { r_msg(sig, r_sel("release"), 0,0,0,0); return false; }
    bool ok = false;
    uint64_t numArgs = r_msg2(sig, "numberOfArguments", 0,0,0,0);
    uint64_t maxUserArgs = (numArgs > 2) ? (numArgs - 2) : 0;
    if (maxUserArgs > 4) maxUserArgs = 4;
    r_msg2(inv, "setTarget:", obj, 0,0,0);
    bool argsOK = t_last_ok;
    r_msg2(inv, "setSelector:", sel, 0,0,0);
    argsOK = argsOK && t_last_ok;
    const void *argData[4] = { a0, a1, a2, a3 };
    size_t argSizes[4] = { a0Size, a1Size, a2Size, a3Size };
    for (uint64_t i = 0; argsOK && i < maxUserArgs; i++) {
        size_t argBufLen = (argSizes[i] > 8) ? argSizes[i] : 8;
        uint64_t argBuf = r_call_stable(R_TIMEOUT, "malloc", argBufLen, 0,0,0,0,0,0,0);
        if (!argBuf) { argsOK = false; break; }
        if (r_write_remote_arg(argBuf, argData[i], argSizes[i], argBufLen)) {
            r_msg2(inv, "setArgument:atIndex:", argBuf, i + 2, 0,0);
            if (!t_last_ok) argsOK = false;
        } else argsOK = false;
        r_free(argBuf);
    }
    if (argsOK) {
        r_msg2(inv, "retainArguments", 0,0,0,0);
        argsOK = t_last_ok;
    }
    if (argsOK) {
        uint64_t performSel = r_sel("performSelectorOnMainThread:withObject:waitUntilDone:");
        uint64_t invokeSel = r_sel("invoke");
        if (performSel && invokeSel) {
            t_main_sent = true;
            r_invoke_on_main_wait(inv, performSel, invokeSel);
            if (t_last_ok) {
                uint64_t retLen = r_msg2(sig, "methodReturnLength", 0,0,0,0);
                if (t_last_ok && retLen >= outSize) {
                    uint64_t retBuf = r_call_stable(R_TIMEOUT, "calloc", 1, retLen, 0,0,0,0,0,0);
                    if (t_last_ok && retBuf) {
                        r_msg2(inv, "getReturnValue:", retBuf, 0,0,0);
                        if (t_last_ok) ok = remote_read(retBuf, outBuf, outSize);
                        r_free(retBuf);
                    }
                }
            }
        }
    }
    r_msg2(inv, "release", 0,0,0,0);
    r_msg(sig, r_sel("release"), 0,0,0,0);
    t_main_ok = ok;
    return ok;
}

int r_invoke_after_delay(uint64_t obj, const char *selName, const void *a0, size_t a0Size, double delay)
{
    if (!r_is_objc_ptr(obj) || !selName || a0Size > 8) return R_DELAY_NOT_SCHEDULED;
    uint64_t sel = r_sel(selName);
    uint64_t invokeSel = r_sel("invoke");
    if (!sel || !invokeSel) return R_DELAY_NOT_SCHEDULED;
    uint64_t sig = r_method_signature(obj, sel);
    if (!r_is_objc_ptr(sig)) return R_DELAY_NOT_SCHEDULED;
    int result = R_DELAY_NOT_SCHEDULED;
    uint64_t NSInvocation = r_class("NSInvocation");
    if (!r_is_objc_ptr(NSInvocation)) { r_msg(sig, r_sel("release"), 0,0,0,0); return result; }
    uint64_t inv = r_msg_retained_return(NSInvocation, r_sel("invocationWithMethodSignature:"), sig, 0,0,0);
    if (!r_is_objc_ptr(inv)) { r_msg(sig, r_sel("release"), 0,0,0,0); return result; }
    uint64_t numArgs = r_msg2(sig, "numberOfArguments", 0,0,0,0);
    if (t_last_ok && numArgs == (a0 ? 3u : 2u)) {
        r_msg2(inv, "setTarget:", obj, 0,0,0);
        bool ok = t_last_ok;
        r_msg2(inv, "setSelector:", sel, 0,0,0);
        ok = ok && t_last_ok;
        if (ok && a0) {
            uint64_t argBuf = r_call_stable(R_TIMEOUT, "calloc", 1, 8, 0,0,0,0,0,0);
            if (argBuf) {
                if (r_write_remote_arg(argBuf, a0, a0Size, 8)) {
                    r_msg2(inv, "setArgument:atIndex:", argBuf, 2, 0,0);
                    ok = t_last_ok;
                } else ok = false;
                r_free(argBuf);
            } else ok = false;
        }
        if (ok) {
            r_msg2(inv, "retainArguments", 0,0,0,0);
            ok = t_last_ok;
        }
        if (ok) {
            uint64_t nilObject = 0;
            r_msg2_main_raw(inv, "performSelector:withObject:afterDelay:",
                            &invokeSel, sizeof(invokeSel), &nilObject, sizeof(nilObject),
                            &delay, sizeof(delay), NULL, 0);
            result = t_main_ok ? R_DELAY_SCHEDULED : (t_main_sent ? R_DELAY_UNKNOWN : R_DELAY_NOT_SCHEDULED);
        }
    }
    r_msg2(inv, "release", 0,0,0,0);
    r_msg(sig, r_sel("release"), 0,0,0,0);
    return result;
}

uint64_t r_perform_main(uint64_t obj, uint64_t sel, uint64_t object, bool wait)
{
    if (!r_is_objc_ptr(obj) || !sel) return 0;
    uint64_t performSel = r_sel("performSelectorOnMainThread:withObject:waitUntilDone:");
    if (!performSel) return 0;
    return r_msg(obj, performSel, sel, object, wait ? 1 : 0, 0);
}

uint64_t r_cfstr(const char *s)
{
    if (!s) return 0;
    uint64_t buf = r_alloc_str(s);
    if (!buf) return 0;
    uint64_t cf = r_call_stable(R_TIMEOUT, "CFStringCreateWithCString", 0, buf, 0x08000100, 0,0,0,0,0);
    r_free(buf);
    return cf;
}

uint64_t r_nsstr_retained(const char *s)
{
    if (!s) return 0;
    uint64_t buf = r_alloc_str(s);
    if (!buf) return 0;
    uint64_t NSString = r_class("NSString");
    if (!r_is_objc_ptr(NSString)) { r_free(buf); return 0; }
    uint64_t allocated = r_msg2(NSString, "alloc", 0,0,0,0);
    if (!r_is_objc_ptr(allocated)) { r_free(buf); return 0; }
    uint64_t ns = r_msg2(allocated, "initWithUTF8String:", buf, 0,0,0);
    r_free(buf);
    return ns;
}

bool r_responds(uint64_t obj, const char *selName)
{
    if (!r_is_objc_ptr(obj) || !selName) return false;
    uint64_t sel = r_sel(selName);
    if (!sel) return false;
    uint64_t respondsSel = r_sel("respondsToSelector:");
    if (!respondsSel) return false;
    uint64_t r = r_msg(obj, respondsSel, sel, 0,0,0);
    return (r & 0xff) != 0;
}

bool r_responds_main(uint64_t obj, const char *selName)
{
    if (!r_is_objc_ptr(obj) || !selName) return false;
    uint64_t sel = r_sel(selName);
    if (!sel) return false;
    uint64_t respondsSel = r_sel("respondsToSelector:");
    if (!respondsSel) return false;
    uint64_t r = r_msg_main(obj, respondsSel, sel, 0,0,0);
    return (r & 0xff) != 0;
}

uint64_t r_ivar_value(uint64_t obj, const char *ivarName)
{
    if (!r_is_objc_ptr(obj) || !ivarName) return 0;
    uint64_t cls = r_call_stable(R_TIMEOUT, "object_getClass", obj, 0,0,0,0,0,0,0);
    if (!cls) return 0;
    uint64_t nameBuf = r_alloc_str(ivarName);
    if (!nameBuf) return 0;
    uint64_t ivar = r_call_stable(R_TIMEOUT, "class_getInstanceVariable", cls, nameBuf, 0,0,0,0,0,0);
    r_free(nameBuf);
    if (!ivar) return 0;
    uint64_t offset = r_call_stable(R_TIMEOUT, "ivar_getOffset", ivar, 0,0,0,0,0,0,0);
    return remote_read64(obj + offset);
}

uint64_t r_msg2_main_retained(uint64_t obj, const char *selName)
{
    uint64_t value = r_msg2_main(obj, selName, 0,0,0,0);
    if (!t_main_ok || !r_is_objc_ptr(value)) return 0;
    uint64_t retainSel = r_sel("retain");
    if (!retainSel) return 0;
    uint64_t retained = r_msg(value, retainSel, 0,0,0,0);
    return (t_last_ok && r_is_objc_ptr(retained)) ? retained : 0;
}

void r_release(uint64_t obj)
{
    if (!r_is_objc_ptr(obj)) return;
    uint64_t sel = r_sel("release");
    if (sel) r_msg(obj, sel, 0,0,0,0);
}

int r_array_items_of_class(uint64_t array, uint64_t cls, uint64_t *out, int cap)
{
    if (!r_is_objc_ptr(array) || !out || cap <= 0) return 0;
    uint64_t n = r_msg(array, r_sel("count"), 0,0,0,0);
    if (n > 512) n = 512;
    uint64_t selObjAt = r_sel("objectAtIndex:");
    uint64_t selKind = r_sel("isKindOfClass:");
    int found = 0;
    for (uint64_t i = 0; i < n && found < cap; i++) {
        uint64_t v = r_msg(array, selObjAt, i, 0,0,0);
        if (!r_is_objc_ptr(v)) continue;
        if (cls && !r_msg(v, selKind, cls, 0,0,0)) continue;
        out[found++] = v;
    }
    return found;
}

uint64_t r_invocation_retained(uint64_t sample, const char *selName,
                               const void *arg, size_t argSize)
{
    uint64_t sel = r_sel(selName);
    uint64_t NSInvocation = r_class("NSInvocation");
    if (!r_is_objc_ptr(sample) || !sel || !r_is_objc_ptr(NSInvocation)) return 0;
    uint64_t sig = r_method_signature(sample, sel);
    if (!r_is_objc_ptr(sig)) return 0;
    uint64_t inv = r_msg_retained_return(NSInvocation, r_sel("invocationWithMethodSignature:"), sig, 0,0,0);
    r_msg(sig, r_sel("release"), 0,0,0,0);
    if (!r_is_objc_ptr(inv)) return 0;
    r_msg(inv, r_sel("setSelector:"), sel, 0,0,0);
    bool ok = t_last_ok;
    size_t argLen = argSize < 8 ? 8 : argSize;
    uint64_t mem = ok ? r_call_stable(R_TIMEOUT, "calloc", 1, argLen, 0,0,0,0,0,0) : 0;
    ok = ok && mem && r_write_remote_arg(mem, arg, argSize, argLen);
    if (ok) {
        r_msg(inv, r_sel("setArgument:atIndex:"), mem, 2, 0,0);
        ok = t_last_ok;
    }
    if (mem) r_free(mem);
    if (!ok) { r_msg(inv, r_sel("release"), 0,0,0,0); return 0; }
    return inv;
}

bool r_invocation_invoke_main(uint64_t inv, uint64_t target)
{
    if (!r_is_objc_ptr(inv) || !r_is_objc_ptr(target)) return false;
    r_msg(inv, r_sel("setTarget:"), target, 0,0,0);
    if (!t_last_ok) return false;
    r_invoke_on_main_wait(inv, r_sel("performSelectorOnMainThread:withObject:waitUntilDone:"), r_sel("invoke"));
    return t_last_ok;
}

bool r_read_nsstring(uint64_t str, char *out, size_t outLen)
{
    if (!r_is_objc_ptr(str) || !out || outLen == 0) return false;
    memset(out, 0, outLen);
    uint64_t buf = r_dlsym_call(R_TIMEOUT, "malloc", outLen, 0,0,0,0,0,0,0);
    if (!buf) return false;
    r_dlsym_call(R_TIMEOUT, "memset", buf, 0, outLen, 0,0,0,0,0);
    bool copied = false;
    if (r_responds(str, "getCString:maxLength:encoding:")) {
        uint64_t ok = r_msg2(str, "getCString:maxLength:encoding:", buf, outLen, 4, 0);
        if ((ok & 0xff) && remote_read(buf, out, outLen - 1)) {
            out[outLen - 1] = '\0';
            copied = out[0] != '\0';
        }
    }
    r_free(buf);
    return copied;
}

// ---- file-system / platform shims --------------------------------------

int check_sandbox_var_rw(void)
{
    if (gCYVarRW) return 0;
    if (access("/private/var/mobile/Library/Preferences", R_OK | W_OK | X_OK) == 0) return 0;
    return -1;
}

bool cy_prepare_var_rw(void)
{
    if (gCYVarRW) return true;
    if (check_sandbox_var_rw() == 0) { gCYVarRW = true; return true; }
    return false;
}

int borrow_sandbox_ext(const char *donor) { (void)donor; return check_sandbox_var_rw(); }
int patch_sandbox_ext(void) { return check_sandbox_var_rw(); }
bool krw_persistence_consume_launchd_root_file_token(void) { return check_sandbox_var_rw() == 0; }

int vnode_apfs_chmod(const char *path, mode_t mode)
{
    if (!path) return -1;
    if (ds_is_ready()) {
        int r = apfs_mod(path, mode);
        if (r == 0) return 0;
    }
    return chmod(path, mode);
}

int vnode_apfs_chown(const char *path, uid_t uid, gid_t gid)
{
    if (!path) return -1;
    if (ds_is_ready()) {
        int r = apfs_own(path, uid, gid);
        if (r == 0) return 0;
    }
    return chown(path, uid, gid);
}

bool excport_gate_blocked(void) { return false; }
