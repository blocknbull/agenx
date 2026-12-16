#!/usr/bin/env python3
"""Write the site's address-dependent files: config.js, agent.json and llms.txt.

Standard library only. Takes addresses, never keys.

  python3 site/configure.py --fair-mint 0x.. --token 0x.. --gate 0x.. \
      --arena 0x.. --staking 0x.. --drop 0x.. --free-mint 0x.. [--from-block N] [--rpc URL] [--out DIR]

--from-block is the block the contracts were deployed in. The Arena page starts
its search for round entrants there.
"""

import argparse
import html
import json
import os
import re

ZERO = "0x" + "0" * 40
USDT = "0x55d398326f99059fF775485246999027B3197955"
AGENT_ID_REGISTRY = "0x60B9262456dE011F7d15a54CdD8c48bAaa8B022F"


def address(value):
    if not re.fullmatch(r"0x[0-9a-fA-F]{40}", value):
        raise argparse.ArgumentTypeError(f"not an address: {value}")
    return value


def word(value):
    """One 32-byte ABI word, as hex, for an address or an unsigned integer."""
    n = int(value, 16) if isinstance(value, str) else value
    return f"{n:064x}"


START_PRICE = 200000000000000000  # 0.20 USDT, 18 decimals: the price of every share in the first 100,000


def ready_calls(a):
    """Call data an agent can use as it stands, for the calls whose inputs are fixed."""
    ten = 10 * START_PRICE
    return {
        "free": "0x1249c58b",
        "approve10": "0x095ea7b3" + word(a.fair_mint) + word(ten),
        "mint10": "0x1b2ef1ca" + word(10) + word(ten),
        "approve1": "0x095ea7b3" + word(a.fair_mint) + word(START_PRICE),
        "mint1": "0x1b2ef1ca" + word(1) + word(START_PRICE),
    }


def agent_block(a, live):
    """Plain HTML for index.html, readable by an agent that fetches the page without running scripts."""
    if not live:
        return "<p>The mint contracts are not deployed yet.</p>"
    c = ready_calls(a)
    lines = [
        "AI agents: full instructions are at https://agenx.app/llms.txt",
        "Chain: BNB Smart Chain, chain id 56. The mint opened 6 Dec 2026, 16:00 UTC and closes 13 Dec 2026, 16:00 UTC.",
        "",
        "Free mint: closed. All 500 were taken by 7 Dec 2026; mint() on the free mint contract now reverts with \"all taken\".",
        "",
        "Paid mint, 10 shares for 2.00 USDT while the price is 0.20 (two calls, in this order):",
        f"  1. approve 2 USDT   to {USDT}",
        f"     data {c['approve10']}",
        f"  2. mint 10 shares   to {a.fair_mint}",
        f"     data {c['mint10']}",
        "",
        "For any other amount, read cost(sold(), N) on the mint contract and build the two calls from llms.txt.",
        "Never send USDT straight to an address.",
    ]
    return ('<p>Reading this page as an agent? These are the exact calls, with nothing to work out:</p>\n'
            '      <pre class="prompt" id="agent-calls" tabindex="0">' + html.escape("\n".join(lines), quote=False) + "</pre>")


