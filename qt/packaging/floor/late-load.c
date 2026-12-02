/* late-load.c — floor-check.sh's plugin probe (issue #15). Not shipped.
 *
 * Preloaded into the real executable, it takes the place of
 * __libc_start_main: by then the loader has loaded, relocated (eagerly, with
 * LD_BIND_NOW) and initialised every library the app starts with — exactly
 * the state in which Qt later opens a plugin. Instead of running the app it
 * opens $FLOOR_PLUGIN with RTLD_NOW | RTLD_LOCAL, as Qt does, prints every
 * loaded object ("LOADED /path"), then "OK"; or "FAIL <dlerror>". It never
 * runs main(). It defines nothing else and needs no library but libc, so it
 * changes no library choice the app makes. */
#define _GNU_SOURCE
#include <dlfcn.h>
#include <link.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

static int show(struct dl_phdr_info *info, size_t size, void *data) {
    (void)size; (void)data;
    if (info->dlpi_name && info->dlpi_name[0] == '/') printf("LOADED %s\n", info->dlpi_name);
    return 0;
}

int __libc_start_main(void *main_fn, int argc, char **argv, void *init, void *fini,
                      void *rtld_fini, void *stack_end) {
    (void)main_fn; (void)argc; (void)argv; (void)init; (void)fini; (void)rtld_fini; (void)stack_end;
    const char *plugin = getenv("FLOOR_PLUGIN");
    if (!plugin || !*plugin) { printf("FAIL FLOOR_PLUGIN is not set\n"); fflush(stdout); _exit(2); }
    if (!dlopen(plugin, RTLD_NOW | RTLD_LOCAL)) { printf("FAIL %s\n", dlerror()); fflush(stdout); _exit(1); }
    dl_iterate_phdr(show, NULL);
    printf("OK\n");
    fflush(stdout);
    _exit(0);
}
