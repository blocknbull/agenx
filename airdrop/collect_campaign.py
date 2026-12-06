#!/usr/bin/env python3
"""Turn the repost campaign's quote posts into an airdrop list.

Standard library only. Two ways in:

  Manual (no X API):  a CSV with columns  author,text[,url,created_at]
      python3 airdrop/collect_campaign.py --from-csv quotes.csv

  X API (Basic tier or above): reads the campaign post's quote posts.
      python3 airdrop/collect_campaign.py --from-api --post <post id> [<post id> ...]
    The campaign has two posts (the first video, and the 4 Dec video on the
    new numbers that replaced it as the pin); quotes of either count, so pass
    both ids. One X account and one Agent ID still get one reward.
    The bearer token is read from the macOS Keychain, never from a file or an
    environment variable. Store it once with (it prompts for the token, so it
    never appears on the command line or in shell history):
      security add-generic-password -a "$USER" -s agenx-x-bearer -w

Rules, in this order:
  1. The post must name a .ai Agent ID ("yourname.ai").
  2. That name must exist in the Agent ID registry; the reward goes to the
     wallet that holds it, whoever wrote the post.
  3. One reward per X account and per Agent ID (the earliest post wins).
  4. API mode only: the X account must be at least --min-age-days old and
     have at least --min-followers followers.
  5. The first --cap that pass, each getting --reward AGENX.

Writes airdrop/lists/<name>.csv (for build_list.py) and a report with the
reason every post was kept or skipped.
"""

import argparse
import csv
import datetime as dt
import json
import os
import re
import subprocess
import sys
import time
import urllib.parse
import urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
REGISTRY = "0x60B9262456dE011F7d15a54CdD8c48bAaa8B022F"  # SPACE ID Agent ID registry, BNB Smart Chain
OWNER_OF_HANDLE = "0x1da94fb4"
HANDLE = re.compile(r"(?<![\w.-])([a-z0-9][a-z0-9-]{0,62})\.ai\b", re.I)
ZERO = "0x" + "0" * 40


