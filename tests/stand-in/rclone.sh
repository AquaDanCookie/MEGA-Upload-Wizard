#!/usr/bin/env bash
# Stands in for rclone in the tests. Each "Mega" remote is a folder under
# STANDIN_ROOT, and the real rclone in STANDIN_RCLONE does the file work.
set -uo pipefail

map() {
    if [[ $1 =~ ^(Mega[0-9]*):(.*)$ ]]; then
        printf '%s/%s/%s' "$STANDIN_ROOT" "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}"
    else
        printf '%s' "$1"
    fi
}

saved() {
    awk -v s="[$1]" -v k="$2 = " '/^\[/ { on = ($0 == s) } on && index($0, k) == 1 { print substr($0, length(k) + 1) }' "$RCLONE_CONFIG"
}

bytes_in() {
    find "$@" -type f -printf '%s\n' 2>/dev/null | awk '{ t += $1 } END { printf "%.0f", t }'
}

if [[ $1 == config || $1 == listremotes || $1 == reveal || $1 == obscure ]]; then
    exec "$STANDIN_RCLONE" "$@"
fi

args=()
hard=0
target=
for arg in "$@"; do
    [[ $arg == --mega-hard-delete ]] && { hard=1; continue; }
    [[ $arg =~ ^Mega[0-9]*: ]] && target=$arg
    args+=("$(map "$arg")")
done
remote=${target%%:*}
folder=$(map "$target")
bin=$STANDIN_ROOT/bin-$remote

case $1 in
    about)
        password=$("$STANDIN_RCLONE" reveal -- "$(saved "$remote" pass)" 2>/dev/null)
        [[ $password == "$STANDIN_PASSWORD" ]] || { echo "login failed" >&2; exit 1; }
        mkdir -p "$STANDIN_ROOT/$remote" "$bin"
        used=$(bytes_in "$STANDIN_ROOT/$remote" "$bin")
        printf '{"total": %s, "used": %s, "free": %s}\n' "$STANDIN_TOTAL" "$used" "$((STANDIN_TOTAL - used))"
        ;;
    link)
        [[ -f $folder && $folder != *nolink* ]] || { echo "no link" >&2; exit 1; }
        name=${folder##*/}
        printf 'https://mega.nz/file/%s#key\n' "${name//[^A-Za-z0-9]/}"
        ;;
    cleanup) rm -rf -- "$bin" && mkdir -p "$bin" ;;
    purge | deletefile)
        [[ -e $folder && $folder != *locked* ]] || { echo "could not delete" >&2; exit 1; }
        if [[ $hard == 1 ]]; then rm -rf -- "$folder"; else mv -- "$folder" "$bin/"; fi
        ;;
    lsf)
        if [[ " $* " == *" ip "* ]]; then
            for path in "$folder"/*/; do
                name=$(basename -- "$path")
                printf 'id%s\t%s/\n' "${name//[^A-Za-z0-9]/}" "$name"
            done
        else
            exec "$STANDIN_RCLONE" "${args[@]}"
        fi
        ;;
    *) exec "$STANDIN_RCLONE" "${args[@]}" ;;
esac
