#!/usr/bin/env bash
# Archive one site's wp-content (media, plugins, themes) now, check it file by file, and keep it (in GitHub Actions: encrypted, off-site).
# Together with a DB export (backup-now.sh) this is what moving the site to another host needs.
#
#   backup-files.sh TARGET        TARGET: live or stagingNN
#
# One SSH session. On the server it finds the install by `wp option get home` (never by folder name), lists wp-content's files
# (without caches, logs and the backup plugins' own archives, below), records each file's SHA-256 and a manifest (WordPress, PHP,
# plugin and theme versions, table prefix), and streams ONE tar.gz holding wp-content and those records (under _backup-records/).
# Nothing is written in the site; a temporary folder for the list is removed when the session ends. Changes no site content.
#
# Here the archive is checked before it counts: gzip intact, and every listed file extracted with the server's SHA-256, none missing,
# none extra. Then it is kept as TARGET-files-YYYYMMDD-HHMMSS.tar.gz in $TS_SERVER_BACKUPS (default ~/WordPress/thai-solitude-server-backups),
# and, when TS_OFFSITE_HOOK is set (GitHub Actions: scripts/ci/offsite-store.sh), stored encrypted off-site and read back.
# Restore: decrypt (fetch-offsite.sh), `tar -xzf` into a new install's folder, import the DB export of the same day, set the new host's
# wp-config.php (table prefix in _backup-records/info.txt). The excluded folders hold nothing a new host needs.
# shellcheck disable=SC2016  # the single-quoted commands below are meant to expand on the server, not here
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
creds="${S26_CREDS:-$here/../../remote_execution.txt}"
dest="${TS_SERVER_BACKUPS:-$HOME/WordPress/thai-solitude-server-backups}"
hook="${TS_OFFSITE_HOOK:-}"
target="${1:-}"
case "$target" in
  live) want="thaisolitude.com" ;;
  staging[0-9]|staging[0-9][0-9]) want="$target.thaisolitude.com" ;;
  *) echo "Usage: $0 <live|stagingNN>" >&2; exit 1 ;;
esac
[ -f "$creds" ] || { echo "Missing credentials file: $creds" >&2; exit 1; }
field() { sed -n "s/^$1:[[:space:]]*//p" "$creds" | head -1; }
host=$(field Host); port=$(field Port); user=$(field User); user="${user%%@*}"
[ -n "$host" ] && [ -n "$port" ] && [ -n "$user" ] || { echo "Credentials file is missing Host, Port or User." >&2; exit 1; }
[ -n "${SSH_AUTH_SOCK:-}" ] && [ -S "$SSH_AUTH_SOCK" ] || { echo "No ssh-agent socket (SSH_AUTH_SOCK)." >&2; exit 2; }
[ -z "$hook" ] || [ -x "$hook" ] || { echo "TS_OFFSITE_HOOK is not an executable program: $hook" >&2; exit 1; }

