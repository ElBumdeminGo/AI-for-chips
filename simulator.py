"""Event-driven read-only cache model. All times are integer model cycles."""

from collections import OrderedDict, deque
from dataclasses import dataclass
from heapq import heappop, heappush
from typing import Iterable

from predictor import Predictor
from workloads import Access


@dataclass(frozen=True)
class Config:
    sets: int = 64
    ways: int = 8
    hit: int = 4
    miss: int = 100
    interval: int = 4
    slots: int = 12
    window: int = 4
    distance: int = 4

    def __post_init__(self):
        if any(type(x) is not int or x < 1 for x in vars(self).values()):
            raise ValueError("model parameters must be positive integers")
        if self.miss <= self.hit or self.slots < 2 or self.distance > 16:
            raise ValueError("require miss > hit, slots >= 2 and distance <= 16")


@dataclass
class Stats:
    loads: int = 0
    cycles: int = 0
    hits: int = 0
    demand_fills: int = 0
    prefetches: int = 0
    timely: int = 0
    late: int = 0
    dropped: int = 0

    @property
    def transfers(self):
        return self.demand_fills + self.prefetches


FILL, PREDICTION = 0, 1


class Memory:
    def __init__(self, cfg: Config):
        self.cfg = cfg
        self.stats = Stats()
        # Values are True until a speculative line sees its first demand.
        self.cache = [OrderedDict() for _ in range(cfg.sets)]
        self.pending = {}  # line -> (completion cycle, still speculative)
        self.events = []   # fills precede predictions on simultaneous events
        self.bus_free = 0

    def _request(self, time, line, speculative):
        start = max(time, self.bus_free)
        self.bus_free = start + self.cfg.interval
        done = start + self.cfg.miss
        self.pending[line] = (done, speculative)
        heappush(self.events, (done, FILL, line))
        if speculative:
            self.stats.prefetches += 1
        else:
            self.stats.demand_fills += 1
        return done

    def advance(self, until):
        while self.events and self.events[0][0] <= until:
            time, kind, line = heappop(self.events)
            ways = self.cache[line % self.cfg.sets]
            if kind == FILL:
                _, ways[line] = self.pending.pop(line)
                if len(ways) > self.cfg.ways:
                    ways.popitem(last=False)
            elif (line in ways or line in self.pending
                  or len(self.pending) >= self.cfg.slots - 1):
                # Suppress duplicates. Reserve at least one slot for demand.
                self.stats.dropped += 1
            else:
                self._request(time, line, True)

    def demand(self, time, line):
        self.stats.loads += 1
        ways = self.cache[line % self.cfg.sets]
        self.advance(time)
        while (line not in ways and line not in self.pending
               and len(self.pending) >= self.cfg.slots):
            time = min(t for t, _ in self.pending.values())
            self.advance(time)
        if line in ways:
            self.stats.hits += 1
            self.stats.timely += int(ways[line])
            ways[line] = False
            ways.move_to_end(line)
            done = time + self.cfg.hit
        elif line in self.pending:
            ready, speculative = self.pending[line]
            self.stats.late += int(speculative)
            self.pending[line] = (ready, False)
            done = max(ready, time + self.cfg.hit)
        else:
            done = self._request(time, line, False)
        return time, done


def simulate(trace: Iterable[Access], policy: str, cfg=Config()) -> Stats:
    predictor = Predictor(policy, cfg.distance)
    memory = Memory(cfg)
    # Charge an extra pipeline stage for the correlation lookup.
    delay = 2 if policy == "adaptive" else 1
    retire = deque()
    earliest = previous_done = 0
    for access in trace:
        if len(retire) == cfg.window:
            earliest = max(earliest, retire.popleft())
        if access.dependent:
            earliest = max(earliest, previous_done)
        line = access.address >> 6
        issued, previous_done = memory.demand(earliest, line)
        retire.append(max(previous_done, retire[-1] if retire else 0))
        predicted = predictor.observe(access.pc, line)
        if predicted is not None:
            heappush(memory.events, (issued + delay, PREDICTION, predicted))
        earliest = issued + access.gap

    if not retire:
        raise ValueError("empty trace")
    # Stop at last demand retirement. Count all requests sent by this point.
    memory.stats.cycles = retire[-1]
    memory.advance(retire[-1])
    return memory.stats
