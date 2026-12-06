"""Unit tests for the keeper's arithmetic. Run: cd keeper && python3 -m unittest test_keeper"""

import unittest

from keeper import TOPIC_PROCESSED, decide, paid_out, plan

E18 = 10**18


def state(**over):
    base = {
        "balance": 10_000 * E18,
        "reserve_token": 350_000_000 * E18,
        "reserve_usdt": 1_500_000 * E18,
        "swap_fee_bps": 25,
        "max_batch_bps": 50,
        "cooldown": 600,
        "last_run": 1_000,
        "now": 2_000,
    }
    return {**base, **over}


class Plan(unittest.TestCase):
    def test_matches_contract_formula(self):
        amount_in, quote, min_out = plan(10_000 * E18, 350_000_000 * E18, 1_500_000 * E18, 25, 50, 100)
        self.assertEqual(amount_in, 10_000 * E18)
        in_after_fee = amount_in * 9_975
        self.assertEqual(quote, in_after_fee * 1_500_000 * E18 // (350_000_000 * E18 * 10_000 + in_after_fee))
        self.assertEqual(min_out, quote * 99 // 100)

    def test_caps_at_half_a_percent_of_the_pool(self):
        amount_in, _, _ = plan(900_000_000 * E18, 350_000_000 * E18, 1_500_000 * E18, 25, 50, 100)
        self.assertEqual(amount_in, 1_750_000 * E18)

    def test_nothing_to_sell(self):
        self.assertIsNone(plan(0, 350_000_000 * E18, 1_500_000 * E18, 25, 50, 100))
        self.assertIsNone(plan(10 * E18, 0, 0, 25, 50, 100))

    def test_min_out_is_never_zero(self):
        _, quote, min_out = plan(1_000, 10**6, 10**6, 25, 50, 1000)
        self.assertGreater(quote, 0)
        self.assertGreaterEqual(min_out, 1)


class Decide(unittest.TestCase):
    def test_sells_when_due(self):
        action = decide(state(), 100, 5 * E18)
        self.assertEqual(action[0], "sell")
        self.assertEqual(action[1], 10_000 * E18)

    def test_waits_for_cooldown(self):
        self.assertEqual(decide(state(now=1_400), 100, 5 * E18), ("wait", 200, "cooldown"))

    def test_runs_at_the_exact_cooldown_second(self):
        self.assertEqual(decide(state(now=1_600), 100, 5 * E18)[0], "sell")

    def test_skips_dust(self):
        action = decide(state(balance=100 * E18), 100, 5 * E18)
        self.assertEqual(action[0], "wait")
        self.assertIsNone(action[1])

    def test_empty_router(self):
        self.assertEqual(decide(state(balance=0), 100, 5 * E18), ("wait", None, "nothing to sell"))


class PaidOut(unittest.TestCase):
    def test_reads_the_processed_event(self):
        router = "0x" + "fe" * 20
        data = "0x" + "".join(format(v, "064x") for v in (500, 40, 20, 20))
        receipt = {"logs": [{"address": router, "topics": ["0x" + "11" * 32], "data": data}, {"address": router.upper().replace("0X", "0x"), "topics": [TOPIC_PROCESSED], "data": data}]}
        self.assertEqual(paid_out(receipt, router), (500, 40, 20, 20))
        self.assertIsNone(paid_out({"logs": []}, router))


if __name__ == "__main__":
    unittest.main()
