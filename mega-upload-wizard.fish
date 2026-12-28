#!/usr/bin/env fish

# Uploads one file or folder to MEGA and returns a public share link.

set -g cleanup_paths
set -g REMOTE
set -g free_bytes
set -g SOURCE
set -g SOURCE_KIND
set -g SOURCE_BYTES
set -g FILE_COUNT
set -g FOLDER_MODE
set -g DEST_REL
set -g DEST_CREATE
set -g UPLOAD_NAME
set -g TARGET
set -g OVERWRITE
set -g DRIVE_LIST
set -g about_total
set -g about_used
set -g about_free

function tint
    if test -t 1
        set_color $argv
    end
end

function cleanup
    for path in $cleanup_paths
        if test -n "$path"; and test -e "$path"
            rm -rf -- "$path"
        end
    end
end

trap cleanup EXIT
trap 'cleanup; exit 130' INT TERM

function finish --argument-names code
    printf '\n'
    if test -t 0
        read -P "Press Enter to close..." ignored
    end
    exit $code
end

function fail --argument-names message
    tint --bold red
    printf '\nError: %s\n' "$message"
    tint normal
    finish 1
end

function cancel --argument-names message
    printf '\n%s\n' "$message"
    finish 0
end

function heading --argument-names text
    printf '\n'
    tint --bold cyan
    printf '%s\n' "$text"
    tint normal
end

function ask_yes_no --argument-names prompt default
    while true
        read -P "$prompt " answer
        or fail "No input received."
        set answer (string lower -- (string trim -- "$answer"))
        if test -z "$answer"
            set answer $default
        end
        switch $answer
            case y yes
                return 0
            case n no
                return 1
            case '*'
                printf 'Answer y or n.\n'
        end
    end
end

function bytes_label --argument-names bytes
    if test -z "$bytes"
        printf unknown
    else if type -q numfmt
        numfmt --to=iec-i --suffix=B -- "$bytes"
    else
        printf '%s bytes' "$bytes"
    end
end

function path_bytes --argument-names path
    if test -f "$path"
        stat -c %s -- "$path" 2>/dev/null
        return
    end
    set -l out (du -sb -- "$path" 2>/dev/null)
    set -l first (string split -f1 \t -- "$out")
    if string match -q -r '^[0-9]+$' -- "$first"
        printf '%s' "$first"
    end
end

function exceeds_free --argument-names bytes
    if test -z "$bytes"; or test -z "$free_bytes"
        return 1
    end
    test "$bytes" -gt "$free_bytes"
end

function find_mega_remotes
    for remote in (rclone listremotes 2>/dev/null | string replace -r ':$' '')
        if rclone config show "$remote" 2>/dev/null | string match -q '*type = mega*'
            printf '%s\n' "$remote"
        end
    end
end

function config_path
    rclone config file 2>/dev/null | tail -n 1 | string trim
end

