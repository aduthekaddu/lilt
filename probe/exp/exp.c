#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <spawn.h>
#include <signal.h>
#include <dlfcn.h>
#include <libproc.h>
#include <sys/wait.h>
#include <sys/proc_info.h>
typedef int (*disclaim_t)(posix_spawnattr_t *, int);
typedef pid_t (*resp_t)(pid_t);
typedef int (*check_t)(pid_t, const char *, int, ...);
extern char **environ;
static resp_t resp; static check_t check;
static void look(const char *when, pid_t root, pid_t child, const char *data) {
  printf("   without the flag: mark %d other %d none %d data-folder %d\n", check(child, "mach-lookup", 2, "dev.lilt.mark"), check(child, "mach-lookup", 2, "dev.lilt.mark.other"), check(child, "mach-lookup", 0), check(child, "file-write-data", 1, strncmp(data, "/", 1) ? "" : data));
  printf("   mark %d other-name %d | self mark %d\n", check(child, "mach-lookup", 2 | 0x40000000, "dev.lilt.mark"), check(child, "mach-lookup", 2 | 0x40000000, "dev.lilt.mark.other"), check(getpid(), "mach-lookup", 2 | 0x40000000, "dev.lilt.mark"));
  printf("%s: root %d child %d alive %d responsible %d own %d | sandboxed %d write-data %d write-tmp %d | self sandboxed %d\n", when, root, child, kill(child, 0) == 0, resp(child), resp(getpid()),
    check(child, NULL, 0), check(child, "file-write-data", 1 | 0x40000000, data), check(child, "file-write-data", 1 | 0x40000000, "/private/tmp/zzz"), check(getpid(), NULL, 0));
}
int main(int argc, char **argv) {
  setvbuf(stdout, NULL, _IONBF, 0);
  resp = dlsym(RTLD_DEFAULT, "responsibility_get_pid_responsible_for_pid"); check = dlsym(RTLD_DEFAULT, "sandbox_check");
  disclaim_t d = dlsym(RTLD_DEFAULT, "responsibility_spawnattrs_setdisclaim");
  int *flag = dlsym(RTLD_DEFAULT, "SANDBOX_CHECK_NO_REPORT"); printf("no-report %x\n", flag ? *flag : -1);
  printf("symbols %d %d %d\n", resp != 0, check != 0, d != 0);
  char data[1024], file[1100], prof[2048]; realpath(argv[1], data); snprintf(file, sizeof file, "%s/child", data); unlink(file);
  for (int stays = 0; stays < 2; stays++) {
    posix_spawnattr_t a; posix_spawnattr_init(&a); d(&a, 1); posix_spawnattr_setflags(&a, POSIX_SPAWN_SETPGROUP); posix_spawnattr_setpgroup(&a, 0);
    char script[3000]; snprintf(script, sizeof script, "perl -MPOSIX -e 'exit if fork; setsid(); open F, \">\", \"%s\"; print F $$; close F; close STDIN; close STDOUT; close STDERR; exec \"sleep\", \"30\"'; sleep %d; exit 3", file, stays ? 20 : 1);
    snprintf(prof, sizeof prof, "(version 1)(deny default)(allow process*)(allow sysctl-read)(allow mach-lookup (global-name \"dev.lilt.mark\"))(allow file-read*)(allow file-map-executable)(allow file-write* (subpath \"%s\"))", data);
    char *args[] = {"/usr/bin/sandbox-exec", "-p", prof, "/bin/sh", "-c", script, NULL};
    pid_t root; int r = posix_spawn(&root, args[0], NULL, &a, args, environ); printf("spawn %d\n", r);
    usleep(700000); FILE *f = fopen(file, "r"); int child = 0; if (f) { fscanf(f, "%d", &child); fclose(f); }
    char probe[1100]; snprintf(probe, sizeof probe, "%s/x", data);
    look("root alive", root, child, probe);
    if (stays) { kill(root, SIGSTOP); usleep(1000); look("root stopped", root, child, probe); kill(root, SIGKILL); }
    siginfo_t info; waitid(P_PID, root, &info, WEXITED | WNOWAIT); look("root zombie", root, child, probe);
    int s; waitpid(root, &s, 0); look("root reaped", root, child, probe); usleep(300000); look("later", root, child, probe);
    kill(child, SIGKILL); unlink(file);
  }
}
