#include <ruby.h>

#ifdef __linux__
#include <errno.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/prctl.h>

static void
read_env_range(unsigned long *env_start, unsigned long *env_end)
{
    char stat[4096];
    char *field;
    char *end;
    FILE *file = fopen("/proc/self/stat", "r");
    int error = 0;
    int number;
    size_t length;

    if (file == NULL)
        rb_sys_fail("fopen(/proc/self/stat)");

    length = fread(stat, 1, sizeof(stat), file);
    if (ferror(file))
        error = errno == 0 ? EIO : errno;
    fclose(file);

    if (error != 0)
        rb_syserr_fail(error, "fread(/proc/self/stat)");
    if (length == sizeof(stat))
        rb_raise(rb_eRuntimeError, "/proc/self/stat is too large");
    if (length == 0)
        rb_raise(rb_eRuntimeError, "empty /proc/self/stat");
    stat[length] = '\0';

    field = strrchr(stat, ')');
    if (field == NULL || field[1] != ' ')
        rb_raise(rb_eRuntimeError, "invalid /proc/self/stat");
    field += 2;

    for (number = 3; number < 50; number++) {
        field = strchr(field, ' ');
        if (field == NULL)
            rb_raise(rb_eRuntimeError, "missing env_start in /proc/self/stat");
        field++;
    }

    errno = 0;
    *env_start = strtoul(field, &end, 10);
    if (errno != 0 || end == field || *env_start == 0)
        rb_raise(rb_eRuntimeError, "invalid env_start in /proc/self/stat");

    field = end;
    errno = 0;
    *env_end = strtoul(field, &end, 10);
    if (errno != 0 || end == field || *env_end < *env_start)
        rb_raise(rb_eRuntimeError, "invalid env_end in /proc/self/stat");
}

static void
ensure_environment_is_detached(unsigned long env_start, unsigned long env_end)
{
    extern char **environ;
    char **entry;

    for (entry = environ; entry != NULL && *entry != NULL; entry++) {
        uintptr_t address = (uintptr_t)*entry;

        if (address >= env_start && address < env_end)
            rb_raise(rb_eRuntimeError, "Ruby ENV overlaps /proc/self/environ");
    }
}

static void
rewrite_proc_data(bool mask)
{
    unsigned long env_start;
    unsigned long env_end;
    char *entry;

    read_env_range(&env_start, &env_end);
    ensure_environment_is_detached(env_start, env_end);

    for (entry = (char *)env_start; entry < (char *)env_end;) {
        size_t remaining;
        char *terminator;

        if (*entry == '\0') {
            entry++;
            continue;
        }

        remaining = (char *)env_end - entry;
        terminator = memchr(entry, '\0', remaining);

        if (terminator == NULL) {
            if (mask)
                rb_raise(rb_eRuntimeError, "invalid environment data");
            memset(entry, 0, remaining);
            break;
        }

        /* musl's dynamic linker keeps a pointer to the original value. */
        if (strncmp(entry, "LD_LIBRARY_PATH=", sizeof("LD_LIBRARY_PATH=") - 1) != 0) {
            if (mask) {
                char *equals = memchr(entry, '=', terminator - entry);

                if (equals != NULL && terminator - equals > 3)
                    memset(equals + 2, '*', terminator - equals - 3);
            } else {
                memset(entry, 0, terminator - entry);
            }
        }

        entry = terminator + 1;
    }
}

static VALUE
scrub_proc_data(VALUE environment)
{
    (void)environment;
    rewrite_proc_data(false);
    return Qnil;
}

static VALUE
mask_proc_data(VALUE environment)
{
    (void)environment;
    rewrite_proc_data(true);
    return Qnil;
}

static VALUE
drop_proc_data(VALUE environment)
{
    unsigned long env_start;
    unsigned long env_end;

    (void)environment;
    read_env_range(&env_start, &env_end);
    if (prctl(PR_SET_MM, PR_SET_MM_ENV_END, env_start, 0L, 0L) == -1)
        rb_sys_fail("prctl(PR_SET_MM_ENV_END)");

    return Qnil;
}
#else
static VALUE
scrub_proc_data(VALUE environment)
{
    (void)environment;
    return Qnil;
}

static VALUE
mask_proc_data(VALUE environment)
{
    (void)environment;
    return Qnil;
}

static VALUE
drop_proc_data(VALUE environment)
{
    (void)environment;
    return Qnil;
}
#endif

RUBY_FUNC_EXPORTED void
Init_envameleon(void)
{
    ID environment_id = rb_intern2("ENV", 3);
    VALUE environment = rb_const_get(rb_cObject, environment_id);

    rb_define_singleton_method(environment, "scrub_proc_data", scrub_proc_data, 0);
    rb_define_singleton_method(environment, "mask_proc_data", mask_proc_data, 0);
    rb_define_singleton_method(environment, "drop_proc_data", drop_proc_data, 0);
}
