/* late-load.c — floor-check.sh's plugin probe (issue #15). Not shipped.
 *
 * Preloaded into the real executable, it takes the place of
 * __libc_start_main: by then the loader has loaded and relocated every library
 * the app starts with (eagerly, with LD_BIND_NOW) and run those libraries'
 * constructors. (The executable's own constructors do not run, nor main().)
 * It then opens $FLOOR_PLUGIN with dlopen(RTLD_NOW | RTLD_LOCAL): Qt opens
 * plugins locally too, and usually binds lazily, so this is stricter than Qt.
 * Results go to the file $FLOOR_OUT, not stdout (libraries may print there):
 * one "LOADED /path" line per loaded object, then "OK"; or "FAIL <dlerror>".
 * It removes its own settings from the environment first, so a process a
 * library starts does not run the probe again. It needs nothing but libc and
 * defines nothing else, so it changes no library choice the app makes. */
#define _GNU_SOURCE
#include <dlfcn.h>
#include <link.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static int show(struct dl_phdr_info *info, size_t size, void *data) {
    (void)size;
    if (info->dlpi_name && info->dlpi_name[0] == '/') fprintf((FILE *)data, "LOADED %s\n", info->dlpi_name);
    return 0;
}

int __libc_start_main(void *main_fn, int argc, char **argv, void *init, void *fini,
                      void *rtld_fini, void *stack_end) {
    (void)main_fn; (void)argc; (void)argv; (void)init; (void)fini; (void)rtld_fini; (void)stack_end;
    const char *plugin = getenv("FLOOR_PLUGIN"), *outp = getenv("FLOOR_OUT");
    char target[4096];
    if (!outp || !*outp) _exit(2);
    FILE *out = fopen(outp, "w");
    if (!out) _exit(2);
    if (!plugin || !*plugin || strlen(plugin) >= sizeof target) { fprintf(out, "FAIL FLOOR_PLUGIN is not set\n"); fclose(out); _exit(2); }
    strcpy(target, plugin);
    unsetenv("LD_PRELOAD"); unsetenv("FLOOR_PLUGIN"); unsetenv("FLOOR_OUT");
    if (!dlopen(target, RTLD_NOW | RTLD_LOCAL)) { fprintf(out, "FAIL %s\n", dlerror()); fclose(out); _exit(1); }
    dl_iterate_phdr(show, out);
    fprintf(out, "OK\n");
    _exit(fclose(out) == 0 ? 0 : 2);
}
