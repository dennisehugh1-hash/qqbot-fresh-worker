/*
 * block-qqpatch.c — LD_PRELOAD shim that blocks QQ's official update check.
 *
 * QQ (Linux NT 3.2.34, native major.node) polls its HotUpdate service at
 * https://qqpatch.gtimg.cn/hotUpdate_new for new versions and silently
 * installs them ("autoUpdate"). There is no official switch to turn it
 * off, so this shim makes getaddrinfo() fail (EAI_NONAME) for exactly
 * that one hostname. Everything else passes through untouched.
 *
 * The update check cannot learn a new version if it cannot resolve the
 * host, so no download is ever staged and the pinned version stays.
 * Theme images / dynamic modules served from the same host also stop
 * loading; a headless bot does not need them.
 *
 * Safety: only the exact hostname "qqpatch.gtimg.cn" is blocked.
 * A load failure of this .so is non-fatal (ld.so warns and continues).
 * Blocked attempts are appended to ~/workspace/qqbot/logs/qqpatch-block.log
 * so the block can be verified from the log after QQ restarts.
 *
 * Build: gcc -shared -fPIC -O2 -o block-qqpatch.so block-qqpatch.c -ldl
 * Use:   LD_PRELOAD=$HOME/workspace/qqbot/block-qqpatch.so
 *        (wired into qqbot-qq.service; takes effect at next QQ start)
 */
#define _GNU_SOURCE
#include <dlfcn.h>
#include <netdb.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <fcntl.h>
#include <unistd.h>

#define BLOCKED_HOST "qqpatch.gtimg.cn"
#define LOG_SUFFIX "/workspace/qqbot/logs/qqpatch-block.log"

static void log_blocked(const char *func)
{
    const char *home = getenv("HOME");
    char path[512];
    if (!home)
        return;
    snprintf(path, sizeof(path), "%s%s", home, LOG_SUFFIX);
    int fd = open(path, O_WRONLY | O_CREAT | O_APPEND, 0644);
    if (fd < 0)
        return;
    char buf[256];
    time_t t = time(NULL);
    struct tm tmv;
    localtime_r(&t, &tmv);
    int n = snprintf(buf, sizeof(buf),
                     "%04d-%02d-%02d %02d:%02d:%02d blocked %s(" BLOCKED_HOST ")\n",
                     tmv.tm_year + 1900, tmv.tm_mon + 1, tmv.tm_mday,
                     tmv.tm_hour, tmv.tm_min, tmv.tm_sec, func);
    if (n > 0) {
        ssize_t w = write(fd, buf, (size_t)n);
        (void)w;
    }
    close(fd);
}

int getaddrinfo(const char *node, const char *service,
                const struct addrinfo *hints, struct addrinfo **res)
{
    static int (*real_getaddrinfo)(const char *, const char *,
                                   const struct addrinfo *,
                                   struct addrinfo **) = NULL;
    if (!real_getaddrinfo) {
        real_getaddrinfo = dlsym(RTLD_NEXT, "getaddrinfo");
        if (!real_getaddrinfo)
            return EAI_SYSTEM;
    }
    if (node && strcmp(node, BLOCKED_HOST) == 0) {
        log_blocked("getaddrinfo");
        return EAI_NONAME;
    }
    return real_getaddrinfo(node, service, hints, res);
}

struct hostent *gethostbyname(const char *name)
{
    static struct hostent *(*real_gethostbyname)(const char *) = NULL;
    if (!real_gethostbyname) {
        real_gethostbyname = dlsym(RTLD_NEXT, "gethostbyname");
        if (!real_gethostbyname)
            return NULL;
    }
    if (name && strcmp(name, BLOCKED_HOST) == 0) {
        log_blocked("gethostbyname");
        h_errno = HOST_NOT_FOUND;
        return NULL;
    }
    return real_gethostbyname(name);
}