function config_value --argument-names remote key
    awk -v want="$remote" -v key="$key = " '
        /^\[/ { sec = substr($0, 2, length($0) - 2) }
        sec == want && index($0, key) == 1 { print substr($0, length(key) + 1); exit }
    ' (config_path)
end

function saved_password_for --argument-names remote
    config_value "$remote" pass
end

function megacmd_user
    if type -q mega-whoami
        timeout 60 mega-whoami </dev/null 2>/dev/null | string match -r -g 'Account e-mail: (\S+)'
    end
end

# MEGAcmd holds a single login of its own, separate from rclone's accounts.
function use_megacmd_account --argument-names remote
    set -l email (config_value "$remote" user)
    if test -z "$email"
        return 1
    end
    set -l current (megacmd_user)
    if test -n "$current"
        if string match -i -q -- "$email" "$current"
            return 0
        end
        if not ask_yes_no "MEGAcmd is logged in as $current. Switch it to $email? Any MEGAcmd syncs are removed. (y/n) [y]:" y
            return 1
        end
        timeout 60 mega-logout </dev/null >/dev/null 2>&1
    end
    set -l password (rclone reveal -- (saved_password_for "$remote") 2>/dev/null)
    if test -z "$password"
        return 1
    end
    printf 'Logging MEGAcmd in as %s. This can take a minute.\n' "$email"
    timeout --foreground 300 mega-login "$email" "$password"
    set current (megacmd_user)
    string match -i -q -- "$email" "$current"
end

function megacmd_folder_link --argument-names path
    set -g FOLDER_LINK
    set -l pattern 'https://mega\.nz/folder/[A-Za-z0-9_-]+#[A-Za-z0-9_-]+'
    set -l output (mktemp)
    set -a cleanup_paths "$output"
    for attempt in 1 2 3
        # tee keeps MEGAcmd's first-export copyright question visible.
        timeout --foreground 180 mega-export -a "$path" 2>&1 | tee "$output"
        set -g FOLDER_LINK (string match -r -- $pattern <"$output")
        # -a fails on an already shared folder, so read the existing link.
        if test -z "$FOLDER_LINK"; and string match -q '*already exported*' <"$output"
            printf 'This folder was already shared, so its existing link is used.\n'
            set -l prefix "$path (folder, "
            for line in (timeout 60 mega-export "$path" </dev/null 2>/dev/null)
                if test (string sub -l (string length -- "$prefix") -- "$line") = "$prefix"
                    set -g FOLDER_LINK (string match -r -- $pattern "$line")
                end
            end
        end
        if test -n "$FOLDER_LINK"
            return 0
        end
        if test $attempt -lt 3
            sleep 5
        end
    end
    return 1
end

# An empty saved password means the account is logged out.
function is_logged_out --argument-names remote
    set -l obscured (saved_password_for "$remote")
    if test -z "$obscured"
        return 0
    end
    set -l revealed (rclone reveal -- "$obscured" 2>/dev/null)
    test -z "$revealed"
end

function log_out --argument-names remote
    set -l conf (config_path)
    set -l backup "$conf.bak-"(date +%Y%m%d-%H%M%S)
    if not cp -- "$conf" "$backup"
        printf 'Could not back up the rclone config. Nothing was changed.\n'
        return 1
    end
    if not rclone config update "$remote" pass= session_id= master_key= >/dev/null 2>&1
        printf 'Could not log out of %s. The config backup is at %s\n' "$remote" "$backup"
        return 1
    end
    printf 'Logged out of %s. Its saved password was removed.\n' "$remote"
    printf 'Config backup: %s\n' "$backup"
    set -l email (config_value "$remote" user)
    set -l current (megacmd_user)
    if test -n "$current"; and string match -i -q -- "$email" "$current"
        timeout 60 mega-logout </dev/null >/dev/null 2>&1
        and printf 'Logged MEGAcmd out of %s too.\n' "$current"
    end
end

function log_in --argument-names remote
    heading "Log in to $remote"
    read -s -P "MEGA password: " password
    or return 1
    printf '\n'
    if test -z "$password"
        printf 'No password entered.\n'
        return 1
    end
    rclone config password "$remote" pass -- "$password" >/dev/null 2>&1
    if not rclone about "$remote:" --json >/dev/null 2>&1
        rclone config update "$remote" pass= session_id= master_key= >/dev/null 2>&1
        printf 'Could not log in to %s. Check the password and try again.\n' "$remote"
        return 1
    end
    printf 'Logged in to %s.\n' "$remote"
end

function read_index --argument-names count prompt
    while true
        read -P "$prompt" answer
        or return 1
        set answer (string trim -- "$answer")
        if test -z "$answer"
            return 1
        end
        if string match -q -r '^[0-9]+$' -- "$answer"; and test "$answer" -ge 1; and test "$answer" -le "$count"
            printf '%s' "$answer"
            return 0
        end
        printf 'Enter a number from 1 to %d, or press Enter to go back.\n' "$count"
    end
end

function add_account
    heading "Add a MEGA account"
    read -P "MEGA email: " email
    or return 1
    set email (string trim -- "$email")
    if not string match -q -r '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$' -- "$email"
        printf 'Enter the email address used for MEGA.\n'
        return 1
    end
    read -s -P "MEGA password: " password
    or return 1
    printf '\n'
    if test -z "$password"
        printf 'No password entered.\n'
        return 1
    end

    set -l name Mega
    set -l taken (rclone listremotes 2>/dev/null | string replace -r ':$' '')
    set -l suffix 2
    while contains -- "$name" $taken
        set name "Mega$suffix"
        set suffix (math $suffix + 1)
    end

    if not rclone config create "$name" mega user="$email" pass="$password" --obscure >/dev/null 2>&1
        printf 'Could not save the account.\n'
        return 1
    end
    if not rclone about "$name:" --json >/dev/null 2>&1
        rclone config delete "$name" >/dev/null 2>&1
        printf 'Could not log in to %s. Check the email and password and try again.\n' "$email"
        return 1
    end
    printf 'Added and logged in to %s as %s.\n' "$name" "$email"
    set -g REMOTE $name
    return 0
end

function load_about --argument-names remote
    set -g about_total
    set -g about_used
    set -g about_free
    set -l json (rclone about "$remote:" --json 2>/dev/null | string collect)
    if test -z "$json"
        return 1
    end
    set -l m (string match -r '"total"\s*:\s*([0-9]+)' -- "$json")
    and set -g about_total $m[2]
    set m (string match -r '"used"\s*:\s*([0-9]+)' -- "$json")
    and set -g about_used $m[2]
    set m (string match -r '"free"\s*:\s*([0-9]+)' -- "$json")
    and set -g about_free $m[2]
    return 0
end

# The whole drive is listed once and browsed from this file, so moving
# between folders does not wait on MEGA.
function load_listing --argument-names remote
    if test -z "$DRIVE_LIST"
        set -g DRIVE_LIST (mktemp)
        set -a cleanup_paths "$DRIVE_LIST"
    end
    printf 'Reading the file list of %s. This can take a moment.\n' "$remote:"
    rclone lsf "$remote:" -R --format spt --separator \t >"$DRIVE_LIST" 2>/dev/null
end

# Prints kind, size, file count, date and name for each item in one folder,
# largest first. Folder sizes include everything inside them.
function drive_entries --argument-names prefix
    env PREFIX="$prefix" awk -F '\t' '
        BEGIN { pre = ENVIRON["PREFIX"] }
        index($2, pre) != 1 { next }
        {
            rest = substr($2, length(pre) + 1)
            if (rest == "") next
            slash = index(rest, "/")
            if (slash == 0) {
                key = "f\t" rest
                size[key] += $1
                date[key] = substr($3, 1, 10)
                next
            }
            key = "d\t" substr(rest, 1, slash - 1)
            if (!(key in size)) size[key] = 0
            if (slash == length(rest)) {
                date[key] = substr($3, 1, 10)
                next
            }
            if (substr(rest, length(rest)) != "/") {
                size[key] += $1
                files[key]++
            }
        }
        END {
            for (k in size) {
                d = date[k] == "" ? "-" : date[k]
                printf "%s\t%.0f\t%d\t%s\t%s\n", substr(k, 1, 1), size[k], files[k], d, substr(k, 3)
            }
        }
    ' "$DRIVE_LIST" | sort -t \t -k2,2nr -k5,5
end

function listed_bytes
    awk -F '\t' '$1 >= 0 { t += $1 } END { printf "%.0f", t }' "$DRIVE_LIST"
end

function item_label --argument-names item
    set -l f (string split -m 4 \t -- "$item")
    if test "$f[1]" = d
        set -l files "$f[3] files"
        if test "$f[3]" = 1
            set files "1 file"
        end
        printf '%s/  (%s, %s)' "$f[5]" "$files" (bytes_label "$f[2]")
    else
        printf '%s  (%s)' "$f[5]" (bytes_label "$f[2]")
    end
end

# Turns "2 4-6" into 2 4 5 6. Fails on anything outside 1..count.
function parse_selection --argument-names count text
    set -l picked
    for token in (string split -n ' ' -- (string replace -a ',' ' ' -- "$text"))
        set -l range
        if string match -q -r '^[0-9]+$' -- "$token"
            set range $token $token
        else if string match -q -r '^[0-9]+-[0-9]+$' -- "$token"
            set range (string split - -- "$token")
        else
            return 1
        end
        if test $range[1] -lt 1; or test $range[2] -gt $count; or test $range[1] -gt $range[2]
            return 1
        end
        for i in (seq $range[1] $range[2])
            contains -- $i $picked
            or set -a picked $i
        end
    end
    if test (count $picked) -eq 0
        return 1
    end
    printf '%s\n' $picked
end

function delete_items --argument-names remote prefix
    set -l items $argv[3..-1]
    set -l total_bytes (printf '%s\n' $items | awk -F '\t' '{ t += $2 } END { printf "%.0f", t }')
    set -l n (count $items)
    set -l noun items
    if test $n -eq 1
        set noun item
    end

    heading "Delete from $remote:/$prefix"
    for item in $items
        printf '  %s\n' (item_label "$item")
    end
    printf 'Total: %s\n\n' (bytes_label "$total_bytes")
    printf '  1. Move to the MEGA rubbish bin (can be restored in MEGA web, but still uses storage until the bin is emptied)\n'
    printf '  2. Delete permanently (frees the space now, cannot be undone)\n'

    set -l flags
    while true
        read -P "Choice (Enter to cancel): " answer
        or fail "No input received."
        switch (string trim -- "$answer")
            case ''
                printf 'Nothing was deleted.\n'
                return 1
            case 1
                break
            case 2
                if not ask_yes_no "Permanently delete $n $noun ("(bytes_label "$total_bytes")")? This cannot be undone. (y/n) [n]:" n
                    printf 'Nothing was deleted.\n'
                    return 1
                end
                set flags --mega-hard-delete
                break
            case '*'
                printf 'Answer 1 or 2, or press Enter to cancel.\n'
        end
    end

    set -l failed 0
    for item in $items
        set -l f (string split -m 4 \t -- "$item")
        set -l path "$remote:$prefix$f[5]"
        set -l shown $f[5]
        set -l err
        if test "$f[1]" = d
            set shown "$shown/"
            printf '  Deleting %s ... ' "$shown"
            set err (rclone purge $flags "$path" 2>&1 >/dev/null)
        else
            printf '  Deleting %s ... ' "$shown"
            set err (rclone deletefile $flags "$path" 2>&1 >/dev/null)
        end
        if test $status -eq 0
            printf 'done\n'
        else
            set failed (math $failed + 1)
            printf 'failed\n'
            if test (count $err) -gt 0
                printf '    %s\n' "$err[-1]"
            end
        end
    end

    if test $failed -gt 0
        tint --bold yellow
        printf '%d of %d could not be deleted.\n' $failed $n
        tint normal
    end
    if test -z "$flags"
        printf 'Moved to the rubbish bin. Type e to empty it and free the space.\n'
    end
    return 0
end

function empty_rubbish_bin --argument-names remote
    printf 'This permanently deletes everything in the rubbish bin of %s, including things deleted earlier in MEGA web or the MEGA apps.\n' "$remote"
    if not ask_yes_no "Empty the rubbish bin? (y/n) [n]:" n
        printf 'The rubbish bin was not emptied.\n'
        return 1
    end
    printf 'Emptying the rubbish bin...\n'
    set -l err (rclone cleanup "$remote:" 2>&1 >/dev/null)
    if test $status -ne 0
        printf 'Could not empty the rubbish bin.\n'
        if test (count $err) -gt 0
            printf '  %s\n' "$err[-1]"
        end
        return 1
    end
    printf 'Rubbish bin emptied.\n'
end

# Lists what is saved on the drive and lets you open folders and delete items.
function browse_drive --argument-names remote done_label
    set -l rel ''
    set -l page 1
    set -l page_size 20
    set -l reload 1
    set -l other_bytes

    while true
        if test $reload -eq 1
            if not load_listing "$remote"
                printf 'Could not read the files on %s. Check the connection and try again.\n' "$remote:"
                return 1
            end
            load_about "$remote"
            set other_bytes
            if test -n "$about_used"
                set -l diff (math "$about_used - "(listed_bytes))
                if test "$diff" -gt 1048576
                    set other_bytes $diff
                end
            end
            set reload 0
        end

        set -l prefix ''
        if test -n "$rel"
            set prefix "$rel/"
        end
        set -l entries (drive_entries "$prefix")
        set -l total (count $entries)
        set -l pages (math "max(1, ceil($total / $page_size))")
        if test $page -gt $pages
            set page $pages
        end

        heading "Files on $remote:/$rel"
        if test -n "$about_used"; and test -n "$about_total"
            printf '%s used of %s, %s free.\n' (bytes_label "$about_used") (bytes_label "$about_total") (bytes_label "$about_free")
        end
        if test -z "$rel"; and test -n "$other_bytes"
            printf '%s of that is not in your files. It is usually the rubbish bin or older file versions.\n' (bytes_label "$other_bytes")
        end
        printf '\n'

        if test $total -eq 0
            printf '  This folder is empty.\n'
        else
            set -l first (math "($page - 1) * $page_size + 1")
            set -l last (math "min($page * $page_size, $total)")
            printf '  %5s  %9s  %-10s  %s\n' '#' Size Modified Name
            for i in (seq $first $last)
                set -l f (string split -m 4 \t -- "$entries[$i]")
                set -l name $f[5]
                if test "$f[1]" = d
                    set -l files "$f[3] files"
                    if test "$f[3]" = 1
                        set files "1 file"
                    end
                    set name "$name/  ($files)"
                end
                printf '  %5s  %9s  %-10s  %s\n' "$i." (bytes_label "$f[2]") "$f[4]" "$name"
            end
            if test $pages -gt 1
                printf '\n  Page %d of %d, %d items in this folder.\n' $page $pages $total
            end
        end

        printf '\nType a folder number to open it, or:\n'
        set -l row '  %-9s %-23s %-3s %s\n'
        printf $row 'd 2 4-6' 'delete items' u 'up one folder'
        if test $pages -gt 1
            printf $row 'n / p' 'next / previous page' r 'reload the list'
        else
            printf '  %-9s %s\n' r 'reload the list'
        end
        printf $row e 'empty the rubbish bin' q quit
        printf '  %-9s %s\n' Enter "$done_label"

        read -P "Choice: " answer
        or fail "No input received."
        set answer (string lower -- (string trim -- "$answer"))

        switch $answer
            case ''
                return 0
            case q quit
                cancel "Closed. Nothing was uploaded."
            case u up ..
                if test -z "$rel"
                    printf 'Already at the top of the drive.\n'
                else
                    set rel (string replace -r '/?[^/]*$' '' -- "$rel")
                    set page 1
                end
            case n next
                if test $page -lt $pages
                    set page (math $page + 1)
                else
                    printf 'This is the last page.\n'
                end
            case p prev previous
                if test $page -gt 1
                    set page (math $page - 1)
                else
                    printf 'This is the first page.\n'
                end
            case r reload refresh
                set reload 1
            case e
                if empty_rubbish_bin "$remote"
                    set reload 1
                end
            case 'd*'
                set -l sel (string replace -r '^d(el(ete)?)?\s*' '' -- "$answer")
                if test -z "$sel"
                    read -P "Delete which items? Numbers like 3 or 2-5 (Enter to cancel): " sel
                    or fail "No input received."
                    set sel (string trim -- "$sel")
                    if test -z "$sel"
                        continue
                    end
                end
                set -l picked (parse_selection $total "$sel")
                if test $status -ne 0
                    printf 'Use numbers from the list, like d 3 or d 2-5.\n'
                    continue
                end
                if delete_items "$remote" "$prefix" $entries[$picked]
                    set reload 1
                end
            case '*'
                if string match -q -r '^[0-9]+$' -- "$answer"; and test "$answer" -ge 1; and test "$answer" -le $total
                    set -l f (string split -m 4 \t -- "$entries[$answer]")
                    if test "$f[1]" = d
                        set rel "$prefix$f[5]"
                        set page 1
                    else
                        printf '%s is a file. Type d %s to delete it.\n' "$f[5]" "$answer"
                    end
                else
                    printf 'Type a number from the list or one of the letters above.\n'
                end
        end
    end
end

# Opens the drive browser until the upload fits or you stop.
function offer_cleanup --argument-names bytes
    while exceeds_free "$bytes"
        if not ask_yes_no "Open the drive to free up space? (y/n) [y]:" y
            return 1
        end
        browse_drive "$REMOTE" "go back to the upload"
        if test -n "$about_free"
            set -g free_bytes $about_free
        end
        if exceeds_free "$bytes"
            printf 'Still not enough space: the upload needs %s and %s is free.\n' (bytes_label "$bytes") (bytes_label "$free_bytes")
        else
            printf 'There is enough space now: %s free.\n' (bytes_label "$free_bytes")
        end
    end
    return 0
end

function choose_remote
    while true
        set -l remotes (find_mega_remotes)
        heading "MEGA account"
        if test (count $remotes) -eq 0
            printf 'No MEGA accounts are set up yet.\n'
        end
        for index in (seq (count $remotes))
            set -l label $remotes[$index]
            if is_logged_out "$remotes[$index]"
                set label "$label (logged out)"
            end
            printf '  %d. %s\n' $index "$label"
        end
        printf '  a. Add a MEGA account\n'
        if test (count $remotes) -gt 0
            printf "  v. View or clean up an account's files\n"
            printf '  l. Log out of an account\n'
        end

        set -l default 1
        if test (count $remotes) -eq 0
            set default a
        end
        read -P "Choose account [$default]: " answer
        or fail "No input received."
        set answer (string lower -- (string trim -- "$answer"))
        if test -z "$answer"
            set answer $default
        end

        switch $answer
            case a add
                if add_account
                    return
                end
            case v view
                if test (count $remotes) -eq 0
                    printf 'No MEGA accounts to view.\n'
                    continue
                end
                set -l index (read_index (count $remotes) "View which account? Number, or Enter to go back: ")
                if test -z "$index"
                    continue
                end
                set -l target $remotes[$index]
                if is_logged_out "$target"; and not log_in "$target"
                    continue
                end
                browse_drive "$target" "go back to the account list"
            case l logout
                if test (count $remotes) -eq 0
                    printf 'No MEGA accounts to log out of.\n'
                    continue
                end
                set -l index (read_index (count $remotes) "Log out of which account? Number, or Enter to go back: ")
                if test -z "$index"
                    continue
                end
                set -l target $remotes[$index]
                if ask_yes_no "Log out of $target? Its saved password is removed from rclone.conf, and a backup is kept. (y/n) [n]:" n
                    log_out "$target"
                end
            case '*'
                if string match -q -r '^[0-9]+$' -- "$answer"; and test "$answer" -ge 1; and test "$answer" -le (count $remotes)
                    set -l chosen $remotes[$answer]
                    if is_logged_out "$chosen"
                        if not log_in "$chosen"
                            continue
                        end
                    end
                    set -g REMOTE $chosen
                    return
                end
                printf 'Choose a number, a to add, v to view files, or l to log out.\n'
        end
    end
end

function normalize_rel --argument-names input
    set -l rel (string trim -- "$input")
    if test -z "$rel"
        return
    end
    set -l prefix "$REMOTE:"
    if string match -q -- "$prefix*" "$rel"
        set rel (string sub -s (math (string length -- "$prefix") + 1) -- "$rel")
    end
    set rel (string replace -r '^/+' '' -- "$rel")
    set rel (string replace -r '/+$' '' -- "$rel")
    set rel (string replace -r -a '/+' '/' -- "$rel")
    if string match -q -r '(^|/)\.\.?(/|$)' -- "$rel"
        printf '\n'
        return 1
    end
    printf '%s' "$rel"
end

function join_remote --argument-names rel name
    set -l parts
    if test -n "$rel"
        set -a parts "$rel"
    end
    if test -n "$name"
        set -a parts "$name"
    end
    if test (count $parts) -eq 0
        printf '%s:' "$REMOTE"
    else
        printf '%s:%s' "$REMOTE" (string join '/' -- $parts)
    end
end

function remote_dir_exists --argument-names rel
    if test -z "$rel"
        return 0
    end
    rclone lsf "$REMOTE:$rel" --max-depth 1 >/dev/null 2>&1
end

function remote_has_file --argument-names rel name
    set -l dir "$REMOTE:"
    if test -n "$rel"
        set dir "$REMOTE:$rel"
    end
    set -l files (rclone lsf "$dir" --files-only --max-depth 1 2>/dev/null)
    contains -- "$name" $files
end

function fetch_link --argument-names remote_path attempts
    if test -z "$attempts"
        set attempts 3
    end
    for attempt in (seq $attempts)
        set -l output (rclone link "$remote_path" 2>&1)
        set -l code $status
        if test $code -eq 0
            set -l candidate (printf '%s\n' $output | tail -n 1 | string trim)
            if string match -q 'https://*' -- "$candidate"
                printf '%s' "$candidate"
                return 0
            end
        end
        if test $attempt -lt $attempts
            sleep 2
        end
    end
    return 1
end

function show_single_link --argument-names link label
    heading "Share link"
    set -l copied 0
    if copy_clipboard "$link"
        set copied 1
    end

    tint --bold
    printf '\nLink:\n'
    tint normal
    printf '  %s\n' "$link"
    printf '\n%s on MEGA: %s\n' "$label" "$TARGET"
    printf 'Anyone with the link can download it.\n'
    if test $copied -eq 1
        printf 'Link copied to the clipboard.\n'
    else
        printf 'Could not copy the link automatically. Select it above.\n'
    end

    if ask_yes_no "Open the link in your browser? (y/n) [n]:" n
        if open_url "$link"
            printf 'Opened in your browser.\n'
        else
            printf 'Could not open a browser. Use the link above.\n'
        end
    end
    finish 0
end

function copy_clipboard
    set -l text (string join \n -- $argv)
    if set -q WAYLAND_DISPLAY; and type -q wl-copy
        printf '%s' "$text" | wl-copy 2>/dev/null
        and return 0
    end
    if set -q DISPLAY; and type -q xclip
        printf '%s' "$text" | xclip -selection clipboard 2>/dev/null
        and return 0
    end
    if test -t 0; and type -q fish_clipboard_copy
        printf '%s' "$text" | fish_clipboard_copy 2>/dev/null
        and return 0
    end
    return 1
end

function open_url --argument-names url
    if type -q xdg-open
        xdg-open "$url" >/dev/null 2>&1
        and return 0
    end
    return 1
end

function choose_source
    if test (count $argv) -ge 1
        set -g SOURCE $argv[1]
        if test "$SOURCE" = "~"
            set -g SOURCE $HOME
        else if string match -q '~/*' -- "$SOURCE"
            set -g SOURCE "$HOME/"(string sub -s 3 -- "$SOURCE")
        end
        if not test -e "$SOURCE"
            fail "That path does not exist. Pass a file or folder to upload."
        end
        set -g SOURCE (realpath -- "$SOURCE" 2>/dev/null)
        if test -d "$SOURCE"
            set -g SOURCE_KIND folder
        else if test -f "$SOURCE"
            set -g SOURCE_KIND file
        else
            fail "That path is not a regular file or folder."
        end
        return
    end

    heading "What to upload"
    while true
        read -P "File or folder? [f/d] [f]: " answer
        or fail "No input received."
        set answer (string lower -- (string trim -- "$answer"))
        if test -z "$answer"
            set answer f
        end
        switch $answer
            case f file
                set -g SOURCE_KIND file
                break
            case d folder
                set -g SOURCE_KIND folder
                break
            case '*'
                printf 'Answer f or d.\n'
        end
    end

    set -l use_picker 0
    if type -q kdialog
        if set -q DISPLAY; or set -q WAYLAND_DISPLAY
            set use_picker 1
        end
    end

    if test $use_picker -eq 1
        if test "$SOURCE_KIND" = file
            set -g SOURCE (kdialog --title "Choose a file to upload" --getopenfilename "$HOME" 2>/dev/null)
        else
            set -g SOURCE (kdialog --title "Choose a folder to upload" --getexistingdirectory "$HOME" 2>/dev/null)
        end
        if test $status -ne 0; or test -z "$SOURCE"
            cancel "No source selected. Nothing was uploaded."
        end
    else
        read -P "Path (you can drag it here): " typed
        or fail "No input received."
        set typed (string trim -- "$typed")
        set typed (string unescape -- "$typed" 2>/dev/null)
        if test "$typed" = "~"
            set typed $HOME
        else if string match -q '~/*' -- "$typed"
            set typed "$HOME/"(string sub -s 3 -- "$typed")
        end
        set -g SOURCE $typed
    end

    if test -z "$SOURCE"; or not test -e "$SOURCE"
        fail "That path does not exist."
    end
    set -g SOURCE (realpath -- "$SOURCE" 2>/dev/null)
    if test "$SOURCE_KIND" = file; and not test -f "$SOURCE"
        fail "That path is not a regular file."
    end
    if test "$SOURCE_KIND" = folder; and not test -d "$SOURCE"
        fail "That path is not a folder."
    end
end

if test -t 1
    printf '\e]0;MEGA Upload Wizard\a'
end
tint --bold
printf 'MEGA Upload Wizard\n'
tint normal
printf 'Uploads one file or folder to MEGA with rclone, then gives you a share link.\n'
printf 'Nothing is uploaded until you confirm the summary.\n'

if not type -q rclone
    fail "Required command not found: rclone"
end

choose_remote
printf 'Remote: %s:\n' "$REMOTE"

if not load_about "$REMOTE"
    fail "Could not connect to $REMOTE:. Run 'rclone config reconnect $REMOTE:' and try again."
end
set -g free_bytes $about_free
if test -n "$free_bytes"
    printf 'Connected. %s free on MEGA.\n' (bytes_label "$free_bytes")
end

if ask_yes_no "See what is saved on $REMOTE: or delete things before uploading? (y/n) [n]:" n
    browse_drive "$REMOTE" "continue to the upload"
    if test -n "$about_free"
        set -g free_bytes $about_free
        printf '%s free on MEGA.\n' (bytes_label "$free_bytes")
    end
end

choose_source $argv

if test "$SOURCE_KIND" = folder
    set -l file_count (find "$SOURCE" -type f 2>/dev/null | wc -l | string trim)
    if test "$file_count" -eq 0
        fail "That folder contains no files."
    end
    set -g FILE_COUNT $file_count
end

set -g SOURCE_BYTES (path_bytes "$SOURCE")

if test "$SOURCE_KIND" = folder
    heading "Folder handling"
    printf 'rclone cannot create a working MEGA folder link, so option 3 uses MEGAcmd for it.\n'
    printf 'How should the folder be uploaded?\n'
    printf '  1. Zip the folder (one link, default)\n'
    printf '  2. Upload the folder, one link per file\n'
    if type -q mega-export
        printf '  3. Upload the folder, one link for the whole folder\n'
    else
        printf '  3. Upload the folder only, then create the link in MEGA web (MEGAcmd is not installed)\n'
    end
    while true
        read -P "Choice [1]: " answer
        or fail "No input received."
        set answer (string lower -- (string trim -- "$answer"))
        if test -z "$answer"
            set answer 1
        end
        switch $answer
            case 1 zip
                if not type -q zip
                    fail "zip is not installed. Choose another option or install zip."
                end
                set -g FOLDER_MODE zip
                break
            case 2 raw per-file
                set -g FOLDER_MODE raw
                break
            case 3 web
                set -g FOLDER_MODE web
                break
            case '*'
                printf 'Answer 1, 2, or 3.\n'
        end
    end
end

heading Destination
set -l top_dirs (rclone lsf "$REMOTE:" --dirs-only 2>/dev/null | string replace -r '/$' '')
set -l dir_count (count $top_dirs)
if test $dir_count -gt 0
    set -l limit 8
    if test $dir_count -lt $limit
        set limit $dir_count
    end
    printf 'Existing folders: %s' (string join ', ' -- $top_dirs[1..$limit])
    if test $dir_count -gt $limit
        printf ', and %d more' (math $dir_count - $limit)
    end
    printf '\n'
end
printf 'Type a folder name or path, or leave blank for the MEGA root.\n'

while true
    read -P "Destination folder (blank for MEGA root): " answer
    or fail "No input received."
    set answer (string trim -- "$answer")
    set -g DEST_REL (normalize_rel "$answer")
    if test $status -ne 0
        printf 'Use a path inside the MEGA remote.\n'
        continue
    end
    set -g DEST_CREATE 0
    if not remote_dir_exists "$DEST_REL"
        printf 'Folder does not exist: %s\n' (join_remote "$DEST_REL" "")
        if ask_yes_no "Create it? (y/n) [y]:" y
            set -g DEST_CREATE 1
            break
        end
        continue
    end
    break
end

heading "Name on MEGA"
set -l default_name (basename -- "$SOURCE")
if test "$SOURCE_KIND" = folder; and test "$FOLDER_MODE" = zip
    set default_name "$default_name.zip"
end

while true
    if test "$SOURCE_KIND" = folder; and test "$FOLDER_MODE" != zip
        read -P "Folder name [$default_name]: " answer
    else
        read -P "File name [$default_name]: " answer
    end
    or fail "No input received."
    set answer (string trim -- "$answer")
    if test -z "$answer"
        set answer $default_name
    end
    if test -z "$answer"; or test "$answer" = .; or test "$answer" = ..; or string match -q '*/*' -- "$answer"
        printf 'Use a name without slashes.\n'
        continue
    end
    set -g UPLOAD_NAME $answer
    set -g OVERWRITE 0
    set -g TARGET (join_remote "$DEST_REL" "$UPLOAD_NAME")

    if test "$DEST_CREATE" = 0
        if test "$SOURCE_KIND" = folder; and test "$FOLDER_MODE" != zip
            set -l target_rel (string join '/' -- $DEST_REL $UPLOAD_NAME)
            if remote_dir_exists "$target_rel"
                printf 'That folder already exists on MEGA.\n'
                if not ask_yes_no "Merge into it and overwrite changed files? (y/n) [n]:" n
                    continue
                end
                set -g OVERWRITE 1
            end
        else
            if remote_has_file "$DEST_REL" "$UPLOAD_NAME"
                printf 'That file already exists on MEGA.\n'
                if not ask_yes_no "Overwrite it? (y/n) [n]:" n
                    continue
                end
                set -g OVERWRITE 1
            end
        end
    end
    break
end

heading Summary
printf '  %-12s %s\n' Source "$SOURCE"
printf '  %-12s %s\n' "Source size" (bytes_label "$SOURCE_BYTES")
if test "$SOURCE_KIND" = folder
    printf '  %-12s %s files\n' Contents "$FILE_COUNT"
    switch $FOLDER_MODE
        case zip
            printf '  %-12s %s\n' Packaging "one zip archive"
        case raw
            printf '  %-12s %s\n' Packaging "folder, one link per file"
        case web
            printf '  %-12s %s\n' Packaging "folder, one link for the whole folder"
    end
end
printf '  %-12s %s\n' Destination "$TARGET"
if test "$SOURCE_KIND" = folder; and test "$FOLDER_MODE" = raw
    printf '  %-12s %s\n' Visibility "public link per file (anyone with a link can download)"
else if test "$SOURCE_KIND" = folder; and test "$FOLDER_MODE" = web
    printf '  %-12s %s\n' Visibility "public folder link (anyone with the link can download)"
else
    printf '  %-12s %s\n' Visibility "public link (anyone with the link can download)"
end
if test "$DEST_CREATE" = 1
    printf '  %-12s %s\n' Folder "will be created"
end
if test "$OVERWRITE" = 1
    if test "$SOURCE_KIND" = folder; and test "$FOLDER_MODE" != zip
        printf '  %-12s %s\n' Existing "folder will be merged"
    else
        printf '  %-12s %s\n' Existing "file will be overwritten"
    end
end
if exceeds_free "$SOURCE_BYTES"
    tint --bold yellow
    if test "$SOURCE_KIND" = folder; and test "$FOLDER_MODE" = zip
        printf '\nNote: this folder is %s but MEGA has only %s free.\n' (bytes_label "$SOURCE_BYTES") (bytes_label "$free_bytes")
        printf 'The zip may be smaller, so the wizard will check the archive size before uploading.\n'
    else
        printf '\nNote: this upload is %s but MEGA has only %s free.\n' (bytes_label "$SOURCE_BYTES") (bytes_label "$free_bytes")
    end
    tint normal
    if test "$SOURCE_KIND" != folder; or test "$FOLDER_MODE" != zip
        offer_cleanup "$SOURCE_BYTES"
    end
end

if not ask_yes_no "Upload? (y/n) [y]:" y
    cancel "Cancelled. Nothing was uploaded."
end

# Log in before uploading so any question comes up while you are still here.
set -g AUTO_LINK 0
set -g MEGA_PATH "/"(string join '/' -- $DEST_REL $UPLOAD_NAME)
if test "$SOURCE_KIND" = folder; and test "$FOLDER_MODE" = web; and type -q mega-export
    if string match -q -r '[*?]' -- "$DEST_REL$UPLOAD_NAME"
        printf 'MEGAcmd reads * and ? as wildcards, so create this link in MEGA web.\n'
    else if use_megacmd_account "$REMOTE"
        set -g AUTO_LINK 1
    else
        printf 'MEGAcmd is not logged in to this account. After the upload, create the link in MEGA web.\n'
    end
end

heading Uploading
set -g UPLOAD_LOCAL "$SOURCE"
set -g UPLOAD_BYTES "$SOURCE_BYTES"

if test "$SOURCE_KIND" = folder; and test "$FOLDER_MODE" = zip
    heading "Packing folder"
    printf 'Creating the zip archive. This can take a while for large folders.\n'
    set -l cache_dir "$HOME/.cache/mega-upload-wizard"
    mkdir -p -- "$cache_dir"
    or fail "Could not create the cache folder: $cache_dir"

    set -l temp_root $cache_dir
    set -l rel_to_temp (realpath --relative-to="$SOURCE" "$temp_root" 2>/dev/null)
    if test -n "$rel_to_temp"; and not string match -q '../*' -- "$rel_to_temp"; and test "$rel_to_temp" != ..
        set temp_root /var/tmp
    end

    set -g TEMP_DIR (mktemp -d "$temp_root/mega-upload-XXXXXX")
    or fail "Could not create a temporary folder."
    set -a cleanup_paths "$TEMP_DIR"
    set -g ZIP_PATH "$TEMP_DIR/$UPLOAD_NAME"

    pushd (dirname -- "$SOURCE") >/dev/null
    or fail "Could not enter the folder above $SOURCE"
    zip -r -1 -q "$ZIP_PATH" (basename -- "$SOURCE")
    set -l zip_status $status
    popd >/dev/null
    if test $zip_status -ne 0
        fail "Could not create the zip archive (zip exit $zip_status)."
    end

    set -g UPLOAD_LOCAL "$ZIP_PATH"
    set -g UPLOAD_BYTES (stat -c %s -- "$ZIP_PATH")
    printf 'Archive size: %s\n' (bytes_label "$UPLOAD_BYTES")
    if exceeds_free "$UPLOAD_BYTES"
        printf 'The zip is %s but MEGA has only %s free.\n' (bytes_label "$UPLOAD_BYTES") (bytes_label "$free_bytes")
        if not offer_cleanup "$UPLOAD_BYTES"
            set -l zip_label (bytes_label "$UPLOAD_BYTES")
            set -l free_label (bytes_label "$free_bytes")
            fail "The zip is $zip_label but MEGA has only $free_label free. Free up space and try again."
        end
    end
end

if test "$AUTO_LINK" = 1; and test "$OVERWRITE" = 1
    # Files rclone adds to an already shared folder get no sharing key, so MEGAcmd merges.
    set -l entries (find "$SOURCE" -mindepth 1 -maxdepth 1 -print0 | string split0)
    mega-put -c $entries "$MEGA_PATH/"
else if test "$SOURCE_KIND" = folder; and test "$FOLDER_MODE" != zip
    rclone copy "$SOURCE" "$TARGET" --create-empty-src-dirs --progress --stats 2s --retries 3 --low-level-retries 10
else
    rclone copyto "$UPLOAD_LOCAL" "$TARGET" --progress --stats 2s --retries 3 --low-level-retries 10
end
or fail "Upload did not finish. Check the output above. No share link was created."

rclone lsf "$TARGET" --max-depth 1 >/dev/null 2>&1
or fail "Upload finished but the item was not found at $TARGET. No share link was created."

if test "$SOURCE_KIND" = folder; and test "$FOLDER_MODE" = zip
    rm -rf -- "$TEMP_DIR"
end

if test "$SOURCE_KIND" = folder; and test "$FOLDER_MODE" = web
    heading "Folder uploaded"
    printf 'The folder is at: %s\n' "$TARGET"

    if test "$AUTO_LINK" = 1
        printf 'Creating the folder link.\n'
        if megacmd_folder_link "$MEGA_PATH"
            show_single_link "$FOLDER_LINK[1]" Folder
        end
        printf '\nCould not create the folder link automatically. The upload itself finished.\n'
    end

    set -l parent "$REMOTE:"
    if test -n "$DEST_REL"
        set parent "$REMOTE:$DEST_REL"
    end
    set -l folder_id
    for line in (rclone lsf "$parent" --dirs-only --max-depth 1 --format "ip" --separator \t 2>/dev/null)
        set -l fields (string split \t -- "$line")
        if test (count $fields) -ge 2; and test "$fields[2]" = "$UPLOAD_NAME/"
            set folder_id $fields[1]
            break
        end
    end

    printf 'Open MEGA, use the Share or Link action on the folder, then copy the folder link.\n'
    if test -n "$folder_id"
        set -l folder_url "https://mega.nz/fm/$folder_id"
        if ask_yes_no "Open the uploaded folder in MEGA web? (y/n) [y]:" y
            if open_url "$folder_url"
                printf 'Opened the folder in your browser.\n'
            else
                printf 'Could not open a browser. Open this after logging in: %s\n' "$folder_url"
            end
        end
    else
        if ask_yes_no "Open MEGA in your browser? (y/n) [y]:" y
            if open_url "https://mega.nz/"
                printf 'Opened MEGA in your browser.\n'
            else
                printf 'Could not open a browser. Go to https://mega.nz/ manually.\n'
            end
        end
    end
    finish 0
end

if test "$SOURCE_KIND" = folder; and test "$FOLDER_MODE" = raw
    heading "Share links"
    printf 'Creating one link per file.\n'
    set -l files (rclone lsf "$TARGET" --files-only --recursive 2>/dev/null)
    if test (count $files) -eq 0
        fail "Upload finished but no files were found at $TARGET."
    end

    set -l link_dir "$HOME/.local/share/mega-upload-wizard/links"
    mkdir -p -- "$link_dir"
    or fail "Could not create the link folder: $link_dir"
    set -l stamp (date +%Y%m%d-%H%M%S)
    set -l safe_name (string replace -r '[^A-Za-z0-9._-]' '-' -- "$UPLOAD_NAME")
    set -l link_file "$link_dir/$stamp-$safe_name.txt"
    printf 'MEGA folder: %s\n' "$TARGET" >"$link_file"
    printf 'Created: %s\n\n' (date '+%Y-%m-%d %H:%M:%S') >>"$link_file"

    set -l links
    set -l failures 0
    set -l total (count $files)
    set -l index 0
    for file in $files
        set index (math $index + 1)
        printf '  [%d/%d] %s\n' $index $total $file
        set -l link (fetch_link "$TARGET/$file")
        if test -n "$link"
            set -a links "$link"
            printf '%s\t%s\n' "$file" "$link" >>"$link_file"
            printf '      %s\n' "$link"
        else
            set failures (math $failures + 1)
            printf '      link failed\n'
            printf '%s\tFAILED\n' "$file" >>"$link_file"
        end
    end

    printf '\nLinks saved to: %s\n' "$link_file"
    set -l copied 0
    if test (count $links) -gt 0; and copy_clipboard $links
        set copied 1
    end

    if test $failures -gt 0
        tint --bold yellow
        printf '\n%d of %d links could not be created. The upload itself finished.\n' $failures $total
        tint normal
        finish 1
    end

    if test $copied -eq 1
        printf 'All links copied to the clipboard.\n'
    else
        printf 'Could not copy the links automatically. They are listed above and saved to the file.\n'
    end

    if ask_yes_no "Open the first file link in a browser? (y/n) [n]:" n
        set -l first_link $links[1]
        if open_url "$first_link"
            printf 'Opened the first link in your browser.\n'
        else
            printf 'Could not open a browser. Use a link above.\n'
        end
    end

    finish 0
end

set -l link (fetch_link "$TARGET")
if test -z "$link"
    fail "Upload finished, but MEGA did not return a share link. The file is at $TARGET."
end
show_single_link "$link" File
