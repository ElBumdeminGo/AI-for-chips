# Load window redesign

Each cell in the first four columns counts simulated cycles for 8,192 loads. The last column compares the combined proposal to 4-slot stride.

| Trace | 4 stride | 4 adaptive | 8 stride | 8 adaptive | Change |
|:------|---------:|-----------:|---------:|-----------:|-------:|
| stream | 106,964 | 107,860 | 87,048 | 87,560 | +22.16% |
| stride | 120,154 | 120,922 | 91,407 | 91,408 | +31.45% |
| hot | 19,292 | 19,320 | 18,809 | 18,780 | +2.73% |
| chase | 819,200 | 819,200 | 819,200 | 819,200 | +0.00% |
| tile-pack | 204,804 | 139,490 | 102,432 | 88,973 | +130.19% |
| planes | 159,864 | 159,864 | 98,360 | 98,360 | +62.53% |
| sparse | 204,836 | 116,410 | 102,484 | 100,394 | +104.03% |
| phases | 146,134 | 146,582 | 94,052 | 94,052 | +55.38% |

## Equal weighting across traces

| Change | Throughput change |
|:-------|------------------:|
| Predictor only, 4 loads | +12.33% |
| Window only, PC stride | +42.20% |
| Window and predictor | +45.02% |
| Predictor only, 8 loads | +1.98% |

## Stress tests

Same eight traces. Each row changes one assumption for both policies. Compare PC stride against adaptive with a different window.

| Configuration | Throughput change |
|:--------------|------------------:|
| 8 to 16 loads | +25.37% |
| 4 to 8, one transfer per 16 cycles | +24.08% |
| 4 to 8, six miss slots | +25.79% |
| 4 to 8, 40-cycle misses | +27.40% |

The larger window spends more state on independent reads. Neither size is a measured Oryon parameter. Timing, power and area costs could outweigh the modeled gain.
