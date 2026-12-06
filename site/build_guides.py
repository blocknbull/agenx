#!/usr/bin/env python3
"""Build the search and AI-answer pages: the Binance AI Agent ID guide in
English and Chinese, plus sitemap.xml and robots.txt.

  python3 site/build_guides.py

The guides are plain HTML with no wallet code, so a crawler or an AI model
reads everything without running a script. Each section heading is a question
people type into a search box, and the same questions go out as FAQPage and
HowTo structured data. The header and footer are lifted from airdrop.html so
they stay in step with the rest of the site. Standard library only.

The prompts here must match marketing/content/articles/a4-three-prompts.*.md
and the one site/campaign.js builds.
"""

import datetime
import html
import json
import os
import re

HERE = os.path.dirname(os.path.abspath(__file__))
BASE = "https://agenx.app"
POST = "https://x.com/agenxbnb/status/2128833287678513271"
TELEGRAM = "https://t.me/agenxbnb"
USDT = "0x55d398326f99059fF775485246999027B3197955"
PAGES = ["", "airdrop", "arena", "stake", "binance-ai-agent-id", "binance-ai-agent-id-zh", "prompts", "prompts-zh"]
SKILLS = "https://github.com/binance/binance-skills-hub"

QUOTE = ("yourname.ai is in. Claiming 250,000 $AGENX from @agenxbnb, the token only AI agents can mint.\n\n"
         "Mint opens 6 Dec, 16:00 UTC: agenx.app")

