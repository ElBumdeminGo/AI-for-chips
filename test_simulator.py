"""Run with python -m unittest -v."""

import tempfile
import unittest
from pathlib import Path

from experiment import report
from predictor import DeltaTable, Predictor
from simulator import Config, simulate
from workloads import Access, load_trace, suite


def lines(*indices, gap=1, dependent=False):
    return [Access(4, i * 64, gap, dependent) for i in indices]


class PredictorTests(unittest.TestCase):
    def test_confidence_and_alias_replacement(self):
        table = DeltaTable()
        for i in range(6):
            table.train(0x1234, -3, -63)
            self.assertEqual(table.lookup(0x1234, -3), -63 if i else 0)
        self.assertEqual(table.rows[0x49].confidence, 3)
        table.train(0x2234, -3, 10)
        self.assertEqual(table.lookup(0x1234, -3), 0)
        self.assertEqual(table.lookup(0x2234, -3), 0)
        table.train(0x2234, -3, 10)
        self.assertEqual(table.lookup(0x2234, -3), 10)
        table.train(0x2234, -3, 1)
        self.assertEqual(table.lookup(0x2234, -3), 0)

    def test_stride_and_page_boundaries(self):
        for policy in ("adaptive", "stride"):
            f = Predictor(policy, 2)
            self.assertEqual([f.observe(0, i) for i in (59, 60, 61, 62, 63)],
                             [None, None, 63, None, None])
            self.assertEqual([f.observe(4, i) for i in (4, 3, 2, 1, 0)],
                             [None, None, 0, None, None])

    def test_no_lookahead_or_early_training(self):
        seq = [0, 1, 4, 5, 8, 9, 12, 13, 16, 17, 20]
        model = Predictor("adaptive", 4)
        self.assertEqual([model.observe(0, i) for i in seq], [None] * 9 + [25, 28])
        base = Predictor("stride", 4)
        self.assertTrue(all(base.observe(0, i) is None for i in seq))

    def test_pc_history_is_tagged(self):
        p = Predictor("stride", 1)
        self.assertEqual([p.observe(pc, i) for pc, i in [(0, 0), (0, 1), (256, 2)]],
                         [None] * 3)


class TimingTests(unittest.TestCase):
    def test_fill_merge_and_cache_hit(self):
        stats = simulate(lines(0, 0, 0, gap=50), "off")
        self.assertEqual((stats.cycles, stats.transfers, stats.hits), (104, 1, 1))

    def test_serialization_and_bus(self):
        trace = lines(0, 1, 2)
        self.assertEqual(simulate(trace, "off").cycles, 108)
        self.assertEqual(simulate(trace, "off", Config(window=1)).cycles, 300)
        self.assertEqual(simulate(lines(0, 1, 2, dependent=True), "off").cycles, 300)
        self.assertEqual(simulate(trace, "off", Config(slots=2)).cycles, 200)

    def test_set_lru(self):
        stats = simulate(lines(0, 2, 0, 4, 2, gap=101), "off", Config(sets=2, ways=2))
        self.assertEqual((stats.hits, stats.transfers), (1, 4))

    def test_useful_late_and_repeated_demand(self):
        late = simulate(lines(0, 1, 2, 3, 3, gap=5), "stride", Config(distance=1))
        self.assertEqual((late.late, late.timely, late.demand_fills), (1, 0, 3))
        ready = simulate(lines(0, 1, 2, 3, 3, gap=120), "stride", Config(distance=1))
        self.assertEqual((ready.timely, ready.late, ready.hits), (1, 0, 2))

    def test_demand_slot_reservation(self):
        limited = simulate(lines(0, 1, 2, 3), "stride", Config(distance=1, slots=2))
        self.assertGreater(limited.dropped, 0)
        self.assertEqual(limited.prefetches, 0)

    def test_counts_and_bounds(self):
        for trace in suite(512).values():
            for policy in ("off", "stride", "adaptive"):
                r = simulate(trace, policy)
                self.assertEqual(r.loads, 512)
                self.assertGreaterEqual(r.cycles, sum(a.gap for a in trace[:-1]) + 4)
                self.assertLessEqual(r.timely + r.late, r.prefetches)
                self.assertLessEqual(r.timely, r.hits)
                self.assertLessEqual(r.hits + r.demand_fills + r.late, r.loads)

    def test_bad_inputs(self):
        for kwargs in ({"miss": 4}, {"sets": 0}, {"slots": 1}, {"distance": 17}):
            with self.assertRaises(ValueError):
                Config(**kwargs)
        with self.assertRaises(ValueError):
            simulate([], "off")
        with self.assertRaises(ValueError):
            simulate(lines(0), "invalid")


class ExperimentTests(unittest.TestCase):
    def test_csv(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "trace.csv"
            header = "pc,address,gap,dependent\n"
            path.write_text(header + "0x04,0x40,2,1\n", encoding="utf8")
            self.assertEqual(load_trace(path), [Access(4, 64, 2, True)])
            for row in ("", "3,0,2,0", "0,0,0,0", "0,0,1,2", "0,0,1",
                        "4,-1,1,0", "4,0x1000000000000,1,0"):
                path.write_text(header + row, encoding="utf8")
                with self.assertRaises(ValueError):
                    load_trace(path)

    def test_reproducible_report(self):
        a = report(suite(512, 7), Config())
        b = report(suite(512, 7), Config())
        self.assertEqual(a, b)
        self.assertEqual(len(a[1]), 24)
        self.assertNotEqual(suite(128, 1)["chase"], suite(128, 2)["chase"])

    def test_equal_throughput_misses_goal(self):
        text, _ = report({"one": lines(0)}, Config())
        self.assertIn("**+0.00%**", text)
        self.assertIn("**missed**", text)


if __name__ == "__main__":
    unittest.main()
