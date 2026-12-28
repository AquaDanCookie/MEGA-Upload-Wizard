#!/usr/bin/env bash
# Installs MEGA Upload Wizard for the current user. No root needed.
#   ./install.sh             install or update
#   ./install.sh --uninstall remove it again
set -euo pipefail

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
data=${XDG_DATA_HOME:-$HOME/.local/share}
bin=$HOME/.local/bin/mega-upload-wizard.fish
desktop=$data/applications/mega-upload-wizard.desktop
icons=$data/icons/hicolor
sizes=(32 48 64 128 256 512)

refresh() {
    gtk-update-icon-cache -f -t "$icons" >/dev/null 2>&1 || true
    update-desktop-database "$data/applications" >/dev/null 2>&1 || true
    kbuildsycoca6 >/dev/null 2>&1 || true
}

if [[ ${1:-} == --uninstall ]]; then
    rm -f -- "$bin" "$desktop" "$icons/scalable/apps/mega-upload-wizard.svg"
    for s in "${sizes[@]}"; do rm -f -- "$icons/${s}x$s/apps/mega-upload-wizard.png"; done
    refresh
    echo "MEGA Upload Wizard was removed."
    exit 0
fi

install -Dm755 "$here/mega-upload-wizard.fish" "$bin"
install -Dm644 "$here/assets/mega-upload-wizard.svg" "$icons/scalable/apps/mega-upload-wizard.svg"
for s in "${sizes[@]}"; do
    install -Dm644 "$here/assets/mega-upload-wizard-$s.png" "$icons/${s}x$s/apps/mega-upload-wizard.png"
done

mkdir -p "$data/applications"
template=$(<"$here/mega-upload-wizard.desktop.in")
printf '%s\n' "${template//@BIN@/"$bin"}" > "$desktop"
refresh
echo "Installed $bin and added MEGA Upload Wizard to the app menu."
command -v konsole >/dev/null || echo "The menu entry opens in Konsole, which is not installed. You can still run $bin in any terminal."