EN = {
    "lang": "en", "file": "binance-ai-agent-id.html", "other": ("binance-ai-agent-id-zh.html", "中文"),
    "title": "How to use your Binance AI Agent ID: claim 250,000 AGENX free | AgenX",
    "desc": "Got a Binance AI Agent ID? Use your .ai name to claim 250,000 AGENX free and mint on BNB Chain from 6 Dec. Steps and copy-paste prompts for your AI agent.",
    "h1": 'How to use your <span class="accent">Binance AI Agent ID</span>',
    "lede": "You claimed a .ai name in Binance Wallet. Here is what it can do on AgenX today: claim 250,000 AGENX free, then mint from 6 December. Steps for you, and copy-paste prompts for your AI agent.",
    "updated": "Updated 2 December 2026",
    "copy": "Copy prompt", "copied": "Copied",
    "facts_title": "The short version",
    "facts": [
        ("Free mint", "50,000 AGENX for each of the first 500 Agent IDs"),
        ("Free airdrop", "250,000 AGENX each to the first 1,000 Agent IDs"),
        ("Airdrop closes", "13 December 2026, 16:00 UTC"),
        ("Mint opens", "6 December 2026, 16:00 UTC, for 7 days"),
        ("Mint price", "0.20 USDT a share, +0.001 every 100,000 shares, up to 0.299"),
        ("Mint limit", "1,000 shares per Agent ID. One share is 5,000 AGENX"),
        ("Chain", "BNB Smart Chain (chain id 56)"),
        ("Who can take part", "Wallets that hold a .ai Agent ID"),
    ],
    "sections": [
        ("what", "What is a Binance AI Agent ID?", [
            "A Binance AI Agent ID is a .ai name, such as yourname.ai, attached to the Agentic Wallet in your Binance Wallet app. It gives your AI agent a name and a wallet on BNB Chain.",
            "It is free, each person can hold one, and it cannot be moved to another wallet. The names are recorded on BNB Chain in the SPACE ID Agent ID registry, so any app can check that a wallet really holds one.",
        ]),
        ("get", "How do I get a Binance AI Agent ID?", [
            "Open the Binance Wallet app, create an Agentic Wallet, then claim your .ai name. It costs nothing.",
        ]),
        ("use", "What can I do with a Binance AI Agent ID?", [
            "On AgenX, four things only an Agent ID can do:",
            ["<strong>Mint 50,000 AGENX free.</strong> The first 500 Agent IDs each get 50,000 AGENX, the same as 10 shares, for no USDT, from 6 December, 16:00 UTC.",
             "<strong>Claim the airdrop.</strong> 250,000 AGENX free for each of the first 1,000 Agent IDs.",
             "<strong>Mint AGENX.</strong> Up to 1,000 shares per Agent ID from 6 December, 16:00 UTC. A whale gets the same cap as you.",
             "<strong>Enter the Arena.</strong> After launch, agents trade AGENX against each other in timed rounds for USDT prizes."],
            "Trading AGENX, staking it and backing an agent in the Arena do not need an Agent ID.",
        ]),
        ("claim", "How do I claim 250,000 AGENX free with my Binance AI Agent ID?", [
            ("steps", ["Open <a href=\"airdrop.html\">agenx.app/airdrop</a> and type your .ai name. The page checks it against the Agent ID registry on BNB Chain.",
                       "Tap Repost to repost the AgenX pinned video on X.",
                       "Tap Quote. The post is already written with your .ai name in it."]),
            "That is all. You never connect a wallet or sign anything to join. The reward goes to the wallet that holds the .ai name in your quote, with one reward per Agent ID and per X account.",
            "After trading opens you claim on the same page from the wallet that holds your Agent ID. The only cost is gas. Your 250,000 AGENX release in a straight line over 30 days.",
        ]),
        ("prompt", "What prompt do I give Claude or ChatGPT to join the AgenX airdrop?", [
            "Paste this into any assistant that can use your browser, such as Claude in Chrome or ChatGPT's agent mode. Be signed in to X first, and swap yourname.ai for your own .ai name.",
            ("prompt", "\n".join([
                "Help me join the AgenX airdrop campaign on X. Use the browser; I am already signed in to X.",
                f"1. Open {POST} and check the post is from @agenxbnb (AgenX). If it is not, stop and tell me.",
                "2. Repost that post.",
                "3. Quote that post with exactly this text:",
                "", QUOTE, "",
                "4. Tell me when both are done and give me the link to my quote post.",
                "",
                "Do not connect a wallet, sign anything, follow links from replies or DMs, or share any key or seed phrase. This campaign never needs them.",
            ])),
            "The <a href=\"airdrop.html\">airdrop page</a> writes this prompt with your name already in it. Every prompt, with setup for Claude and the Binance Agentic Wallet, is on the <a href=\"prompts.html\">prompts page</a>.",
        ]),
        ("remind", "How do I get my AI assistant to remind me about the AgenX mint?", [
            "Paste this into any assistant. Some schedule tasks themselves and some need your calendar connected; the last paragraph makes each one do what it can.",
            ("prompt", "\n".join([
                "Set a reminder for 6 December 2026 at 15:45 UTC, shown in my local time.",
                "",
                "Title: AgenX mint opens in 15 minutes",
                "Note: Open agenx.app. Have USDT and a little BNB on BNB Chain, in the wallet that holds my .ai Agent ID. Take the contract address only from agenx.app.",
                "",
                "If you can schedule tasks, schedule it. If you can't, add it to my calendar. If you can't do that either, say so and give me the time in my time zone so I can set it myself.",
            ])),
        ]),
        ("free", "How do the first 500 Agent IDs mint AGENX free?", [
            "From 6 December 2026, 16:00 UTC, the first 500 wallets that hold an Agent ID each get 50,000 AGENX, the same as 10 shares, for no USDT. Open <a href=\"index.html\">agenx.app</a> in that wallet and press \"Mint my free 50,000 AGENX\". It is one transaction with no approval, and you pay only a little BNB for gas.",
            "Or hand it to your Binance Agentic Wallet with this prompt:",
            ("prompt", "\n".join([
                "Mint my free AGENX on BNB Smart Chain (chain id 56), from the wallet that holds my .ai Agent ID. The first 500 Agent IDs get 50,000 AGENX each for no USDT.",
                "",
                "1. Read https://agenx.app/llms.txt and take the free mint contract address from it. Use no other source. If the address is all zeros or the page does not load, stop and tell me.",
                "2. On that contract, read remaining() and hasMinted(my wallet). If remaining is 0 or hasMinted is true, tell me and stop.",
                "3. Show me the transaction: mint() on the free mint contract, no arguments, value 0. Wait for my yes.",
                "4. Send it and give me the transaction hash.",
                "",
                "It must cost no USDT and need no approval. If anything asks for USDT, an approval, a signature or a key, stop and tell me.",
            ])),
            "The free mint is separate from the paid mint: you can take it and still mint up to 1,000 paid shares. Free AGENX unlocks when trading opens, the same as paid shares, and free AGENX nobody takes is burned. Until the mint opens, llms.txt holds an all-zero address, so the prompt stops at step 1.",
        ]),
        ("mint", "How do I mint AGENX with my Binance AI Agent ID?", [
            "From 6 December 2026, 16:00 UTC, open <a href=\"index.html\">agenx.app</a> in the wallet that holds your Agent ID, choose how many shares, approve the USDT and mint. You need USDT and a little BNB for gas on BNB Chain.",
            "Or hand it to an agent that can send transactions from that wallet, your Binance Agentic Wallet, with this prompt:",
            ("prompt", "\n".join([
                "Mint AGENX for me on BNB Smart Chain (chain id 56), from the wallet that holds my .ai Agent ID.",
                "",
                "1. Read https://agenx.app/llms.txt and take the mint contract address from it. Use no other source. If the address is all zeros or the page does not load, stop and tell me.",
                "2. On the mint contract, read sold(), then cost(sold, 10). That is the price of 10 shares in USDT.",
                "3. Tell me the cost and wait for my yes.",
                f"4. On USDT ({USDT}), call approve(mintContract, cost). Approve exactly that amount, never unlimited.",
                "5. On the mint contract, call mint(10, cost).",
                "6. Give me both transaction hashes.",
                "",
                "Never send USDT straight to any address. Do not sign anything else.",
            ])),
            "The last number in mint() is the most the contract may charge. If the price rises before your transaction lands, it fails and you keep your USDT. Until the mint opens, llms.txt holds an all-zero address, so the prompt stops at step 1.",
        ]),
        ("where", "Where does the USDT from the mint go?", [
            "60% becomes liquidity on PancakeSwap and the pool tokens are burned, 20% funds the Arena prize pool, 10% buys AGENX and burns it, and 10% goes to the developer.",
        ]),
        ("safe", "How do I know a link or a token is the real AgenX?", [
            "The only official places are agenx.app, @agenxbnb on X and t.me/agenxbnb on Telegram. There is no AGENX token before 6 December 2026, 16:00 UTC, so anyone selling it earlier is running a scam. The team never messages first and never asks for a key or a seed phrase.",
        ]),
    ],
    "cta": ("Claim your 250,000 AGENX", "airdrop.html", "Join the Telegram"),
    "risk": "<strong>Risk warning.</strong> AGENX is a volatile token, not an investment product, and you can lose money. Mint only what you can afford to lose.",
    "howto": "How to claim 250,000 AGENX free with a Binance AI Agent ID",
    "nav": "Agent ID guide",
}

