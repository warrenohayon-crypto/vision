VisionStageBench — Apple M4, 24 GB, macOS Version 26.6.2 (Build 25G83), runs 5, frames 60 × 3 sessions, instancing on
| profile | objects | build ms | entities | models | meshes | parts | beams | MB (render) | move ms | store move ms | span drag total / sample / max ms | focus drag ms | deck drag ms | store drag ms (with renderer) | class edit ms | material add ms | frame ms (p90) | build after prepare ms (prepare) |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| trussHeavy | 10000 | 423.7 | 20057 | 142 | 48 | 226 | 1799 | 280 (188) | 0.015 | 0.004 | 3.5 / 0.028 / 0.06 | 7.8 | 1.8 | 2.0 (2.6) | 96.567 | 6.592 | 10.14 (16.11) | – (–) |
| fixtureHeavy | 10000 | 560.6 | 20057 | 350 | 48 | 434 | 6212 | 286 (196) | 0.015 | 0.003 | 6.8 / 0.056 / 0.09 | 8.1 | 1.3 | 1.5 (2.3) | 24.284 | 5.236 | 12.42 (16.57) | – (–) |
| mixed | 10000 | 576.8 | 22749 | 1374 | 51 | 1460 | 2698 | 288 (198) | 0.017 | 0.004 | 5.0 / 0.040 / 0.07 | 10.3 | 3.0 | 7.0 (3.0) | 71.375 | 20.063 | 19.96 (21.62) | – (–) |
| meshHeavy | 10000 | 600.4 | 23965 | 2581 | 76 | 2667 | 2861 | 323 (226) | 0.020 | 0.004 | 6.0 / 0.049 / 0.08 | 11.4 | 1.7 | 2.1 (3.0) | 36.839 | 6.239 | 18.25 (23.38) | 552.1 (309.5) |
wrote /Users/eliranelisha/.t3/worktrees/Vision/t3-2cc1d22e-53661dccd95349ae/docs/perf/raw/instancing-10000.json