def encode_string(s):
    b = s.encode()
    return f"{32:064x}{len(b):064x}" + b.hex().ljust((len(b) + 31) // 32 * 64, "0")


def rpc_batch(url, calls):
    body = json.dumps([{"jsonrpc": "2.0", "id": i, "method": m, "params": p} for i, (m, p) in enumerate(calls)]).encode()
    for attempt in range(4):
        try:
            req = urllib.request.Request(url, data=body, headers={"Content-Type": "application/json"})
            with urllib.request.urlopen(req, timeout=30) as r:
                out = {o["id"]: o for o in json.loads(r.read())}
            return [out[i].get("result") for i in range(len(calls))]
        except Exception:  # noqa: BLE001 - retry transport errors
            time.sleep(1.5 * (attempt + 1))
    raise SystemExit("could not reach the BNB Smart Chain RPC")


def owners(url, handles):
    """Agent ID name -> holder address (lower case), or None when it does not exist."""
    names = sorted(set(handles))
    result = {}
    for i in range(0, len(names), 50):
        chunk = names[i:i + 50]
        calls = [("eth_call", [{"to": REGISTRY, "data": OWNER_OF_HANDLE + encode_string(h)}, "latest"]) for h in chunk]
        for h, raw in zip(chunk, rpc_batch(url, calls)):
            a = "0x" + raw[-40:] if raw and len(raw) >= 42 else ZERO
            result[h] = None if a.lower() == ZERO else a.lower()
    return result


# --------------------------------------------------------------- sources


def from_csv(path):
    posts = []
    with open(path, newline="") as fh:
        for row in csv.DictReader(fh):
            posts.append({
                "author": (row.get("author") or "").strip().lstrip("@").lower(),
                "text": row.get("text") or "",
                "url": row.get("url") or "",
                "created_at": row.get("created_at") or "",
                "account_created": None, "followers": None,
            })
    return posts


def bearer_from_keychain():
    out = subprocess.run(["security", "find-generic-password", "-s", "agenx-x-bearer", "-w"],
                         capture_output=True, text=True)
    if out.returncode != 0 or not out.stdout.strip():
        raise SystemExit("no X bearer token in the Keychain (service agenx-x-bearer); see the help text")
    return out.stdout.strip()


def from_api(post_id):
    token = bearer_from_keychain()
    posts, nxt = [], None
    while True:
        q = {"max_results": "100", "tweet.fields": "created_at,author_id", "expansions": "author_id",
             "user.fields": "created_at,public_metrics,username"}
        if nxt:
            q["pagination_token"] = nxt
        url = f"https://api.x.com/2/tweets/{post_id}/quote_tweets?" + urllib.parse.urlencode(q)
        req = urllib.request.Request(url, headers={"Authorization": f"Bearer {token}"})
        try:
            with urllib.request.urlopen(req, timeout=30) as r:
                page = json.loads(r.read())
        except urllib.error.HTTPError as e:
            raise SystemExit(f"X API answered {e.code}: check the token and that your plan includes quote lookups") from None
        users = {u["id"]: u for u in page.get("includes", {}).get("users", [])}
        for t in page.get("data", []):
            u = users.get(t["author_id"], {})
            posts.append({
                "author": (u.get("username") or t["author_id"]).lower(),
                "text": t.get("text", ""),
                "url": f"https://x.com/{u.get('username', 'i')}/status/{t['id']}",
                "created_at": t.get("created_at", ""),
                "account_created": u.get("created_at"),
                "followers": (u.get("public_metrics") or {}).get("followers_count"),
            })
        nxt = page.get("meta", {}).get("next_token")
        if not nxt:
            return posts
        time.sleep(1)


# --------------------------------------------------------------- rules


def age_days(iso):
    try:
        t = dt.datetime.fromisoformat(iso.replace("Z", "+00:00"))
    except ValueError:
        return None
    return (dt.datetime.now(dt.timezone.utc) - t).days


def select(posts, holders, a):
    seen_authors, seen_handles, kept, report = set(), set(), [], []
    for p in sorted(posts, key=lambda p: p["created_at"] or ""):
        m = HANDLE.search(p["text"])
        h = m.group(1).lower() if m else None
        status = "kept"
        if not p["author"]:
            status = "no author"
        elif not h:
            status = "no .ai name in the post"
        elif holders.get(h) is None:
            status = f"{h}.ai does not exist"
        elif p["author"] in seen_authors:
            status = "this X account already counted"
        elif h in seen_handles:
            status = f"{h}.ai already counted"
        elif p["followers"] is not None and p["followers"] < a.min_followers:
            status = f"under {a.min_followers} followers"
        elif p["account_created"] and (age_days(p["account_created"]) or 0) < a.min_age_days:
            status = f"X account under {a.min_age_days} days old"
        elif len(kept) >= a.cap:
            status = "after the cap"
        if status == "kept":
            seen_authors.add(p["author"])
            seen_handles.add(h)
            kept.append((holders[h], a.reward))
        report.append({**p, "handle": f"{h}.ai" if h else "", "wallet": holders.get(h) or "", "status": status})
    return kept, report


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    src = ap.add_mutually_exclusive_group(required=True)
    src.add_argument("--from-csv", help="manual export: author,text[,url,created_at]")
    src.add_argument("--from-api", action="store_true", help="read quote posts with the X API")
    ap.add_argument("--post", nargs="+", help="campaign post id(s) (with --from-api); quotes of every id count")
    ap.add_argument("--name", default="repost-campaign", help="output file name")
    ap.add_argument("--reward", type=int, default=250000, help="AGENX per wallet (default 250000)")
    ap.add_argument("--cap", type=int, default=1000, help="wallets rewarded (default 1000)")
    ap.add_argument("--min-followers", type=int, default=10)
    ap.add_argument("--min-age-days", type=int, default=30)
    ap.add_argument("--exclude", help="file of X usernames to leave out, one per line")
    ap.add_argument("--rpc", default=os.environ.get("AGENX_RPC_URL", "https://bsc-dataseed.bnbchain.org"))
    a = ap.parse_args()

    if a.from_api and not a.post:
        raise SystemExit("--from-api needs --post <id>")
    if a.from_api:
        posts, seen = [], set()
        for post_id in a.post:
            for q in from_api(post_id):
                if q["url"] not in seen:
                    seen.add(q["url"])
                    posts.append(q)
    else:
        posts = from_csv(a.from_csv)
    if a.exclude:
        drop = {l.strip().lstrip("@").lower() for l in open(a.exclude) if l.strip()}
        posts = [p for p in posts if p["author"] not in drop]
    handles = [m.group(1).lower() for p in posts for m in [HANDLE.search(p["text"])] if m]
    holders = owners(a.rpc, handles) if handles else {}
    kept, report = select(posts, holders, a)

    os.makedirs(os.path.join(HERE, "lists"), exist_ok=True)
    out = os.path.join(HERE, "lists", f"{a.name}.csv")
    with open(out, "w", newline="") as fh:
        w = csv.writer(fh)
        w.writerow(["address", "amount"])
        w.writerows(kept)
    rep = os.path.join(HERE, "lists", f"{a.name}.report.csv")
    with open(rep, "w", newline="") as fh:
        cols = ["status", "author", "handle", "wallet", "url", "created_at", "followers", "text"]
        w = csv.DictWriter(fh, fieldnames=cols, extrasaction="ignore")
        w.writeheader()
        w.writerows(report)
    counts = {}
    for r in report:
        counts[r["status"]] = counts.get(r["status"], 0) + 1
    print(f"{len(posts)} posts read, {len(kept)} wallets kept ({len(kept) * a.reward:,} AGENX)")
    for k, v in sorted(counts.items(), key=lambda kv: -kv[1]):
        print(f"  {v:5}  {k}")
    print(f"list:   {os.path.relpath(out)}")
    print(f"report: {os.path.relpath(rep)}")
    print(f"next:   python3 airdrop/build_list.py {os.path.relpath(out)} --drop <n> --name \"Repost campaign\"")
    return 0


if __name__ == "__main__":
    sys.exit(main())