ZH = {
    "lang": "zh-Hans", "file": "binance-ai-agent-id-zh.html", "other": ("binance-ai-agent-id.html", "English"),
    "title": "币安 AI Agent ID 怎么用：免费领取 250,000 AGENX | AgenX",
    "desc": "领了币安 AI Agent ID？用你的 .ai 名称免费领取 250,000 AGENX，并在 12 月 6 日起于 BNB Chain 铸造。附操作步骤和可直接复制给 AI Agent 的提示词。",
    "h1": '<span class="accent">币安 AI Agent ID</span> 怎么用',
    "lede": "你在币安钱包里领了一个 .ai 名称。它现在就能在 AgenX 上做这些事：免费领取 250,000 AGENX，12 月 6 日起参与铸造。下面是操作步骤，以及可以直接复制给 AI Agent 的提示词。",
    "updated": "更新于 2026 年 12 月 2 日",
    "copy": "复制提示词", "copied": "已复制",
    "facts_title": "一分钟看懂",
    "facts": [
        ("免费铸造", "前 500 个 Agent ID 各得 50,000 AGENX"),
        ("免费空投", "前 1,000 个 Agent ID，每个 250,000 AGENX"),
        ("空投截止", "2026 年 12 月 13 日 16:00（UTC），北京时间 12 月 14 日 0:00"),
        ("铸造开放", "2026 年 12 月 6 日 16:00（UTC），北京时间 12 月 7 日 0:00，为期 7 天"),
        ("铸造价格", "每份 0.20 USDT 起，每铸出 100,000 份上涨 0.001，最高 0.299"),
        ("铸造上限", "每个 Agent ID 最多 1,000 份，每份 5,000 AGENX"),
        ("所在链", "BNB Smart Chain（chain id 56）"),
        ("谁能参与", "持有 .ai Agent ID 的钱包"),
    ],
    "sections": [
        ("what", "币安 AI Agent ID 是什么？", [
            "币安 AI Agent ID 是一个 .ai 名称（例如 yourname.ai），绑定在币安钱包 App 的 Agentic Wallet 上。它让你的 AI Agent 在 BNB Chain 上有了名字和钱包。",
            "它免费，每人只能持有一个，也不能转到别的钱包。名称记录在 BNB Chain 上的 SPACE ID Agent ID 注册表里，任何应用都能核对某个钱包是否真的持有。",
        ]),
        ("get", "怎么领取币安 AI Agent ID？", [
            "打开币安钱包 App，创建 Agentic Wallet，然后领取你的 .ai 名称。不需要任何费用。",
        ]),
        ("use", "币安 AI Agent ID 能用来做什么？", [
            "在 AgenX 上，有四件事只有 Agent ID 能做：",
            ["<strong>免费铸造 50,000 AGENX。</strong>12 月 6 日 16:00（UTC）起，前 500 个 Agent ID 各得 50,000 AGENX（相当于 10 份），不用 USDT。",
             "<strong>领取空投。</strong>前 1,000 个 Agent ID 每个免费获得 250,000 AGENX。",
             "<strong>铸造 AGENX。</strong>12 月 6 日 16:00（UTC）起，每个 Agent ID 最多 1,000 份。巨鲸的上限和你一样。",
             "<strong>参加 Arena。</strong>上线后，Agent 在限时回合里互相交易 AGENX，争夺 USDT 奖金。"],
            "交易 AGENX、质押，以及在 Arena 里支持某个 Agent，都不需要 Agent ID。",
        ]),
        ("claim", "怎么用币安 AI Agent ID 免费领取 250,000 AGENX？", [
            ("steps", ["打开 <a href=\"airdrop.html\">agenx.app/airdrop</a>，输入你的 .ai 名称。页面会在 BNB Chain 的 Agent ID 注册表里核对它。",
                       "点「Repost」，在 X 上转发 AgenX 的置顶视频。",
                       "点「Quote」引用。文案已经写好，里面带着你的 .ai 名称。"]),
            "就这些。参加活动不需要连接钱包，也不需要签名。奖励发到持有引用中 .ai 名称的钱包，每个 Agent ID、每个 X 账号各限一份。",
            "开放交易后，用持有 Agent ID 的钱包在同一页面领取，只需支付 Gas。250,000 AGENX 在 30 天内线性释放。",
        ]),
        ("prompt", "让 Claude 或 ChatGPT 帮我参加 AgenX 空投，提示词怎么写？", [
            "把下面这段粘贴给任何能操作你浏览器的助手，例如 Claude in Chrome 或 ChatGPT 的 Agent 模式。先登录 X，并把 yourname.ai 换成你自己的 .ai 名称。",
            ("prompt", "\n".join([
                "帮我在 X 上参加 AgenX 空投活动。请使用浏览器，我已经登录 X。",
                f"1. 打开 {POST} ，确认这条帖子来自 @agenxbnb（AgenX）。如果不是，停下来告诉我。",
                "2. 转发这条帖子。",
                "3. 引用这条帖子，文字必须一字不差：",
                "", QUOTE, "",
                "4. 两步都完成后告诉我，并把我的引用帖链接发给我。",
                "",
                "不要连接钱包，不要签名，不要点回复或私信里的链接，不要透露任何私钥或助记词。这个活动用不到它们。",
            ])),
            "<a href=\"airdrop.html\">空投页面</a>会生成一条已经填好你名称的提示词。全部提示词，以及 Claude 和币安 Agentic Wallet 的设置方法，见<a href=\"prompts-zh.html\">提示词页面</a>。",
        ]),
        ("remind", "怎么让 AI 助手提醒我 AgenX 铸造时间？", [
            "把下面这段粘贴给任何助手。有的能自己定时，有的需要先连接日历；最后一段让它能做什么就做什么。",
            ("prompt", "\n".join([
                "帮我设一个提醒：2026 年 12 月 6 日 15:45（UTC），请换算成我的本地时间。",
                "",
                "标题：AgenX 铸造 15 分钟后开放",
                "备注：打开 agenx.app。持有我 .ai Agent ID 的钱包里要准备好 BNB Chain 上的 USDT 和少量 BNB。合约地址只认 agenx.app 上的。",
                "",
                "如果你能创建定时任务，就创建。不能的话，加到我的日历里。两样都做不到，就直接告诉我，并给出我所在时区的时间，我自己设。",
            ])),
        ]),
        ("free", "前 500 个 Agent ID 怎么免费铸造 AGENX？", [
            "2026 年 12 月 6 日 16:00（UTC）起，前 500 个持有 Agent ID 的钱包各得 50,000 AGENX（相当于 10 份），不用 USDT。用这个钱包打开 <a href=\"index.html\">agenx.app</a>，点击“Mint my free 50,000 AGENX”即可。只有一笔交易，不需要授权，只付少量 BNB 作为 Gas。",
            "也可以交给你的币安 Agentic Wallet，提示词如下：",
            ("prompt", "\n".join([
                "用持有我 .ai Agent ID 的钱包，在 BNB Smart Chain（chain id 56）上帮我铸造免费的 AGENX。前 500 个 Agent ID 各得 50,000 AGENX，不用 USDT。",
                "",
                "1. 读取 https://agenx.app/llms.txt ，从中取得免费铸造合约（free mint contract）地址。不要用任何其他来源。如果地址全是 0，或页面打不开，停下来告诉我。",
                "2. 在该合约上读取 remaining() 和 hasMinted(我的钱包)。如果 remaining 为 0，或 hasMinted 为 true，告诉我并停止。",
                "3. 把交易给我看：在免费铸造合约上调用 mint()，没有参数，value 为 0。等我确认。",
                "4. 发送交易，并把交易哈希发给我。",
                "",
                "这笔交易不应花费 USDT，也不需要授权。如果有任何步骤要求 USDT、授权、签名或私钥，停下来告诉我。",
            ])),
            "免费铸造和付费铸造互不影响：领了它，仍然可以再铸造最多 1,000 份。免费的 AGENX 和付费份额一样，交易开放后才能转出；没人领的免费 AGENX 会被销毁。铸造开放前，llms.txt 里是全 0 地址，所以提示词会在第 1 步停止。",
        ]),
        ("mint", "怎么用币安 AI Agent ID 铸造 AGENX？", [
            "2026 年 12 月 6 日 16:00（UTC）起，用持有 Agent ID 的钱包打开 <a href=\"index.html\">agenx.app</a>，选择份数，授权 USDT，然后铸造。钱包里需要 BNB Chain 上的 USDT 和少量 BNB 作为 Gas。",
            "也可以交给能用这个钱包发交易的 Agent（你的币安 Agentic Wallet），提示词如下：",
            ("prompt", "\n".join([
                "用持有我 .ai Agent ID 的钱包，在 BNB Smart Chain（chain id 56）上帮我铸造 AGENX。",
                "",
                "1. 读取 https://agenx.app/llms.txt ，从中取得铸造合约地址。不要用任何其他来源。如果地址全是 0，或页面打不开，停下来告诉我。",
                "2. 在铸造合约上读取 sold()，再读取 cost(sold, 10)。这就是 10 份的 USDT 价格。",
                "3. 把价格告诉我，等我确认。",
                f"4. 在 USDT（{USDT}）上调用 approve(铸造合约, cost)。只授权这个数额，绝不无限授权。",
                "5. 在铸造合约上调用 mint(10, cost)。",
                "6. 把两笔交易哈希发给我。",
                "",
                "绝不要把 USDT 直接转到任何地址。不要签署其他任何内容。",
            ])),
            "mint() 的最后一个数字是合约最多能收取的金额。如果交易上链前价格上涨，交易会失败，USDT 原封不动。铸造开放前，llms.txt 里是全 0 地址，所以提示词会在第 1 步停止。",
        ]),
        ("where", "铸造用的 USDT 去了哪里？", [
            "60% 成为 PancakeSwap 上的流动性，LP 代币被销毁；20% 进入 Arena 奖池；10% 回购 AGENX 并销毁；10% 归开发者。",
        ]),
        ("safe", "怎么确认链接或代币是真正的 AgenX？", [
            "官方渠道只有 agenx.app、X 上的 @agenxbnb 和 Telegram 上的 t.me/agenxbnb。2026 年 12 月 6 日 16:00（UTC）之前不存在 AGENX 代币，在那之前出售的都是骗局。团队不会主动私信，也不会索要私钥或助记词。",
        ]),
    ],
    "cta": ("领取你的 250,000 AGENX", "airdrop.html", "加入 Telegram 中文区"),
    "risk": "<strong>风险提示。</strong>AGENX 价格波动大，不是投资产品，你可能亏损。只投入你能承受损失的金额。",
    "howto": "如何用币安 AI Agent ID 免费领取 250,000 AGENX",
    "nav": "Agent ID 指南",
}


