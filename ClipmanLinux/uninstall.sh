#!/bin/sh
set -eu

data="${XDG_DATA_HOME:-$HOME/.local/share}"
config="${XDG_CONFIG_HOME:-$HOME/.config}"
rm -rf "$data/clipvault-linux"
rm -f "$HOME/.local/bin/paxclip-linux"
rm -f "$HOME/.local/bin/clipvault-linux"
rm -f "$config/autostart/app.paxclip.linux.desktop"
rm -f "$data/applications/app.paxclip.linux.desktop"
rm -f "$data/icons/hicolor/256x256/apps/app.paxclip.linux.png"
rm -f "$data/metainfo/app.paxclip.linux.metainfo.xml"
rm -f "$data/mime/packages/app.paxclip.linux.xml"
rm -f "$config/autostart/app.clipvault.linux.desktop"
rm -f "$data/applications/app.clipvault.linux.desktop"
rm -f "$data/icons/hicolor/256x256/apps/app.clipvault.linux.png"
rm -f "$data/metainfo/app.clipvault.linux.metainfo.xml"
rm -f "$data/mime/packages/app.clipvault.linux.xml"
command -v update-desktop-database >/dev/null 2>&1 && update-desktop-database "$data/applications" >/dev/null 2>&1 || true
command -v update-mime-database >/dev/null 2>&1 && update-mime-database "$data/mime" >/dev/null 2>&1 || true
command -v gtk-update-icon-cache >/dev/null 2>&1 && gtk-update-icon-cache -f -t "$data/icons/hicolor" >/dev/null 2>&1 || true
printf 'Paxclip was removed. Your private configuration and history data were kept in ~/.clipvault, ~/.local/share/paxclip, and ~/.config/clipvault-linux.\n'