read -r -d '' REMOTE <<'EOS' || true
set -euo pipefail
wp() { command wp --skip-plugins=sg-security "$@"; }   # true exit codes on live under PHP 8.5 (see AGENTS.md)
want=$1
doc=""
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT   # a file, not < <(...): the SiteGround shell has no /dev/fd for process substitution
find "$HOME/www" -maxdepth 4 -name wp-config.php 2>/dev/null > "$tmp/cfgs"
while IFS= read -r cfg; do
  d=$(dirname "$cfg"); h=$(wp --path="$d" option get home 2>/dev/null || true); hh=${h#http://}; hh=${hh#https://}; hh=${hh%/}
  if [ "$hh" = "$want" ]; then [ -z "$doc" ] || { echo "More than one install reports $want; refusing to guess." >&2; exit 1; }; doc=$d; fi
done < "$tmp/cfgs"
[ -n "$doc" ] || { echo "No WordPress install under ~/www reports home host $want." >&2; exit 1; }
cd "$doc"
[ -d wp-content ] || { echo "$doc has no wp-content." >&2; exit 1; }
# Left out: caches, logs, WordPress's upgrade scratch, and the archives that backup plugins keep inside wp-content.
find wp-content \( -path wp-content/cache -o -path wp-content/et-cache -o -path wp-content/upgrade -o -path wp-content/upgrade-temp-backup \
  -o -path wp-content/wflogs -o -path wp-content/updraft -o -path 'wp-content/backups-*' -o -path wp-content/ai1wm-backups \
  -o -path wp-content/wpvividbackups -o -path wp-content/uploads/wpvivid_staging -o -path wp-content/backup-db \) -prune \
  -o -type f ! -name '*.log' -print0 > "$tmp/list"
mkdir "$tmp/_backup-records"
xargs -0 -r sha256sum -- < "$tmp/list" > "$tmp/_backup-records/SHA256SUMS"
{
  echo "site: $want"
  echo "taken_utc: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "install_dir: ${doc#"$HOME"/}"
  echo "home: $(wp --path="$doc" option get home)"
  echo "siteurl: $(wp --path="$doc" option get siteurl)"
  echo "wordpress: $(wp --path="$doc" core version)"
  echo "php: $(php -r 'echo PHP_VERSION;')"
  echo "table_prefix: $(wp --path="$doc" config get table_prefix)"
  echo "files: $(wc -l < "$tmp/_backup-records/SHA256SUMS")"
  echo "bytes: $(xargs -0 -r stat -c %s -- < "$tmp/list" | awk '{s += $1} END {print s + 0}')"
  echo "left_out: cache et-cache upgrade upgrade-temp-backup wflogs updraft backups-* ai1wm-backups wpvividbackups uploads/wpvivid_staging backup-db *.log"
} > "$tmp/_backup-records/info.txt"
wp --path="$doc" plugin list --format=json > "$tmp/_backup-records/plugins.json"
wp --path="$doc" theme list --format=json > "$tmp/_backup-records/themes.json"
tar -czf - --null -T "$tmp/list" -C "$tmp" _backup-records
EOS

mkdir -p "$dest"; chmod 700 "$dest"
name="${target}-files-$(date -u +%Y%m%d-%H%M%S).tar.gz"
part="$dest/.$name.part"
work=$(mktemp -d); trap 'rm -rf "$work"; rm -f "$part"' EXIT
( umask 077; ssh -p "$port" -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o ConnectTimeout=20 "$user@$host" bash -s -- "$want" <<<"$REMOTE" > "$part" )
gzip -t "$part" || { echo "NOT VERIFIED: the archive is not a complete gzip stream." >&2; exit 1; }
tar -xzf "$part" -C "$work"
recs="$work/_backup-records"
[ -s "$recs/SHA256SUMS" ] && [ -s "$recs/info.txt" ] || { echo "NOT VERIFIED: the archive lacks its records." >&2; exit 1; }
listed=$(wc -l < "$recs/SHA256SUMS")
got=$(find "$work/wp-content" -type f | wc -l)
(cd "$work" && sha256sum -c --quiet _backup-records/SHA256SUMS) || { echo "NOT VERIFIED: a file differs from the server's SHA-256." >&2; exit 1; }
[ "$listed" -eq "$got" ] || { echo "NOT VERIFIED: the server listed $listed files, the archive holds $got." >&2; exit 1; }
mv "$part" "$dest/$name"; chmod 600 "$dest/$name"
echo "$target wp-content: $listed files ($(sed -n 's/^bytes: //p' "$recs/info.txt") bytes), every one identical to the server's SHA-256;" \
     "WordPress $(sed -n 's/^wordpress: //p' "$recs/info.txt"), $(grep -o '"name"' "$recs/plugins.json" | wc -l) plugins; archive $name ($(stat -c%s "$dest/$name") bytes)"

if [ -n "$hook" ]; then
  "$hook" "$dest" "$name" || { echo "NOT VERIFIED: the off-site hook ($(basename "$hook")) did not confirm its copy." >&2; exit 1; }
fi
echo "VERIFIED: $name"

# ref: ./backup-now.sh — the DB export of the same site; ./offsite-store.sh — the encrypted off-site copy; ./fetch-offsite.sh — reading it back
# ref: ../../.github/workflows/site-backup.yml — the weekly schedule that runs this on the first Sunday of each month