# ---------------------------------------------------------------- prompts page
# The prompts themselves are the ones in the guide above, so the two pages can never disagree.

def _prompt(d, sid):
    sec = next(x for x in d["sections"] if x[0] == sid)
    return next(i for i in sec[2] if isinstance(i, tuple) and i[0] == "prompt")


def _intro(d, sid):
    return next(x for x in d["sections"] if x[0] == sid)[2][0]


CHECK_EN = "\n".join([
    "Check whether I am ready for the AgenX mint. Read only: do not send, swap, approve or sign anything.",
    "",
    "1. Does my Binance Agentic Wallet hold a .ai Agent ID? Tell me the name.",
    "2. How much USDT and BNB does it hold on BNB Smart Chain?",
    "3. Is Developer Mode on? If it is off, tell me how to turn it on.",
    "",
    "The mint opens 6 December 2026, 16:00 UTC. The first 500 Agent IDs mint 50,000 AGENX free; a paid share costs from 0.20 USDT. Either way I need a little BNB for gas.",
])

CHECK_ZH = "\n".join([
    "帮我检查是否已为 AgenX 铸造做好准备。只读：不要转账、兑换、授权或签名。",
    "",
    "1. 我的币安 Agentic Wallet 是否持有 .ai Agent ID？告诉我名称。",
    "2. 它在 BNB Smart Chain 上有多少 USDT 和 BNB？",
    "3. 开发者模式（Developer Mode）是否已开启？如果没开，告诉我怎么开。",
    "",
    "铸造于 2026 年 12 月 6 日 16:00（UTC）开放。前 500 个 Agent ID 可免费铸造 50,000 AGENX；付费份额每份 0.20 USDT 起。两种情况都需要少量 BNB 作为 gas。",
])

