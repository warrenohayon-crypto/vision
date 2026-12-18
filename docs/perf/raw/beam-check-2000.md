# fixtureHeavy 2,000: frame time with and without beams

`--profiles fixtureHeavy --sizes 2000 --runs 3 --no-memory`, with and without `--no-beams`. The versions alternate after, before, before, after, after, before, and each version runs without beams first. The load average was about 4–5. Each figure is the median of 3 sessions of 60 frames, in ms (p90 in brackets).

| run | version | beams | frame ms (p90) |
|---:|---|---|---:|
| 1 | after | off | 13.34 (15.07) |
| 2 | after | on | 15.37 (17.47) |
| 3 | before | off | 11.91 (14.94) |
| 4 | before | on | 13.68 (15.45) |
| 5 | before | off | 13.77 (15.51) |
| 6 | before | on | 14.71 (16.90) |
| 7 | after | off | 14.53 (18.10) |
| 8 | after | on | 12.61 (14.38) |
| 9 | after | off | 20.96 (26.52) |
| 10 | after | on | 15.76 (20.75) |
| 11 | before | off | 14.38 (16.26) |
| 12 | before | on | 13.75 (16.05) |

| version | beams on, median | beams off, median |
|---|---:|---:|
| before | 13.75 | 13.77 |
| after | 15.37 | 14.53 |
