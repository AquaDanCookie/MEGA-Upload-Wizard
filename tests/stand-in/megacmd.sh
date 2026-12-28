#!/usr/bin/env bash
# Stands in for MEGAcmd in the tests, as mega-<command> or as MEGAclient.exe <command>.
set -uo pipefail

name=${0##*/}
if [[ $name == mega-* ]]; then command=${name#mega-}; else command=$1; shift; fi
user=$STANDIN_ROOT/megacmd-user
shared=$STANDIN_ROOT/megacmd-shared
link='https://mega.nz/folder/AbC_1-2#kEy_3-4'
[[ ${STANDIN_BACKGROUND:-} == 1 ]] && sleep 8 &

case $command in
    whoami)
        [[ -s $user ]] || { echo "Not logged in." >&2; exit 57; }
        echo "Account e-mail: $(<"$user")"
        ;;
    logout) rm -f "$user" ;;
    login)
        [[ $2 == "$STANDIN_PASSWORD" ]] || { echo "Login failed" >&2; exit 9; }
        printf '%s' "$1" >"$user"
        ;;
    put)
        shift
        target=${*: -1}
        cp -r -- "${@:1:$#-1}" "$STANDIN_ROOT/Mega$target"
        ;;
    export)
        if [[ $1 == -a ]]; then
            [[ -d $STANDIN_ROOT/Mega$2 ]] || { echo "Nodes not found: $2"; exit 53; }
            if grep -qsxF -- "$2" "$shared"; then
                echo "$2 is already exported. Use -d to delete it"
                exit 54
            fi
            echo "$2" >>"$shared"
            echo "Exported $2: $link"
        else
            echo "$1 (folder, shared as exported permanent folder link: $link)"
        fi
        ;;
esac