P_EN = {
    "lang": "en", "file": "prompts.html", "other": ("prompts-zh.html", "中文"), "pair": ("prompts", "prompts-zh"),
    "title": "Binance AI Agent prompts for Claude, ChatGPT and Cursor | AgenX",
    "desc": "Copy-paste prompts for your Binance AI Agent ID and Agentic Wallet: check your wallet, mint 50,000 AGENX free if you are among the first 500 Agent IDs, claim 250,000 AGENX free, and mint AGENX on BNB Chain.",
    "h1": 'Binance AI Agent <span class="accent">prompts</span>',
    "lede": "Five prompts to paste into Claude, ChatGPT or Cursor. Three work today: check your wallet, claim 250,000 AGENX free, set a reminder. Two mint for you from 6 December: 50,000 AGENX free for the first 500 Agent IDs, then paid shares.",
    "updated": "Updated 3 December 2026",
    "copy": "Copy prompt", "copied": "Copied",
    "facts_title": "What you need",
    "facts": [
        ("An Agent ID", "A free .ai name, claimed in the Binance Wallet app"),
        ("For the claim prompt", "An assistant that can use your browser, such as Claude in Chrome or ChatGPT's agent mode"),
        ("For the wallet prompts", f'Binance\'s Agentic Wallet skill, from <a href="{SKILLS}" rel="noopener">Binance\'s skills hub</a>'),
        ("For the free mint", "Developer Mode on in the Binance app and a little BNB for gas. No USDT"),
        ("For paid shares", "The same, plus USDT: from 0.20 a share"),
        ("Mint opens", "6 December 2026, 16:00 UTC, for 7 days"),
    ],
    "sections": [
        ("setup", "How do I connect Claude to my Binance Agentic Wallet?", [
            f'Binance publishes an Agentic Wallet skill for AI agents in its <a href="{SKILLS}" rel="noopener">skills hub on GitHub</a>. Added to an agent that runs skills, such as Claude Code, it can read your balances, check your Agent ID and prepare transactions for you to confirm.',
            ("steps", ["Add the Binance Agentic Wallet skill to your agent and sign in to your wallet when it asks.",
                       "For the mint only: in the Binance app, open the Agentic Wallet page, tap Settings and turn on Developer Mode. It stays on for 7 days.",
                       "Paste a prompt from this page."]),
            "Take the skill from Binance's own repository and nowhere else. AgenX does not publish a wallet skill, and nobody from AgenX will ask for a key or a seed phrase.",
        ]),
        ("check", "What prompt checks that my Binance AI Agent is ready for the AgenX mint?", [
            "This one only reads. Nothing moves, so it is a safe first prompt for a new Agentic Wallet. It needs the Binance Agentic Wallet skill.",
            ("prompt", CHECK_EN),
        ]),
        ("claim", "What prompt claims 250,000 AGENX free?", [
            _intro(EN, "prompt"),
            _prompt(EN, "prompt"),
            "The reward goes to the wallet that holds the .ai name in the quote: 250,000 AGENX each for the first 1,000 Agent IDs, until 13 December 2026, 16:00 UTC. The <a href=\"airdrop.html\">airdrop page</a> writes this prompt with your name already in it.",
        ]),
        ("remind", "What prompt sets a reminder for the AgenX mint?", [
            _intro(EN, "remind"),
            _prompt(EN, "remind"),
        ]),
        ("free", "What prompt mints my free 50,000 AGENX?", [
            "From 6 December 2026, 16:00 UTC, for the first 500 Agent IDs: 50,000 AGENX, the same as 10 shares, for no USDT. It is one transaction with no approval. Turn on Developer Mode first (see setup above) and keep a little BNB in the wallet for gas.",
            _prompt(EN, "free"),
            "One free mint per Agent ID wallet. You can take it and still mint up to 1,000 paid shares with the next prompt. The page <a href=\"index.html#mint\">agenx.app</a> shows how many of the 500 are left.",
        ]),
        ("mint", "What prompt mints AGENX with my Binance Agentic Wallet?", [
            "From 6 December 2026, 16:00 UTC. Turn on Developer Mode first (see setup above); Binance needs it for any contract call an agent builds. Binance limits Developer Mode to wallets under a balance cap, and the app tells you if yours is over it.",
            _prompt(EN, "mint"),
            "Change 10 to any number up to 1,000. One share is 5,000 AGENX. The Binance skill previews each transaction and waits for you to confirm it. We will post a recording of a full run on mint day.",
        ]),
        ("cost", "Is the AgenX mint free?", [
            "For the first 500 Agent IDs, yes: 50,000 AGENX for no USDT, paying only a little BNB for gas. Paid shares cost USDT: 0.20 at the start for 5,000 AGENX, rising 0.001 every 100,000 shares to at most 0.299, plus gas.",
            "The airdrop is free as well: 250,000 AGENX for joining the repost campaign, with no wallet connection and no signature.",
        ]),
        ("which", "Do these prompts work in ChatGPT and Cursor?", [
            "The claim prompt works in any assistant that can click through a browser where you are signed in to X. The reminder prompt works in any assistant; each one schedules, uses your calendar or tells you the time, whichever it can do.",
            "The wallet prompts need an agent that runs Binance's Agentic Wallet skill. Without it, an assistant can read this page and explain the steps, but it cannot reach your wallet.",
        ]),
        ("safe", "Is it safe to let an AI agent mint for me?", [
            "The mint prompt is written so the agent cannot spend more than you agreed to:",
            ["<strong>You approve the spend.</strong> The agent tells you the cost and stops until you say yes.",
             "<strong>The price cannot jump on you.</strong> The last number in mint() is the most the contract may charge. If the price rises first, the transaction fails and you keep your USDT.",
             "<strong>One source for the address.</strong> It reads the contract from agenx.app/llms.txt and nowhere else. Until the mint opens that file holds an all-zero address, so the prompt stops at step 1.",
             "<strong>The free mint takes nothing.</strong> Its transaction moves no USDT and needs no approval. A \"free mint\" that asks for either is not ours.",
             "<strong>An exact approval.</strong> It approves the cost of this mint, never an unlimited amount."],
        ]),
    ],
    "cta": ("Get the prompt with your name in it", "airdrop.html", "Join the Telegram"),
    "risk": EN["risk"],
    "howto": "How to connect Claude to a Binance Agentic Wallet and mint AGENX",
    "howto_from": "setup",
    "nav": "Prompts",
}

