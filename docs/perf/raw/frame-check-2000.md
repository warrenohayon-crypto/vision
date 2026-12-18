# 2,000-object frame and build check (default options)

`--profiles fixtureHeavy,mixed,meshHeavy --sizes 2000 --runs 5 --no-memory`, run in the order after, before, before, after, after, before, with a load average of 3.8–5.1. Each frame figure is the median of 3 sessions of 60 frames.

| run | version | fixtureHeavy build / frame ms | mixed build / frame ms | meshHeavy build / frame ms |
|---|---|---:|---:|---:|
| 1 | after | 94.5 / 17.73 | 100.1 / 13.66 | 112.6 / 14.84 |
| 2 | before | 100.3 / 14.75 | 99.4 / 13.62 | 118.1 / 15.39 |
| 3 | before | 106.3 / 13.66 | 95.8 / 14.08 | 124.5 / 15.53 |
| 4 | after | 107.7 / 16.25 | 108.1 / 14.98 | 123.2 / 16.16 |
| 5 | after | 108.9 / 16.62 | 109.0 / 14.54 | 123.2 / 15.66 |
| 6 | before | 112.7 / 13.63 | 87.2 / 13.90 | 125.1 / 15.13 |
| median | before | 106.3 / 13.66 | 95.8 / 13.90 | 124.5 / 15.39 |
| median | after | 107.7 / 16.62 | 108.1 / 14.54 | 123.2 / 15.66 |
