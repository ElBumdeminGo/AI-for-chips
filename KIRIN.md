# Kirin 9030 Pro and 9050 Pro performance study

**Design priorities**  
Give latency-sensitive work a predictable share of CPU issue slots when another thread is active. Reduce GPU scratchpad bank conflicts for predictable tile layouts. Both proposals are testable on their own. The public benchmarks do not isolate either mechanism as a cause of the performance gaps.

## What the published tests show

Huawei lists the Kirin 9030 Pro in the [Mate X7](https://consumer.huawei.com/cn/phones/mate-x7/specs/) and the Kirin 9050 Pro in the [Mate XT 2](https://consumer.huawei.com/cn/phones/mate-xt-2-ultimate-design/specs/). The exact variant matters. [Huawei's Mate 90 guide](https://consumer.huawei.com/cn/support/content/zh-cn16119534/) lists different processors across the lineup.

| Test | Kirin 9030 Pro | Kirin 9050 Pro | Snapdragon 8 Gen 3 | Kirin gaps vs 8 Gen 3 |
|:-----|---------------:|---------------:|-------------------:|:----------------------|
| Geekbench 7 single | 1,596 | 1,813 | 1,987 | −19.7% / −8.8% |
| Geekbench 7 multi | 6,802 | 8,159 | 7,126 | −4.5% / +14.5% |
| 3DMark Steel Nomad Light | 993 | 1,378 | 1,721 | −42.3% / −19.9% |

Each percentage is the score divided by the corresponding Snapdragon score minus one. The common reference here is the **8 Gen 3**, different from the 8 Elite Extreme Gen 6 studied in [the load-window experiment](DESIGN_RESULTS.md). Scores come from the [Geekerwan review](https://www.youtube.com/watch?v=gQRnAoAdwfA), as reported in [MyDrivers' CPU comparison](https://news.mydrivers.com/1/1150/1150918.htm) and [the transcribed GPU chart](https://xiaozou123.cn/kirin-9050-pro-efficiency-review-huawei-mate-xt-2/). [IT Home](https://www.ithome.com/1/001/832.htm) also reports the 9050 Pro scores. Results depend on the OS port, compiler, power policy, cooling and device. They are published observations, with no adjustment for speculation about unrealized performance.

- **9030 Pro** has the larger single-thread deficit. [SemiAnalysis](https://newsletter.semianalysis.com/p/steel-smic-n3-teardown) also reports a 7% regression in middle-core integer efficiency versus the 9020, even as floating-point efficiency rose 16%. Test integer and floating-point workloads separately.
- **9050 Pro** improves single-core performance by 13.6% and multi-core performance by 20.0% relative to the 9030 Pro in this comparison. Its multi-core score exceeds the reference. Serial work and graphics remain the clearer gaps. A 38.8% graphics gain over the 9030 Pro still leaves room for improvement.
- **Against the 8 Elite Extreme Gen 6** the [Geekerwan single-core integer chart](https://www.socpk.com/chart/mobile-soc-spec26?suite=INT&ids=16144,16190,16193) shows about 3.6 for the 9030 Pro and 4.0 for the 9050 Pro near 4.8 W of **motherboard** power. The Snapdragon fitted curve is around 5.4 at that power. These are approximate chart readings. The Kirin points are sparse, and the Snapdragon value is interpolated. The [floating-point](https://www.socpk.com/chart/mobile-soc-spec26?suite=FP&ids=16148,16194,16197) and [graphics](https://www.socpk.com/chart/mobile-soc-efficiency-snl?ids=15717%2C15727%2C15728) charts also show gaps. None yields a direct measurement of instructions per clock, cache latency, or temperature.

## CPU proposal for both generations

[The two-thread issue selector](smt_issue.v) takes eight age-ordered ready flags, thread IDs and operation classes. Two operations may issue together, with at most one memory operation. The core marks thread 0 foreground. Hardware gives the oldest ready foreground instruction first choice. If a ready background thread has missed three consecutive opportunities, it gets first choice on the fourth. A second grant normally favors foreground work, but a free memory port goes to a waiting background memory operation when the foreground has no ready memory operation.

The design assumes the caller accepts every grant, enforces dependencies, and maintains age order. The fairness bound applies to a continuously ready thread, not to each instruction. A real core would need a policy for changing foreground priority, clearing the counter on context switches and checking the selection path against clock targets.

### What changed after testing

Run `python scheduling.py`. Each active thread offers 512 independent operations, with up to four ready at once. The feeder replenishes vacant slots on the next cycle. These are the last **issue** cycles for foreground / background. Lower is earlier.

| Foreground / background | Oldest first | Priority only | Priority with memory-port rule |
|:------------------------|-------------:|--------------:|-------------------------------:|
| Integer / idle | 256 / — | 256 / — | 256 / — |
| Integer / integer | 510 / 512 | 293 / 512 | 293 / 512 |
| Memory / memory | 1,020 / 1,024 | 682 / 1,024 | 682 / 1,024 |
| Integer / memory | 510 / 514 | 293 / 731 | 512 / 512 |

The first design starved the memory port while issuing two foreground integer operations. The added rule cuts the mixed case from 731 to 512 total issue cycles at the cost of two foreground cycles versus oldest-first. The single-thread control is unchanged. This idea targets contention and **cannot close an isolated single-core benchmark gap**. Test branch recovery, dependent loads and front-end stalls separately before choosing a single-thread redesign.

## GPU proposal and validation

[The scratchpad design](BANKING.md) spreads strided accesses over 16 banks with an optional XOR transform. A compiler or driver would select the layout per allocation using prior measurements. Always enabling it increases conflict rounds in the broad sweep. The benefit requires a predictable pattern and enough bank conflicts to matter.

To test either proposal on a realistic system, use matched native workloads, fixed versions, repeated runs, the same power envelope and stable temperature. Collect foreground latency percentiles, background progress, energy per task and bank conflict counters where available. Compare isolated and concurrent threads, conflict-free and conflict-heavy kernels, and cold and sustained runs. Reproduce the stock device trends before crediting a simulator gain. Public data here cannot establish that either vendor uses these queues or bank layouts.