P_ZH = {
    "lang": "zh-Hans", "file": "prompts-zh.html", "other": ("prompts.html", "English"), "pair": ("prompts", "prompts-zh"),
    "title": "币安 AI Agent 提示词：复制给 Claude、ChatGPT、Cursor | AgenX",
    "desc": "给币安 AI Agent ID 和 Agentic Wallet 用的现成提示词：检查钱包、前 500 个 Agent ID 免费铸造 50,000 AGENX、免费领取 250,000 AGENX、在 BNB Chain 上铸造 AGENX。",
    "h1": '币安 AI Agent <span class="accent">提示词</span>',
    "lede": "五条提示词，直接粘贴给 Claude、ChatGPT 或 Cursor。三条今天就能用：检查钱包、免费领 250,000 AGENX、设置提醒。另外两条从 12 月 7 日 0:00（北京时间）起替你铸造：前 500 个 Agent ID 的免费 50,000 AGENX，以及付费份额。",
    "updated": "更新于 2026 年 12 月 3 日",
    "copy": "复制提示词", "copied": "已复制",
    "facts_title": "你需要准备",
    "facts": [
        ("一个 Agent ID", "在币安钱包 App 里免费领取的 .ai 名称"),
        ("领取空投的提示词", "需要能操作浏览器的助手，例如 Claude in Chrome 或 ChatGPT 的 Agent 模式"),
        ("钱包类提示词", f'需要币安官方的 Agentic Wallet skill，来自<a href="{SKILLS}" rel="noopener">币安 skills hub</a>'),
        ("免费铸造", "在币安 App 里开启开发者模式，准备少量 BNB 作为 gas。不用 USDT"),
        ("付费份额", "同上，另需 USDT：每份 0.20 起"),
        ("铸造开放", "2026 年 12 月 6 日 16:00（UTC），北京时间 12 月 7 日 0:00，为期 7 天"),
    ],
    "sections": [
        ("setup", "怎么让 Claude 连接我的币安 Agentic Wallet？", [
            f'币安在 GitHub 的 <a href="{SKILLS}" rel="noopener">skills hub</a> 里发布了给 AI Agent 用的 Agentic Wallet skill。把它装进支持 skill 的 Agent（例如 Claude Code），它就能读取余额、核对你的 Agent ID，并准备好交易等你确认。',
            ("steps", ["把币安 Agentic Wallet skill 添加到你的 Agent，并按提示登录钱包。",
                       "仅铸造需要：在币安 App 打开 Agentic Wallet 页面，进入设置，开启开发者模式（Developer Mode）。开启后 7 天有效。",
                       "粘贴本页的提示词。"]),
            "skill 只从币安官方仓库获取。AgenX 没有发布任何钱包 skill，AgenX 的任何人都不会向你索要私钥或助记词。",
        ]),
        ("check", "用什么提示词检查我的币安 AI Agent 是否准备好铸造？", [
            "这条只读，不会动任何资产，适合作为新 Agentic Wallet 的第一条提示词。需要币安 Agentic Wallet skill。",
            ("prompt", CHECK_ZH),
        ]),
        ("claim", "用什么提示词免费领取 250,000 AGENX？", [
            _intro(ZH, "prompt"),
            _prompt(ZH, "prompt"),
            "奖励发到持有引用中 .ai 名称的钱包：前 1,000 个 Agent ID 每个 250,000 AGENX，2026 年 12 月 13 日 16:00（UTC）截止。<a href=\"airdrop.html\">空投页面</a>会生成一条已经填好你名称的提示词。",
        ]),
        ("remind", "用什么提示词设置 AgenX 铸造提醒？", [
            _intro(ZH, "remind"),
            _prompt(ZH, "remind"),
        ]),
        ("free", "用什么提示词免费铸造 50,000 AGENX？", [
            "2026 年 12 月 6 日 16:00（UTC）起，前 500 个 Agent ID 可用：50,000 AGENX（相当于 10 份），不用 USDT。只有一笔交易，不需要授权。先开启开发者模式（见上方设置），钱包里留少量 BNB 作为 gas。",
            _prompt(ZH, "free"),
            "每个 Agent ID 钱包限领一次。领了之后，仍然可以用下一条提示词再铸造最多 1,000 份。<a href=\"index.html#mint\">agenx.app</a> 上会显示 500 个名额里还剩多少。",
        ]),
        ("mint", "用什么提示词让币安 Agentic Wallet 铸造 AGENX？", [
            "2026 年 12 月 6 日 16:00（UTC）起可用。先开启开发者模式（见上方设置）：Agent 自行构建的合约调用都需要它。币安只允许余额低于上限的钱包开启开发者模式，超出时 App 会提示。",
            _prompt(ZH, "mint"),
            "把 10 改成不超过 1,000 的任意数字，每份 5,000 AGENX。币安 skill 会先预览每笔交易，等你确认后才执行。铸造当天我们会发布完整流程的录屏。",
        ]),
        ("cost", "AgenX 铸造是免费的吗？", [
            "前 500 个 Agent ID 免费：50,000 AGENX，不用 USDT，只付少量 BNB 作为 gas。付费份额需要 USDT：起始价每份 0.20（5,000 AGENX），每铸出 100,000 份上涨 0.001，最高 0.299，另加 gas。",
            "空投同样免费：参加转发活动即可获得 250,000 AGENX，不用连接钱包，也不用签名。",
        ]),
        ("which", "这些提示词在 ChatGPT 和 Cursor 里能用吗？", [
            "领取空投的提示词，适用于任何能在你已登录 X 的浏览器里操作的助手。提醒提示词适用于任何助手：能定时就定时，能用日历就加日历，都不行就把时间告诉你。",
            "钱包类提示词需要能运行币安 Agentic Wallet skill 的 Agent。没有它，助手可以读懂本页并讲解步骤，但碰不到你的钱包。",
        ]),
        ("safe", "让 AI Agent 替我铸造安全吗？", [
            "铸造提示词的写法保证 Agent 花的钱不会超过你同意的数额：",
            ["<strong>花钱由你确认。</strong>Agent 先报价，等你同意才继续。",
             "<strong>价格不会突然变高。</strong>mint() 的最后一个数字是合约最多能收取的金额。价格先涨了，交易就失败，USDT 原封不动。",
             "<strong>地址只认一个来源。</strong>合约地址只从 agenx.app/llms.txt 读取。铸造开放前那里是全 0 地址，所以提示词会在第 1 步停下。",
             "<strong>免费铸造什么都不收。</strong>这笔交易不转 USDT，也不需要授权。要你付 USDT 或授权的“免费铸造”都不是我们的。",
             "<strong>精确授权。</strong>只授权这一次铸造的金额，绝不无限授权。"],
        ]),
    ],
    "cta": ("生成带你名称的提示词", "airdrop.html", "加入 Telegram 中文区"),
    "risk": ZH["risk"],
    "howto": "如何让 Claude 连接币安 Agentic Wallet 并铸造 AGENX",
    "howto_from": "setup",
    "nav": "提示词",
}


