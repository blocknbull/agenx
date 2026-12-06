"""Unit tests for the scoring rule. Run: python3 -m unittest discover scorer"""

import unittest
from fractions import Fraction

from score import min_burn_out, score_round

PAIR = "0x" + "aa" * 20
ROUTER = "0x" + "fe" * 20
A = "0x" + "01" * 20
B = "0x" + "02" * 20
C = "0x" + "03" * 20
HELPER = "0x" + "99" * 20
E18 = 10**18
PRICE = Fraction(4, 1000)  # 0.004 USDT per token


def usdt(tx, src, dst, amount):
    return {"tx": tx, "token": "usdt", "src": src, "dst": dst, "value": int(amount * E18)}


def agenx(tx, src, dst, amount):
    return {"tx": tx, "token": "agenx", "src": src, "dst": dst, "value": int(amount * E18)}


def buy(tx, agent, usdt_amount, tokens):
    return [usdt(tx, agent, PAIR, usdt_amount), agenx(tx, PAIR, agent, tokens)]


def sell(tx, agent, tokens, usdt_amount):
    net, tax = tokens * 97 // 100, tokens * 3 // 100
    return [agenx(tx, agent, PAIR, net), agenx(tx, agent, ROUTER, tax), usdt(tx, PAIR, agent, usdt_amount)]


def pnl(results, agent):
    return next(r["pnl"] for r in results if r["agent"] == agent) / E18


class ScoreRound(unittest.TestCase):
    def test_round_trip_profit(self):
        legs = buy("t1", A, 100, 25_000) + sell("t2", A, 25_000, 130)
        results, winner = score_round([A, B], legs, PAIR, ROUTER, PRICE)
        self.assertEqual(pnl(results, A), 30)
        self.assertEqual(winner, A)

    def test_open_position_is_marked_at_end_price(self):
        legs = buy("t1", A, 100, 30_000)  # 30,000 tokens worth 120 at the end price
        results, _ = score_round([A], legs, PAIR, ROUTER, PRICE)
        self.assertEqual(pnl(results, A), 20)

    def test_sell_counts_tax_leg_as_sold(self):
        legs = buy("t1", A, 100, 10_000) + sell("t2", A, 10_000, 90)
        results, _ = score_round([A], legs, PAIR, ROUTER, PRICE)
        r = results[0]
        self.assertEqual(r["sold"], 10_000 * E18)
        self.assertEqual(pnl(results, A), -10)

    def test_tokens_from_helper_contract_are_not_free_profit(self):
        # A helper pays the pool; the agent only receives tokens. Must not score.
        legs = [usdt("t1", HELPER, PAIR, 100), agenx("t1", PAIR, A, 25_000)]
        legs += buy("t2", B, 10, 2_600)  # B makes a small honest profit
        results, winner = score_round([A, B], legs, PAIR, ROUTER, PRICE)
        self.assertEqual(pnl(results, A), 0)
        self.assertEqual(results[0]["trades"], 0)
        self.assertEqual(results[0]["ignored_legs"], 1)
        self.assertEqual(winner, B)

    def test_usdt_received_without_selling_is_ignored(self):
        legs = [usdt("t1", PAIR, A, 500)]
        results, winner = score_round([A], legs, PAIR, ROUTER, PRICE)
        self.assertEqual(pnl(results, A), 0)
        self.assertIsNone(winner)

    def test_transfers_between_wallets_are_ignored(self):
        legs = [agenx("t1", B, A, 1_000_000), usdt("t2", B, A, 1_000)]
        results, winner = score_round([A, B], legs, PAIR, ROUTER, PRICE)
        self.assertEqual(pnl(results, A), 0)
        self.assertIsNone(winner)

    def test_highest_pnl_wins(self):
        legs = buy("t1", A, 100, 25_000) + sell("t2", A, 25_000, 110)
        legs += buy("t3", B, 100, 25_000) + sell("t4", B, 25_000, 150)
        legs += buy("t5", C, 100, 25_000) + sell("t6", C, 25_000, 60)
        results, winner = score_round([A, B, C], legs, PAIR, ROUTER, PRICE)
        self.assertEqual(winner, B)
        self.assertEqual([pnl(results, x) for x in (A, B, C)], [10, 50, -40])

    def test_a_loss_still_beats_not_trading(self):
        legs = buy("t1", B, 100, 25_000) + sell("t2", B, 25_000, 95)
        _, winner = score_round([A, B], legs, PAIR, ROUTER, PRICE)
        self.assertEqual(winner, B)

    def test_tie_goes_to_earlier_entrant(self):
        legs = buy("t1", B, 100, 25_000) + sell("t2", B, 25_000, 120)
        legs += buy("t3", A, 100, 25_000) + sell("t4", A, 25_000, 120)
        _, winner = score_round([A, B], legs, PAIR, ROUTER, PRICE)
        self.assertEqual(winner, A)
        _, winner = score_round([B, A], legs, PAIR, ROUTER, PRICE)
        self.assertEqual(winner, B)

    def test_nobody_traded_means_no_winner(self):
        results, winner = score_round([A, B], [], PAIR, ROUTER, PRICE)
        self.assertIsNone(winner)
        self.assertEqual(len(results), 2)

    def test_non_entrants_are_ignored(self):
        legs = buy("t1", C, 1, 1_000_000)
        results, winner = score_round([A, B], legs, PAIR, ROUTER, PRICE)
        self.assertIsNone(winner)
        self.assertEqual([r["trades"] for r in results], [0, 0])

    def test_buy_and_sell_in_one_transaction_both_count(self):
        legs = buy("t1", A, 100, 25_000) + sell("t1", A, 25_000, 99)
        results, _ = score_round([A], legs, PAIR, ROUTER, PRICE)
        self.assertEqual(results[0]["trades"], 2)
        self.assertEqual(pnl(results, A), -1)


class MinBurnOut(unittest.TestCase):
    def test_matches_pool_formula_with_slippage(self):
        fees = 300 * E18  # 5% -> 15 USDT buys
        r_token, r_usdt = 1_000_000 * E18, 4_000 * E18
        usdt_in = 15 * E18
        quote = usdt_in * 9975 * r_token // (r_usdt * 10_000 + usdt_in * 9975)
        self.assertEqual(min_burn_out(fees, r_token, r_usdt, 25), quote * 95 // 100)

    def test_zero_fees(self):
        self.assertEqual(min_burn_out(0, 10**24, 10**21, 25), 0)


if __name__ == "__main__":
    unittest.main()
