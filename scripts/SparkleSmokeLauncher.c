// Test-only entry point. Launch Services need not preserve arguments or HOME.
// Exec the actual candidate in place, always with the fixture's private profile.
#include <mach-o/dyld.h>
#include <limits.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <fcntl.h>
#include <stdio.h>

#define MACOS CASE "/Lenta.app/Contents/MacOS/"
int main(void) {
    char path[PATH_MAX], resolved[PATH_MAX];
    uint32_t size = sizeof path;
    if (_NSGetExecutablePath(path, &size) || !realpath(path, resolved) ||
        strcmp(resolved, MACOS "SmokeLauncher") ||
        !realpath(MACOS "Lenta", resolved) || strcmp(resolved, MACOS "Lenta")) return 2;
    int fd = open(CASE "/launched.pid", O_WRONLY | O_CREAT | O_EXCL, 0600);
    if (fd < 0 || dprintf(fd, "%d\n", getpid()) < 0 || close(fd)) return 3;
    char *args[] = {MACOS "Lenta", "--smoke-test-output", CASE "/reopened.json",
                    "-recordingEnabled", "NO", "-mouse.enabled", "NO", "-updates.automatic", "NO", NULL};
    char *env[] = {"PATH=/usr/bin:/bin:/usr/sbin:/sbin", "HOME=" CASE "/home",
                   "CFFIXED_USER_HOME=" CASE "/home", "TMPDIR=" CASE "/temp/", NULL};
    execve(args[0], args, env);
    return 4;
}