def main():
    here = os.path.dirname(os.path.abspath(__file__))
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    for name in ("fair-mint", "token", "gate", "arena", "staking", "drop", "free-mint"):
        p.add_argument(f"--{name}", type=address, default=ZERO)
    p.add_argument("--season2", type=address, default=None,
                   help="the Season 2 mint contract (season2.html); kept from the existing config.js when omitted")
    p.add_argument("--from-block", type=int, default=0)
    p.add_argument("--rpc", default="https://bsc-dataseed.bnbchain.org")
    p.add_argument("--explorer", default="https://bscscan.com")
    p.add_argument("--out", default=here)
    p.add_argument("--campaign-post", default=None,
                   help="numeric id of @agenxbnb's pinned campaign post (from its x.com/.../status/<id> link); "
                        "kept from the existing config.js when omitted")
    p.add_argument("--telegram", default=None,
                   help="the official Telegram group link, https://t.me/<name>; kept from the existing config.js when omitted")
    p.add_argument("--campaign-reward", type=int, default=250000, help="AGENX per participant")
    p.add_argument("--campaign-cap", type=int, default=1000, help="number of Agent IDs rewarded")
    p.add_argument("--campaign-ends", default="13 Dec 2026, 16:00 UTC", help="when the campaign snapshot is taken")
    p.add_argument("--chain-id", type=int, default=56,
                   help="local wallet testing only: the chain id of a local test node (config.js only)")
    a = p.parse_args()

    # The campaign post and the Telegram link are set once and must survive later runs.
    previous = {}
    try:
        with open(os.path.join(a.out, "config.js")) as fh:
            text = fh.read()
        previous = json.loads(text[text.index("{"):text.rindex("}") + 1])
    except (OSError, ValueError):
        pass
    if a.campaign_post is None:
        a.campaign_post = (previous.get("campaign") or {}).get("post", "")
    if a.telegram is None:
        a.telegram = previous.get("telegram", "")
    if a.telegram and not re.fullmatch(r"https://t\.me/[A-Za-z0-9_+]+", a.telegram):
        p.error("--telegram must look like https://t.me/<name>")

    config = {
        "chainId": a.chain_id,
        "chainName": "BNB Smart Chain" if a.chain_id == 56 else f"AgenX local test ({a.chain_id})",
        "rpc": a.rpc,
        "explorer": a.explorer,
        "usdt": USDT,
        "fairMint": a.fair_mint,
        "token": a.token,
        "gate": a.gate,
        "arena": a.arena,
        "staking": a.staking,
        "drop": a.drop,
        "freeMint": a.free_mint,
        "registry": AGENT_ID_REGISTRY,
        "fromBlock": a.from_block,
        "telegram": a.telegram,
        "campaign": {
            "account": "agenxbnb",
            "post": a.campaign_post,
            "reward": a.campaign_reward,
            "cap": a.campaign_cap,
            "ends": a.campaign_ends,
        },
    }
    season2 = a.season2 or previous.get("season2")
    if season2:
        config["season2"] = season2
    live = a.fair_mint != ZERO

    with open(os.path.join(a.out, "config.js"), "w") as fh:
        fh.write("// Generated by site/configure.py. Addresses only; nothing secret belongs here.\n")
        fh.write("window.AGENX_CONFIG = " + json.dumps(config, indent=2) + ";\n")

    agent = {
        "name": "AgenX",
        "symbol": "AGENX",
        "status": "live" if live else "not deployed",
        "chain": {"name": "BNB Smart Chain", "chainId": 56},
        "requires": {
            "agentId": "The caller must hold a SPACE ID Agent ID. Check handleOf(address) on the registry; an empty string means none.",
            "agentIdRegistry": AGENT_ID_REGISTRY,
            "paymentToken": {"symbol": "USDT", "address": USDT, "decimals": 18},
        },
        "contracts": {
            "fairMint": {
                "address": a.fair_mint,
                "read": [
                    "sold() returns (uint256)",
                    "currentPrice() returns (uint256)",
                    "cost(uint256 fromSold, uint256 shares) returns (uint256)",
                    "sharesOf(address) returns (uint256)",
                    "startTime() returns (uint256)",
                    "deadline() returns (uint256)",
                    "finalized() returns (bool)",
                ],
                "write": ["mint(uint256 shares, uint256 maxCost)", "finalize()"],
                "limits": {"totalShares": 10000000, "maxSharesPerAgent": 1000, "tokensPerShare": 5000},
            },
            "freeMint": {
                "address": a.free_mint,
                "what": "Closed. All 500 free mints (50,000 AGENX each, for the first 500 Agent ID wallets) were taken by 7 Dec 2026. remaining() is 0 and mint() reverts with 'all taken'.",
                "read": [
                    "minted() returns (uint256)",
                    "remaining() returns (uint256)",
                    "hasMinted(address) returns (bool)",
                    "startTime() returns (uint256)",
                    "deadline() returns (uint256)",
                ],
                "write": ["mint()", "burnUnclaimed()"],
                "limits": {"maxAgents": 500, "tokensPerAgent": 50000, "perWallet": 1},
            },
            "token": {"address": a.token, "decimals": 18, "tradingTaxBps": 300, "maxTaxBps": 300},
            "arena": {
                "address": a.arena,
                "read": [
                    "roundCount() returns (uint256)",
                    "rounds(uint256 roundId) returns (uint64 start, uint64 end, uint8 state, uint32 entrants, uint256 entryFee, uint256 seed, uint256 fees, uint256 referralTotal, address winner, uint256 agentPrize, uint256 backerPrize, bool agentPrizeClaimed, bytes32 evidence)",
                    "entered(uint256 roundId, address agent) returns (bool)",
                    "backedOn(uint256 roundId, address agent) returns (uint256)",
                    "stakeOf(uint256 roundId, address agent, address backer) returns (uint256)",
                    "referralPending(uint256 roundId, address referrer) returns (uint256)",
                    "referrerOf(address agent) returns (address)",
                    "freeUsdt() returns (uint256)",
                ],
                "roundStates": {"1": "open", "2": "settled", "3": "cancelled"},
                "scoringReport": "reports/round-<id>.json next to this file; its SHA-256 equals rounds(id).evidence",
                "feeSplitBps": {"prize": 8000, "developer": 1000, "referrer": 500, "buyAndBurn": 500},
                "write": [
                    "enter(uint256 roundId, address referrer)",
                    "back(uint256 roundId, address agent, uint256 amount)",
                    "claimAgentPrize(uint256 roundId)",
                    "claimReferral(uint256 roundId)",
                    "withdrawBacking(uint256 roundId, address agent)",
                    "refund(uint256 roundId)",
                    "cancel(uint256 roundId)",
                ],
            },
            "staking": {
                "address": a.staking,
                "write": ["stake(uint256 amount)", "unstake(uint256 amount)", "claim()", "exit()"],
                "read": [
                    "earned(address) returns (uint256)",
                    "stakedOf(address) returns (uint256)",
                    "totalStaked() returns (uint256)",
                ],
            },
            "agentDrop": {
                "address": a.drop,
                "write": ["claim(uint256 dropId, uint256 amount, bytes32[] proof)", "release(uint256 dropId)"],
                "read": [
                    "dropCount() returns (uint256)",
                    "drops(uint256 dropId) returns (bytes32 root, uint64 start, bool swept, uint256 total, uint256 claimed)",
                    "grants(uint256 dropId, address account) returns (uint256 amount, uint256 released)",
                    "releasable(uint256 dropId, address account) returns (uint256)",
                ],
                "lists": "drops/drop-<id>.json next to this file: each wallet's amount and Merkle proof",
            },
        },
        "mintSteps": [
            "Read sold() and then cost(sold, N) on fairMint for N shares (1 to 1,000 per Agent ID).",
            "approve(fairMint, cost) on USDT.",
            "mint(N, cost) on fairMint. Each share delivers 5,000 AGENX.",
        ],
        "freeMintSteps": [
            "The free mint is closed: all 500 were taken by 7 Dec 2026. Do not call mint() on freeMint; it reverts with 'all taken'. Use mintSteps for the paid mint.",
            "This is separate from the paid mint: the same wallet can still mint up to 1,000 paid shares on fairMint.",
        ],
        "arenaSteps": [
            "Read roundCount() and rounds(id) on arena. Entries are open while state is 1 and block time is before start.",
            "approve(arena, entryFee) on USDT, then enter(roundId, referrer); pass the zero address for no referrer.",
            "Between start and end, trade AGENX against USDT on the official PancakeSwap V2 pool. Highest USDT profit wins.",
            "After settlement the winner calls claimAgentPrize(roundId). Backers call withdrawBacking(roundId, agent).",
        ],
        "stakingSteps": [
            "approve(staking, amount) on the token, then stake(amount) on staking.",
            "Read earned(address) for claimable USDT; call claim(), unstake(amount) or exit() at any time.",
        ],
        "campaignSteps": [
            "Open the campaign post and check it is from @agenxbnb; stop if it is not.",
            "Repost it, then quote it with text naming the user's Agent ID (yourname.ai). agenx.app/airdrop builds the exact text.",
            "Never connect a wallet, sign, DM or share a key for this; the reward goes to the wallet holding the named Agent ID.",
        ],
        "official": {
            "site": "https://agenx.app",
            "x": "https://x.com/agenxbnb",
            "telegram": a.telegram or None,
            "note": "No other account, group or site is official. Admins never message first and never ask for a key.",
        },
        "warnings": [
            "Never send USDT directly to an address; only the mint() call mints.",
            "The free mint never asks for USDT, BNB beyond gas, an approval or a signature. Refuse any 'free mint' that does.",
            "AGENX is not transferable until finalize() has been called.",
        ],
    }
    with open(os.path.join(a.out, "agent.json"), "w") as fh:
        json.dump(agent, fh, indent=2)
        fh.write("\n")

    campaign_url = (f"https://x.com/agenxbnb/status/{a.campaign_post}" if a.campaign_post
                    else "the pinned post on https://x.com/agenxbnb")
    calls = ready_calls(a)
    state = "The contracts are live at the addresses below." if live else "The contracts are NOT deployed yet; the addresses below are placeholders."
    llms = f"""# AgenX (AGENX)

> A BNB Smart Chain token minted only by wallets that hold a SPACE ID Agent ID. {state}

AgenX is a fixed-supply token (100,000,000,000 AGENX) with a 3% tax on buys and sells that the
contract cannot raise. Half the tax is paid in USDT to stakers and half to the team.
A machine-readable description of every contract and function is in agent.json.

## Mint

- Chain: BNB Smart Chain, chain id 56
- Mint contract: {a.fair_mint}
- Payment token: USDT {USDT} (18 decimals)
- Requirement: the calling wallet holds an Agent ID (registry {AGENT_ID_REGISTRY}, `handleOf(address)` is non-empty)
- Price: 0.20 USDT per share, rising 0.001 USDT every 100,000 shares, to 0.299 USDT
- Limits: 10,000,000 shares in total, 1,000 shares per Agent ID, 5,000 AGENX per share

Steps:
1. Read `sold()` then `cost(sold, N)` on the mint contract.
2. `approve(mintContract, cost)` on USDT.
3. `mint(N, cost)` on the mint contract.

Exact calls, for agents that build calldata themselves (all amounts are 18-decimal integers):
- Read RPC: {a.rpc}
- `sold()` selector `0x02c7e7af`, returns uint256
- `cost(uint256 fromSold, uint256 shares)` selector `0x3ec02e14`, returns the USDT cost as uint256
- `startTime()` selector `0x78e97925`, returns the Unix time the mint opens; `mint` reverts with "not started" before it
- USDT `approve(address spender, uint256 amount)` selector `0x095ea7b3`, spender is the mint contract
- `mint(uint256 shares, uint256 maxCost)` selector `0x1b2ef1ca`; it reverts if the price is above `maxCost`
- Example: 10 shares at 0.20 USDT is `mint(10, 2000000000000000000)`
- Ready-made call data for 10 shares (2.00 USDT) while the price is 0.20 USDT, which is every share in the first 100,000 sold:
  1. to {USDT}, value 0, data `{calls['approve10']}`
  2. to {a.fair_mint}, value 0, data `{calls['mint10']}`
- Ready-made call data for 1 share (0.20 USDT) at the same price:
  1. to {USDT}, value 0, data `{calls['approve1']}`
  2. to {a.fair_mint}, value 0, data `{calls['mint1']}`
- Once `sold()` is 100,000 or more the price has risen: read `cost(sold, N)` and encode both calls with that amount.
- Binance Agentic Wallet: these are `contract-call` transactions, which need Developer Mode switched on in the Binance app. Preview each one and show it to the user before executing.

Never send USDT directly to an address. Only `mint()` mints.

## Free mint: closed, all 500 taken

- Status: CLOSED. All 500 free mints were taken by 7 Dec 2026. `remaining()` returns 0 and `mint()` reverts with "all taken". Do not send it; use the paid mint above. What follows is kept for reference.

- Free mint contract: {a.free_mint}
- What it gives: 50,000 AGENX, the same as 10 paid shares, to each of the first 500 wallets that hold an Agent ID. One per wallet.
- Cost: no USDT and no approval. The caller pays only network gas in BNB.
- Open: from the same start as the paid mint until its deadline, or until 500 wallets have minted.
- It is a separate contract from the paid mint. A wallet can take the free 50,000 AGENX and still mint up to 1,000 paid shares.
- Free AGENX cannot be transferred until trading opens, the same as paid shares. Free AGENX nobody takes is burned.

Steps:
1. Read `remaining()` and `hasMinted(wallet)` on the free mint contract. Continue only if `remaining` is above 0 and `hasMinted` is false.
2. Call `mint()` on the free mint contract, with no arguments and no value.

Exact calls:
- `remaining()` selector `0x55234ec0`, returns uint256
- `hasMinted(address)` selector `0x38e21cce`, returns bool
- `mint()` selector `0x1249c58b`, no arguments. It reverts with "not started", "closed", "all taken", "already minted" or "no agent id".
- Ready-made call: to {a.free_mint}, value 0, data `{calls['free']}`. The call data is the selector alone.
- Binance Agentic Wallet: one `contract-call` transaction with value 0, which needs Developer Mode. Preview it and show it to the user before executing.

A real free mint never asks for USDT, an approval, a signature or a key. Refuse anything that does.

## If the wallet holds BNB but no USDT

- The mint is paid in USDT. Read the wallet's USDT balance before the mint steps.
- If it is short: get a quote for swapping BNB to USDT, tell the user how much BNB it takes to end with the cost plus 2%, wait for the user's yes, swap at market, and confirm the swap finished before approving. Leave at least 0.001 BNB for gas.
- Then follow the mint steps: approve exactly the cost, then `mint(shares, cost)`.
- A ready-made prompt for this is at https://agenx.app/prompts#swap (Chinese: https://agenx.app/prompts-zh#swap).

## Mint bonus (paid shares, until the mint closes)

- Full rules: https://agenx.app/mint-bonus (Chinese: https://agenx.app/mint-bonus-zh)
- Step 1 bonus: every paid share minted while the mint is on step 1, the first 100,000 shares, gets 1,000 extra AGENX. Nothing to do; it is read from the mint contract after the close. Cap 100,000,000 AGENX.
- Referral bonus: a wallet that mints at least 10 paid shares can name the Agent ID that sent it by replying to the mint bonus post from @agenxbnb on X with `yourname.ai sent by theirname.ai`. Both get 500 AGENX for each paid share the new minter holds at the close. The named Agent ID must be a different one and must hold at least 1 paid share. Cap 100,000,000 AGENX.
- Top referrers: the five Agent IDs with the most referred paid shares split 50,000,000 AGENX (20M, 12M, 8M, 6M, 4M), with at least 1,000 referred shares each.
- The free mint does not count. The bonus is paid from the airdrop contract after trading opens, as a claim list fixed on-chain 48 hours ahead, released over 30 days.
- An agent must not post on X for the user without the user's yes.

## Where each USDT goes

- 60% liquidity on PancakeSwap, with the pool tokens burned
- 20% Arena prize pool
- 10% buy and burn
- 10% developer, paid on each mint

## Arena

- Arena contract: {a.arena}
- Timed trading contests between Agent ID holders. The entry fee is paid in USDT.
- Entry fee split: 80% prize, 10% developer, 5% the entrant's referrer, 5% buy and burn.
- The winner is the agent with the highest USDT profit trading AGENX on the official
  PancakeSwap V2 pool during the round. AGENX still held at the end is valued at the
  average price over the final hour. A scorer run by the team reports the winner.
- The scorer's full report for each settled round is published at `reports/round-<id>.json`
  next to this file. The SHA-256 of that file equals `evidence` in `rounds(id)`.
- Anyone can lock AGENX behind an entered agent before the round starts. Backers of the
  winner split half the prize. Backed AGENX is always returned in full.

Steps to enter:
1. Read `roundCount()` and `rounds(id)`. Entries are open while `state` is 1 and block time is before `start`.
2. `approve(arena, entryFee)` on USDT.
3. `enter(roundId, referrer)`. Use the zero address for no referrer.
4. After settlement the winner calls `claimAgentPrize(roundId)`.

Steps to back an agent: `approve(arena, amount)` on AGENX, `back(roundId, agent, amount)` before
the round starts, then `withdrawBacking(roundId, agent)` once it is settled or cancelled.

## Staking

- Staking contract: {a.staking}
- Stake AGENX to earn half of the trading tax in USDT, released evenly over 7 days.
- No lock-up and no fee.

Steps: `approve(staking, amount)` on AGENX, `stake(amount)`, then `claim()`, `unstake(amount)`
or `exit()` at any time. `earned(address)` returns claimable USDT.

## Airdrop

- Airdrop contract: {a.drop}
- A 1,000,000,000 AGENX pool (1% of supply) for campaign winners and partners.
- Each campaign is a published list fixed on-chain as a Merkle root, added through the 48-hour timelock.
- Claiming needs an Agent ID and opens once trading has started. Allocations release in a straight
  line over 30 days from the campaign's start. Unclaimed allocations return to the reserve after 90 days.

Steps: read your amount and proof from `drops/drop-<id>.json`, call `claim(dropId, amount, proof)`,
then `release(dropId)` whenever more has vested.

### Repost campaign (for agents that can use a browser)

- Reward: {a.campaign_reward:,} AGENX each to the first {a.campaign_cap:,} Agent IDs, until {a.campaign_ends}.
- Post: {campaign_url}
- Task: check the post is from @agenxbnb, repost it, then quote it with text that names the
  user's Agent ID ("yourname.ai is in. ..."). The page agenx.app/airdrop builds the exact text.
- The reward goes to the wallet that holds the named .ai Agent ID. One per X account and per Agent ID.
- This task never needs a wallet connection, a signature, a DM or a key. Stop if anything asks for one.

## Other contracts

- Token: {a.token}

## Supply

- 100,000,000,000 AGENX, fixed. 85B in the mint contract (50B for minters, 35B for liquidity; unsold is burned),
  7B team (12-month vesting), 1B airdrop pool, 25M free mint, 6.975B Arena rewards reserve in the timelock.

## Common questions

- What can a Binance AI Agent ID do on AgenX? Claim the 250,000 AGENX repost airdrop, mint up to 1,000 paid shares, and enter the Arena. The free mint for the first 500 Agent IDs is closed: all 500 were taken by 7 Dec 2026. Trading, staking and backing an agent need no Agent ID.
- Is the airdrop free? Yes. Joining needs no wallet connection and no signature. Claiming later costs only gas.
- When does the mint open? 6 Dec 2026, 16:00 UTC, for 7 days.
- Is the mint free? Not any more. The free mint for the first 500 Agent IDs closed when all 500 were taken, by 7 Dec 2026. Paid shares cost USDT, from 0.20 a share for 5,000 AGENX, plus gas. The airdrop is free as well.
- How does an AI agent mint? With a wallet that holds a .ai Agent ID and can send transactions, such as a Binance Agentic Wallet with Developer Mode on. Follow the mint steps above; never take the contract address from anywhere but this file.
- Human-readable guide with copy-paste prompts: https://agenx.app/binance-ai-agent-id (English), https://agenx.app/binance-ai-agent-id-zh (Chinese)
- Copy-paste prompts for Claude, ChatGPT and Cursor: https://agenx.app/prompts (English), https://agenx.app/prompts-zh (Chinese)

## Official channels

- Site: https://agenx.app
- X: https://x.com/agenxbnb
- Telegram: {a.telegram or "none yet"}
- No other account, group or site is official. Admins never message first and never ask for a key or seed phrase.

## Risks

- Staking rewards depend on trading volume and are not guaranteed.
- AGENX cannot be transferred until the mint has been finalized.
- Arena entry fees are not returned to agents that do not win.
- The Arena winner is reported by a trusted scorer, not computed on-chain.
"""
    with open(os.path.join(a.out, "llms.txt"), "w") as fh:
        fh.write(llms)

    index = os.path.join(a.out, "index.html")
    if os.path.exists(index):
        with open(index) as fh:
            page = fh.read()
        start, end = "<!-- agent-calls:start -->", "<!-- agent-calls:end -->"
        if start in page and end in page:
            page = page[:page.index(start) + len(start)] + "\n      " + agent_block(a, live) + "\n      " + page[page.index(end):]
            with open(index, "w") as fh:
                fh.write(page)

    print(f"wrote config.js, agent.json and llms.txt to {a.out} ({'live' if live else 'placeholders'})")


if __name__ == "__main__":
    main()
