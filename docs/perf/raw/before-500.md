VisionStageBench — Apple M4, 24 GB, macOS Version 26.6.2 (Build 25G83), runs 5, frames 60 × 3 sessions, BASELINE renderer
| profile | objects | build ms | entities | models | meshes | parts | beams | MB (render) | move ms | store move ms | span drag total / sample / max ms | focus drag ms | deck drag ms | store drag ms (with renderer) | class edit ms | material add ms | frame ms (p90) | build after prepare ms (prepare) |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| trussHeavy | 500 | 33.2 | 998 | 497 | 42 | 1077 | 90 | 82 (10) | 0.806 | 0.003 | 97.1 / 0.807 / 0.95 | 96.2 | 97.2 | 0.6 (5.6) | 4.414 | 1.354 | 5.19 (6.38) | – (–) |
| fixtureHeavy | 500 | 34.2 | 998 | 497 | 46 | 1319 | 311 | 83 (11) | 1.235 | 0.003 | 150.1 / 1.230 / 1.84 | 157.5 | 154.0 | 0.6 (6.1) | 3.050 | 1.861 | 5.50 (6.70) | – (–) |
| mixed | 500 | 40.0 | 1097 | 519 | 47 | 1176 | 136 | 82 (10) | 1.248 | 0.006 | 135.9 / 1.063 / 2.40 | 315.5 | 366.8 | 2.3 (7.1) | 3.729 | 1.911 | 7.96 (9.49) | – (–) |
| meshHeavy | 500 | 96.9 | 1155 | 518 | 72 | 1117 | 143 | 115 (33) | 1.538 | 0.003 | 179.8 / 1.216 / 5.09 | 184.8 | 164.8 | 1.3 (8.7) | 3.354 | 1.812 | 8.20 (10.57) | – (–) |
wrote /Users/eliranelisha/.t3/worktrees/Vision/t3-2cc1d22e-53661dccd95349ae/docs/perf/raw/before-500.json
