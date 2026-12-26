# CPU memory simulation results

**+12.33%** geometric mean throughput versus PC stride. The 30% simulation goal was **missed**. 2 of 8 traces reached 1.30x individually.

This is a synthetic timing model. No Snapdragon or Kirin device was measured.

Input is the synthetic suite, 8,192 loads per trace, seed 42. All policies start cold and replay identical loads.

## Cycles and traffic

| Trace | Off | Stride | Adaptive | Throughput change | Transfer change | Timely | Late |
|:------|----:|-------:|---------:|-------------:|------------:|-------:|-----:|
| stream | 204,812 | 106,964 | 107,860 | -0.83% | +0.00% | 0 | 7,678 |
| stride | 204,818 | 120,154 | 120,922 | -0.64% | +0.00% | 0 | 6,654 |
| hot | 22,280 | 19,292 | 19,320 | -0.14% | +0.00% | 0 | 238 |
| chase | 819,200 | 819,200 | 819,200 | +0.00% | +0.00% | 0 | 0 |
| tile-pack | 204,812 | 204,804 | 139,490 | +46.82% | +0.00% | 384 | 5,500 |
| planes | 204,816 | 159,864 | 159,864 | +0.00% | +0.00% | 2,558 | 0 |
| sparse | 204,836 | 204,836 | 116,410 | +75.96% | +0.00% | 0 | 7,158 |
| phases | 194,406 | 146,134 | 146,582 | -0.31% | +0.00% | 0 | 3,824 |

Throughput change equals stride cycles divided by adaptive cycles, minus one. Transfers count 64-byte reads accepted into the memory queue by the last demand retirement, including requests that may start or finish later. Timely counts first uses of ready speculative lines. Late counts first demands merging into an outstanding prefetch, which can still hide part of the wait.

Worst throughput change -0.83%. Largest change in transfers +0.00%.

## Primary configuration

64 sets x 8 ways, 4-cycle hits, 100-cycle uncontended misses, one transfer every 4 cycles, 12 miss slots, a 4-load window and lookahead of 4 same-PC accesses.

## Sensitivity to one parameter at a time

Each row compares both predictors at the same settings. These variations do not replace the primary result.

| Setting | Geometric mean change | Worst trace change | Max transfer change |
|:--------|-----------------:|--------------:|----------------:|
| window=1 | +22.94% | -0.74% | +0.00% |
| window=8 | +1.98% | -0.58% | +0.00% |
| distance=2 | +0.99% | -0.89% | +0.01% |
| distance=8 | +6.87% | -16.04% | +0.01% |
| miss=60 | +6.37% | -1.34% | +0.00% |
| miss=160 | +13.49% | -0.53% | +0.00% |
| interval=8 | +10.90% | -0.80% | +0.00% |