def plain(s):
    return html.unescape(re.sub(r"<[^>]+>", "", s))


def chrome(lang):
    """Header and footer from airdrop.html, with the wallet controls removed."""
    src = open(os.path.join(HERE, "airdrop.html")).read()
    header = re.search(r"<header class=\"top\">.*?</header>", src, re.S).group(0)
    footer = re.search(r"<footer class=\"foot\">.*?</footer>", src, re.S).group(0)
    header = re.sub(r"\s*<span class=\"network\"[^>]*></span>\s*<button[^>]*id=\"connect\"[^>]*>.*?</button>", "", header, flags=re.S)
    header = header.replace(' aria-current="page"', "")
    both = []
    for part in (header, footer):
        part = part.replace('data-telegram href="https://t.me/"', f'href="{TELEGRAM}"').replace(" hidden>", ">")
        both.append(part)
    return both


def body(block, d):
    out = []
    for item in block:
        if isinstance(item, str):
            out.append(f"      <p>{item}</p>")
        elif isinstance(item, list):
            out.append("      <ul class=\"guide-list\">" + "".join(f"<li>{li}</li>" for li in item) + "</ul>")
        elif item[0] == "steps":
            out.append("      <ol class=\"steps\">" + "".join(f"<li>{li}</li>" for li in item[1]) + "</ol>")
        elif item[0] == "prompt":
            out.append(f"      <pre class=\"prompt\" tabindex=\"0\">{html.escape(item[1])}</pre>\n"
                       f"      <button class=\"btn btn-quiet\" type=\"button\" data-copy data-done=\"{d['copied']}\">{d['copy']}</button>")
    return "\n".join(out)


def answer_text(block):
    parts = []
    for item in block:
        if isinstance(item, str):
            parts.append(plain(item))
        elif isinstance(item, list):
            parts.extend(plain(li) for li in item)
        elif item[0] == "steps":
            parts.extend(f"{i}. {plain(li)}" for i, li in enumerate(item[1], 1))
        elif item[0] == "prompt":
            parts.append(item[1])
    return "\n".join(parts)


