#!/usr/bin/env bash
# Publish the public site files to the GitHub Pages repository.
#
#   site/publish.sh <path to a clone of the site repo> [domain]
#
# Copies only the files a visitor needs (no scripts, no build tools), writes the
# CNAME for the custom domain when one is given, commits and pushes. It refuses
# to publish a config.js that points at a local test node.
set -euo pipefail

DEST="${1:?usage: site/publish.sh <site repo clone> [domain]}"
DOMAIN="${2:-}"
SRC="$(cd "$(dirname "$0")" && pwd)"
FILES=(index.html season2.html season2.js arena.html stake.html airdrop.html binance-ai-agent-id.html binance-ai-agent-id-zh.html prompts.html prompts-zh.html mint-bonus.html mint-bonus-zh.html sitemap.xml robots.txt googlec79ada4855b04849.html 001f830c8a010e6ff050016341fb7981.txt styles.css common.js motion.js app.js arena.js stake.js airdrop.js campaign.js config.js llms.txt agent.json
       favicon.ico favicon.svg apple-touch-icon.png icon-192.png icon-512.png maskable-512.png site.webmanifest og.png)

[ -d "$DEST/.git" ] || { echo "not a git checkout: $DEST" >&2; exit 1; }
if ! grep -q '"chainId": 56,' "$SRC/config.js" || grep -Eq '127\.0\.0\.1|localhost' "$SRC/config.js"; then
  echo "refusing: site/config.js is not a BNB Smart Chain mainnet config (regenerate it with configure.py)" >&2
  exit 1
fi
if [ -n "$(git -C "$DEST" status --porcelain)" ]; then
  echo "refusing: $DEST has uncommitted changes" >&2
  exit 1
fi

# Start from an empty tree so files removed from the site disappear from the live copy too.
git -C "$DEST" rm -rq --ignore-unmatch . >/dev/null
for f in "${FILES[@]}"; do cp "$SRC/$f" "$DEST/$f"; done
if [ -d "$SRC/drops" ]; then mkdir -p "$DEST/drops" && cp "$SRC"/drops/drop-*.json "$DEST/drops/" 2>/dev/null || true; fi
if [ -d "$SRC/reports" ]; then mkdir -p "$DEST/reports" && cp "$SRC"/reports/round-*.json "$DEST/reports/" 2>/dev/null || true; fi
touch "$DEST/.nojekyll"   # serve files as they are, without GitHub's Jekyll step
[ -n "$DOMAIN" ] && printf '%s\n' "$DOMAIN" > "$DEST/CNAME"

git -C "$DEST" add -A
if git -C "$DEST" diff --cached --quiet; then
  echo "nothing changed; live site is already up to date"
  exit 0
fi
git -C "$DEST" diff --cached --stat
MSG="Publish site from agent-arena $(git -C "$SRC/.." rev-parse --short HEAD)"
[ -n "${PUBLISH_TRAILER:-}" ] && MSG="$MSG"$'\n\n'"$PUBLISH_TRAILER"
git -C "$DEST" commit -q -m "$MSG"
git -C "$DEST" push -q origin HEAD
echo "pushed; GitHub Pages usually updates within a minute or two"
