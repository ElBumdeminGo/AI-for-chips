"""Synthetic two-thread issue stress test. Counts issue cycles, not execution time."""

from typing import NamedTuple


class Op(NamedTuple):
    thread: int  # 0 foreground, 1 background
    memory: bool


def choose(queue, priority, denied, reserve=True):
    """Input is already age ordered and filtered for ready operations."""
    fg = [i for i, op in enumerate(queue) if op.thread == 0]
    bg = [i for i, op in enumerate(queue) if op.thread == 1]
    order = list(range(len(queue)))
    if priority:
        order = bg[:1] + fg + bg[1:] if denied == 3 else fg + bg
    first = order[0]
    grants = [first]
    # Allow the other thread to keep the memory port busy when there
    # is no foreground memory work. Preserve the foreground's first pick.
    if priority and reserve and not queue[first].memory:
        if not any(queue[i].memory for i in fg):
            bg_mem = next((i for i in bg if queue[i].memory), None)
            if bg_mem is not None:
                order.remove(bg_mem)
                order.insert(1, bg_mem)
    for i in order[1:]:
        if not (queue[i].memory and queue[first].memory):
            grants.append(i)
            break
    missed = bg and all(queue[i].thread == 0 for i in grants)
    return grants, min(3, denied + 1) if missed else 0


def issue_times(foreground, background, priority, count=512, reserve=True):
    """Repeat patterns ('I' integer or 'M' memory) to create independent ops.

    The feeder maintains four ready slots per active thread and replenishes
    any issued operations next cycle. Ties on arrival go to foreground.
    """
    queue = []
    emitted = [0, 0]
    last = [0, 0]
    cycle = denied = 0
    while True:
        for tid, sequence in enumerate((foreground, background)):
            if not sequence:
                continue
            free = 4 - sum(op.thread == tid for op in queue)
            for _ in range(min(free, count - emitted[tid])):
                queue.append(Op(tid, sequence[emitted[tid] % len(sequence)] == "M"))
                emitted[tid] += 1
        if not queue:
            return tuple(last)
        cycle += 1
        selected, denied = choose(queue, priority, denied, reserve)
        for i in sorted(selected, reverse=True):
            last[queue.pop(i).thread] = cycle


if __name__ == "__main__":
    print("FG BG     oldest-first    priority only   final RTL policy (FG/BG cycles)")
    for a, b in [("I", ""), ("I", "I"), ("M", "M"), ("I", "M"), ("MI", "MII")]:
        old = issue_times(a, b, False)
        raw = issue_times(a, b, True, reserve=False)
        new = issue_times(a, b, True)
        print(f"{a:2} {b or '-':4}   {str(old):14}  {str(raw):14}  {new}")