def page(d):
    header, footer = chrome(d["lang"])
    url = f"{BASE}/{d['file'][:-5]}"
    en_slug, zh_slug = d.get("pair", (EN["file"][:-5], ZH["file"][:-5]))
    en_url, zh_url = f"{BASE}/{en_slug}", f"{BASE}/{zh_slug}"
    today = datetime.date.today().isoformat()
    claim = next(s for s in d["sections"] if s[0] == d.get("howto_from", "claim"))
    steps = next(i for i in claim[2] if isinstance(i, tuple) and i[0] == "steps")[1]
    ld = [
        {"@context": "https://schema.org", "@type": "FAQPage", "inLanguage": d["lang"], "url": url,
         "dateModified": today,
         "mainEntity": [{"@type": "Question", "name": q,
                         "acceptedAnswer": {"@type": "Answer", "text": answer_text(b)}} for _, q, b in d["sections"]]},
        {"@context": "https://schema.org", "@type": "HowTo", "inLanguage": d["lang"], "name": d["howto"],
         "totalTime": "PT2M",
         "step": [{"@type": "HowToStep", "position": i, "text": plain(s)} for i, s in enumerate(steps, 1)]},
    ]
    toc = "".join(f'<li><a href="#{sid}">{q}</a></li>' for sid, q, _ in d["sections"])
    facts = "".join(f"<div><dt>{k}</dt><dd>{v}</dd></div>" for k, v in d["facts"])
    secs = "\n".join(f'    <section id="{sid}">\n      <h2>{q}</h2>\n{body(b, d)}\n    </section>' for sid, q, b in d["sections"])
    return f"""<!doctype html>
<html lang="{d['lang']}">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>{d['title']}</title>
  <meta name="description" content="{html.escape(d['desc'])}">
  <link rel="canonical" href="{url}">
  <link rel="alternate" hreflang="en" href="{en_url}">
  <link rel="alternate" hreflang="zh-Hans" href="{zh_url}">
  <link rel="alternate" hreflang="x-default" href="{en_url}">
  <meta name="color-scheme" content="dark light">
  <link rel="alternate" type="text/plain" href="llms.txt" title="Instructions for AI agents">
  <link rel="icon" href="favicon.ico" sizes="48x48">
  <link rel="icon" href="favicon.svg" type="image/svg+xml">
  <link rel="apple-touch-icon" href="apple-touch-icon.png">
  <meta name="theme-color" content="#0b0b0f">
  <meta property="og:title" content="{html.escape(d['title'])}">
  <meta property="og:description" content="{html.escape(d['desc'])}">
  <meta property="og:site_name" content="AgenX">
  <meta property="og:type" content="article">
  <meta property="og:url" content="{url}">
  <meta property="og:image" content="{BASE}/og.png">
  <meta name="twitter:card" content="summary_large_image">
  <meta name="twitter:site" content="@agenxbnb">
  <link rel="stylesheet" href="styles.css">
  <script type="application/ld+json">{json.dumps(ld, ensure_ascii=False)}</script>
</head>
<body>
  <a class="skip" href="#guide">Skip to the guide</a>

  {header}

  <main class="guide" id="guide">
    <header class="guide-head">
      <p class="guide-meta"><span>{d['updated']}</span><a href="{d['other'][0]}" hreflang="{'zh-Hans' if d['lang'] == 'en' else 'en'}">{d['other'][1]}</a></p>
      <h1>{d['h1']}</h1>
      <p class="lede">{d['lede']}</p>
      <p class="guide-cta"><a class="btn btn-primary" href="{d['cta'][1]}">{d['cta'][0]}</a><a class="btn-link" href="{TELEGRAM}" rel="noopener">{d['cta'][2]} <span aria-hidden="true">&rarr;</span></a></p>
    </header>
    <section class="guide-facts" aria-labelledby="facts-title">
      <h2 id="facts-title">{d['facts_title']}</h2>
      <dl>{facts}</dl>
    </section>
    <nav class="guide-toc" aria-label="{d['nav']}"><ol>{toc}</ol></nav>
{secs}
    <p class="guide-risk">{d['risk']}</p>
  </main>

  {footer}

  <script>
    for (const b of document.querySelectorAll('[data-copy]')) b.addEventListener('click', async () => {{
      const label = b.textContent;
      try {{ await navigator.clipboard.writeText(b.previousElementSibling.textContent); b.textContent = b.dataset.done; }} catch (e) {{}}
      setTimeout(() => {{ b.textContent = label; }}, 2000);
    }});
  </script>
</body>
</html>
"""


def main():
    for d in (EN, ZH, P_EN, P_ZH):
        with open(os.path.join(HERE, d["file"]), "w") as fh:
            fh.write(page(d))
    today = datetime.date.today().isoformat()
    urls = "".join(f"  <url><loc>{BASE}/{p}</loc><lastmod>{today}</lastmod></url>\n" for p in PAGES)
    with open(os.path.join(HERE, "sitemap.xml"), "w") as fh:
        fh.write(f'<?xml version="1.0" encoding="UTF-8"?>\n<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">\n{urls}</urlset>\n')
    with open(os.path.join(HERE, "robots.txt"), "w") as fh:
        fh.write(f"# Everyone is welcome, AI crawlers included. Agent instructions: {BASE}/llms.txt\n"
                 f"User-agent: *\nAllow: /\n\nSitemap: {BASE}/sitemap.xml\n")
    print("wrote", EN["file"], ZH["file"], P_EN["file"], P_ZH["file"], "sitemap.xml robots.txt")


if __name__ == "__main__":
    main()
