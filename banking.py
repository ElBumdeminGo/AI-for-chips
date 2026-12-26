"""Count serialized scratchpad read rounds in synthetic 16-lane groups."""

from collections import Counter
from random import Random
import unittest

BANKS = LANES = 16
WORDS = BANKS * 256


def physical_word(word: int, swizzle: bool) -> int:
    """Return row * 16 + bank. One allocation uses a single layout."""
    if not isinstance(word, int) or not 0 <= word < WORDS:
        raise ValueError("expected a word index in 0..4095")
    if not swizzle:
        return word
    folded = (word >> 8) ^ ((word >> 4) & 15)
    mask = ((folded << 1) & 15) ^ (3 if folded >= 8 else 0)
    return word ^ mask


def rounds(group, swizzle: bool) -> int:
    """One word per bank per round. Broadcast identical reads within a group."""
    if len(group) != LANES:
        raise ValueError("expected 16 lane requests")
    locations = {physical_word(word, swizzle) for word in group}
    counts = Counter(location % BANKS for location in locations)
    return max(counts.values())


def compare(groups):
    """Return totals and group counts for two fixed layouts on identical reads."""
    linear = mixed = better = equal = worse = 0
    for group in groups:
        a, b = rounds(group, False), rounds(group, True)
        linear += a
        mixed += b
        better += a > b
        equal += a == b
        worse += a < b
    return linear, mixed, better, equal, worse


def strided(stride, starts):
    return ([start + stride*i for i in range(LANES)] for start in starts)


def patterns():
    lanes = range(LANES)
    yield "Aligned rows", (range(i, i + 16) for i in range(0, WORDS, 16))
    yield "Tile columns", ([base + 16*i + col for i in lanes]
                           for base in range(0, WORDS, 256) for col in lanes)
    yield "Stride 256", ([base + 256*i for i in lanes] for base in range(256))
    yield "Main diagonal", ([base + 17*i for i in lanes] for base in range(0, WORDS, 256))
    yield "Anti-diagonal", ([base + 15 + 15*i for i in lanes] for base in range(0, WORDS, 256))
    yield "Broadcast", ([i] * LANES for i in range(0, WORDS, 16))
    yield "Stride 18", [[18*i for i in lanes]]
    # A fixed column permutation that exactly cancels this swizzle in tile zero.
    cols = (0, 2, 4, 6, 8, 10, 12, 14, 3, 1, 7, 5, 11, 9, 15, 13)
    yield "Adversarial", [[16*i + col for i, col in enumerate(cols)]]
    rng = Random(9030)
    yield "Random gather", ([int(rng.random() * WORDS) for _ in lanes] for _ in range(4096))
    yield "Stride sweep", (group for stride in range(1, 273)
                           for group in strided(stride, lanes))


def profiled_sweep():
    """Choose one mode per fixed-stride allocation using disjoint prior reads."""
    enabled = linear = xor = selected = 0
    for stride in range(1, 273):
        prior_linear, prior_xor, *_ = compare(strided(stride, range(8)))
        use_xor = prior_xor < prior_linear
        a, b, *_ = compare(strided(stride, range(8, 16)))
        enabled += use_xor
        linear += a
        xor += b
        selected += b if use_xor else a
    return enabled, linear, xor, selected


def report():
    print("Synthetic read rounds only. Fewer rounds is better.")
    print("| Pattern | Linear | XOR | Fewer | Same | More |")
    print("|:--|--:|--:|--:|--:|--:|")
    for name, groups in patterns():
        print("|", name, "|", " | ".join(f"{n:,}" for n in compare(groups)), "|")
    enabled, linear, xor, selected = profiled_sweep()
    print(f"\nHeld-out offsets 8..15, XOR enabled for {enabled}/272 strides.")
    print(f"Linear {linear:,} rounds, XOR {xor:,} rounds, profiled {selected:,} rounds.")


class BankingTests(unittest.TestCase):
    def test_bijection_and_inverse(self):
        words = set(range(WORDS))
        for mode in (False, True):
            self.assertEqual({physical_word(w, mode) for w in words}, words)
            for w in words:
                addr = physical_word(w, mode)
                self.assertEqual(addr // BANKS, w // BANKS)
                self.assertEqual(physical_word(addr, mode), w)
                self.assertEqual(physical_word(w, False), w)

    def test_broadcast_and_partial_duplicates(self):
        for mode in (False, True):
            self.assertEqual(rounds([4095]*16, mode), 1)
        self.assertEqual(rounds([0, 16, 1, 1]*4, False), 2)
        self.assertEqual(rounds([0, 16, 1, 1]*4, True), 1)

    def test_alignment_and_collisions(self):
        self.assertEqual(compare([range(16)]), (1, 1, 0, 1, 0))
        self.assertEqual(compare([range(0, 256, 16)]), (16, 1, 1, 0, 0))
        self.assertEqual(compare([range(0, 272, 17)]), (1, 1, 0, 1, 0))
        self.assertEqual(compare(strided(18, [0])), (2, 8, 0, 0, 1))
        self.assertEqual(compare(dict(patterns())["Adversarial"]), (1, 16, 0, 0, 1))

    def test_profiled_sweep(self):
        self.assertEqual(profiled_sweep(), (57, 6528, 6559, 3916))

    def test_invalid_input(self):
        for bad in ([-1]*16, [WORDS]*16, [0]*15, [0]*17):
            with self.assertRaises(ValueError):
                rounds(bad, True)


if __name__ == "__main__":
    report()
