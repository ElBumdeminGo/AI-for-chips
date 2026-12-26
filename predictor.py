"""A PC-stride baseline and a bounded online predictor for nonuniform strides."""

from collections import deque
from typing import NamedTuple


class Entry(NamedTuple):
    pc: int
    delta: int
    offset: int
    confidence: int


class DeltaTable:
    """Direct-mapped table. One transition is learned per training event."""

    def __init__(self):
        self.rows: list[Entry | None] = [None] * 256

    @staticmethod
    def index(pc, delta):
        return (pc & 255) ^ (delta & 127)

    def lookup(self, pc, delta):
        row = self.rows[self.index(pc, delta)]
        if row and row.pc == pc and row.delta == delta and row.confidence >= 2:
            return row.offset
        return 0

    def train(self, pc, delta, offset):
        i = self.index(pc, delta)
        row = self.rows[i]
        confidence = 1
        if row and row[:3] == (pc, delta, offset):
            confidence = min(3, row.confidence + 1)
        self.rows[i] = Entry(pc, delta, offset, confidence)


def short_offset(x):
    """Zero encodes no useful displacement within the 7-bit design range."""
    return x if -63 <= x <= 63 else 0


class Predictor:
    """Each call sees only the current and earlier demand accesses."""

    def __init__(self, policy, distance=4):
        if policy not in ("off", "stride", "adaptive"):
            raise ValueError("unknown policy")
        if not isinstance(distance, int) or not 1 <= distance <= 16:
            raise ValueError("distance must be an integer in [1, 16]")
        self.policy = policy
        self.distance = distance
        self.table = DeltaTable() if policy == "adaptive" else None
        self.streams = [None] * 64

    def observe(self, byte_pc: int, line: int) -> int | None:
        if self.policy == "off":
            return None

        pc = (byte_pc >> 2) & 0xFFFF
        slot = pc & 63
        stream = self.streams[slot]
        if stream is None or stream[0] != pc:
            stream = (pc, deque(maxlen=self.distance if self.table else 1))
            self.streams[slot] = stream
        history = stream[1]
        previous, prev_delta = history[-1] if history else (line, 0)
        delta = short_offset(line - previous)
        # The baseline needs two matching nonzero steps at this PC.
        offset = self.distance * delta if delta == prev_delta else 0
        if self.table:
            # Read before training, including when train and lookup alias.
            learned = self.table.lookup(pc, delta) if delta else 0
            if len(history) == self.distance:
                old_line, old_delta = history[0]
                if old_delta:
                    self.table.train(pc, old_delta, short_offset(line - old_line))
            offset = learned or offset
        history.append((line, delta))
        target = line + offset
        # One candidate at most. A 4 KiB page contains 64 lines of 64 bytes.
        if offset and (target >> 6) == (line >> 6):
            return target
        return None
