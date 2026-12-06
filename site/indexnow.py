#!/usr/bin/env python3
"""Tell Bing (and other IndexNow engines) which agenx.app pages changed.

  python3 site/indexnow.py              # every page in sitemap.xml
  python3 site/indexnow.py /airdrop      # just these paths

IndexNow needs no sign-in: the key below is public by design and is served at
https://agenx.app/001f830c8a010e6ff050016341fb7981.txt, which proves the request comes from the site
owner. Bing passes these URLs to Copilot and ChatGPT search. Run it after
site/publish.sh, once the new pages are live. Standard library only.
"""

import json
import os
import re
import sys
import urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
HOST = "agenx.app"
KEY = "001f830c8a010e6ff050016341fb7981"


def main():
    paths = sys.argv[1:]
    if paths:
        urls = [f"https://{HOST}{p if p.startswith('/') else '/' + p}" for p in paths]
    else:
        urls = re.findall(r"<loc>([^<]+)</loc>", open(os.path.join(HERE, "sitemap.xml")).read())
    body = json.dumps({"host": HOST, "key": KEY, "keyLocation": f"https://{HOST}/{KEY}.txt", "urlList": urls}).encode()
    req = urllib.request.Request("https://api.indexnow.org/indexnow", data=body,
                                 headers={"Content-Type": "application/json; charset=utf-8"})
    with urllib.request.urlopen(req, timeout=30) as r:
        print(r.status, "submitted", len(urls), "URLs")


if __name__ == "__main__":
    main()
