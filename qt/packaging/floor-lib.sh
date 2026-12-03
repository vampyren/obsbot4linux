# Helpers for floor-check.sh (issue #15). Sourced, not executed;
# tests/test-floor-check.sh drives them directly. Pure bash, no floor needed.

# The loader's trace lines we accept; anything else is a problem (default-deny).
FLOOR_RE_VDSO=$'^\tlinux-vdso\\.so\\.1 \\(0x[0-9a-f]+\\)$'
FLOOR_RE_NAMED=$'^\t[^[:space:]]+ => (/[^[:space:]]+) \\(0x[0-9a-f]+\\)$'
FLOOR_RE_PATH=$'^\t(/[^[:space:]]+) \\(0x[0-9a-f]+\\)$'

# parse_loader_trace OUT ERR STATUS PATHS: read one eager loader trace
# (LD_TRACE_LOADED_OBJECTS + LD_BIND_NOW + LD_WARN). The loader exits 0 even
# when symbols are missing — it reports "undefined symbol" and "version ... not
# found" on stderr and "=> not found" on stdout — so success means: exit 0, an
# empty stderr, and every stdout line a resolved object. Writes the resolved
# absolute paths to PATHS; prints every problem line, indented, on stderr.
parse_loader_trace() {
    local line bad=0
    : > "$4" || return 2
    [ "$3" = 0 ] || { echo "    loader exited with status $3" >&2; bad=1; }
    if [ -s "$2" ]; then sed 's/^/    /' "$2" >&2; bad=1; fi
    [ -s "$1" ] || { echo "    loader listed no objects" >&2; bad=1; }
    while IFS= read -r line || [ -n "$line" ]; do
        if [[ $line =~ $FLOOR_RE_VDSO ]]; then :
        elif [[ $line =~ $FLOOR_RE_NAMED || $line =~ $FLOOR_RE_PATH ]]; then
            printf '%s\n' "${BASH_REMATCH[1]}" >> "$4"
        else
            printf '    %s\n' "$line" >&2; bad=1
        fi
    done < "$1"
    return $bad
}

# parse_late_load OUT STATUS PATHS: read the result file of one run of the
# late-load probe (floor/late-load.c). Success means: exit 0, the last line
# "OK", and every other line "LOADED /absolute/path" (a relative name fails). A "FAIL ..." line is the
# loader's own reason. Writes the loaded paths to PATHS; prints problems on
# stderr. (The app's own output is not judged: its libraries may log while
# they initialise.)
parse_late_load() {
    local line last='' bad=0
    : > "$3" || return 2
    while IFS= read -r line || [ -n "$line" ]; do
        case $line in
            'LOADED /'*) printf '%s\n' "${line#LOADED }" >> "$3" ;;
            'LOADED '*) printf '    loaded through a relative path, which resolves only from one working directory: %s\n' "${line#LOADED }" >&2; bad=1 ;;
            OK) ;;
            'FAIL '*) printf '    %s\n' "${line#FAIL }" >&2; bad=1 ;;
            *) printf '    unexpected output: %s\n' "$line" >&2; bad=1 ;;
        esac
        last=$line
    done < "$1"
    [ "$last" = OK ] || { [ $bad -eq 1 ] || echo "    the probe did not finish (no OK)" >&2; bad=1; }
    [ "$2" = 0 ] || { echo "    the run exited with status $2" >&2; bad=1; }
    return $bad
}

# floor_path_entries SPEC: print each ':'-separated entry of a library search
# path, one per line, keeping empty ones ("lib:" is "lib" and "", "" is "").
floor_path_entries() {
    local rest=$1
    while :; do
        printf '%s\n' "${rest%%:*}"
        case $rest in *:*) rest=${rest#*:} ;; *) return 0 ;; esac
    done
}

# floor_role REL: how the app loads the ELF at AppDir-relative path REL.
#   exe     — usr/bin/obsbot4linux, started by AppRun
#   plugin  — anything under usr/plugins or usr/qml: Qt dlopens it into the app
#   library — under usr/lib: loaded only as a dependency of the two above
#   unsafe  — whitespace, ':' or control characters in the path: not used by Qt
#             deployments, and the check's path handling does not take them
#   unknown — anywhere else: no known loading context, so it cannot be checked
floor_role() {
    case $1 in
        *[[:space:]:]*|*[[:cntrl:]]*) echo unsafe ;;
        usr/bin/obsbot4linux)         echo exe ;;
        usr/plugins/*|usr/qml/*)      echo plugin ;;
        usr/lib/*)                    echo library ;;
        *)                            echo unknown ;;
    esac
}

# floor_system_path P: true when P (a path inside the floor) is a system
# library location, i.e. something the user's own distribution provides.
floor_system_path() {
    case $1 in
        /lib/*|/lib64/*|/usr/lib/*|/usr/lib64/*) return 0 ;;
        *) return 1 ;;
    esac
}
