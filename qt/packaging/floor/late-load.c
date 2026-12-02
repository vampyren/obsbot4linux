/* late-load.c — floor-check.sh's plugin probe (issue #15). Not shipped.
 *
 * Preloaded into the real executable, it takes the place of
 * __libc_start_main: by then the loader has loaded and relocated every library
 * the app starts with (eagerly, with LD_BIND_NOW) and run those libraries'
 * constructors. (The executable's own constructors do not run, nor main().)
 * It then opens $FLOOR_PLUGIN with dlopen(RTLD_NOW | RTLD_LOCAL): Qt opens
 * plugins locally too, and usually binds lazily, so this is stricter than Qt.
 * Results go to the new file $FLOOR_OUT (created exclusively: a second writer
 * fails), not stdout: one "LOADED <name>" line per loaded object, then "OK";
 * or "FAIL <dlerror>". Setup errors go to stderr, exit 2.
 *
 * Its settings are read and removed from the environment in its constructor,
 * so processes started later do not inherit them; a process that inherited
 * them anyway and is not $FLOOR_EXE (a helper a library starts) runs normally,
 * as does any process when FLOOR_EXE is missing, too long or does not resolve. The app
 * itself with FLOOR_PLUGIN or FLOOR_OUT missing or too long stops (exit 2).
 * It needs nothing but libc and defines nothing else, so it changes no library
 * choice the app makes. */
#define _GNU_SOURCE
#include <dlfcn.h>
#include <fcntl.h>
#include <link.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static char plugin[4096], outp[4096], exe[4096];
static int have, too_long;

static void take(const char *name, char *buf) {
    const char *v = getenv(name);
    if (!v || !*v) { have = 0; return; }
    if (strlen(v) >= 4096) { too_long = 1; return; }
    strcpy(buf, v);
}

__attribute__((constructor)) static void settings(void) {
    have = 1;
    take("FLOOR_PLUGIN", plugin); take("FLOOR_OUT", outp); take("FLOOR_EXE", exe);
    unsetenv("LD_PRELOAD"); unsetenv("FLOOR_PLUGIN"); unsetenv("FLOOR_OUT"); unsetenv("FLOOR_EXE");
}

/* Every loaded object but two: the executable (listed with an empty name)
 * and the kernel's vDSO. A relative name is listed as it is: the check
 * rejects it, as it only resolves from one working directory. */
static int show(struct dl_phdr_info *info, size_t size, void *data) {
    (void)size;
    if (info->dlpi_name && *info->dlpi_name && strcmp(info->dlpi_name, "linux-vdso.so.1") != 0)
        fprintf((FILE *)data, "LOADED %s\n", info->dlpi_name);
    return 0;
}

static void setup_error(const char *why) {
    fprintf(stderr, "late-load probe: %s\n", why);
    _exit(2);
}

typedef int (*start_fn)(void *, int, char **, void *, void *, void *, void *);

int __libc_start_main(void *main_fn, int argc, char **argv, void *init, void *fini,
                      void *rtld_fini, void *stack_end) {
    /* First decide whether this process is the app (FLOOR_EXE set, resolving
     * to this executable); anything else runs normally. Were that the app
     * itself (FLOOR_EXE broken), main() runs and no result is written: the
     * check then fails ("did not finish"), never passes. */
    char self[4096], want[4096];
    ssize_t n = readlink("/proc/self/exe", self, sizeof self - 1);
    int is_app = *exe && n > 0 && realpath(exe, want) &&
                 (self[n] = 0, strcmp(self, want) == 0);
    if (!is_app) {
        start_fn real = (start_fn)dlsym(RTLD_NEXT, "__libc_start_main");
        if (!real) setup_error("cannot find the real __libc_start_main");
        return real(main_fn, argc, argv, init, fini, rtld_fini, stack_end);
    }
    if (too_long) setup_error("a FLOOR_PLUGIN or FLOOR_OUT path is too long");
    if (!have) setup_error("FLOOR_PLUGIN, FLOOR_OUT and FLOOR_EXE must all be set");
    int fd = open(outp, O_WRONLY | O_CREAT | O_EXCL, 0644);
    if (fd < 0) setup_error("cannot create the result file FLOOR_OUT (exists already, or not writable)");
    FILE *out = fdopen(fd, "w");
    if (!out) setup_error("cannot write the result file");
    if (!dlopen(plugin, RTLD_NOW | RTLD_LOCAL)) { fprintf(out, "FAIL %s\n", dlerror()); fclose(out); _exit(1); }
    dl_iterate_phdr(show, out);
    fprintf(out, "OK\n");
    _exit(fclose(out) == 0 ? 0 : 2);
}
