VisionStageBench — Apple M4, 24 GB, macOS Version 26.6.2 (Build 25G83), runs 5, frames 60 × 3 sessions, BASELINE renderer
| profile | objects | build ms | entities | models | meshes | parts | beams | MB (render) | move ms | store move ms | span drag total / sample / max ms | focus drag ms | deck drag ms | store drag ms (with renderer) | class edit ms | material add ms | frame ms (p90) | build after prepare ms (prepare) |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| trussHeavy | 10000 | 341.1 | 19998 | 9997 | 46 | 21451 | 1799 | 284 (192) | 12.403 | 0.003 | 1483.0 / 12.321 / 14.88 | 1482.2 | 1488.4 | 1.3 (99.1) | 92.019 | 23.740 | 51.19 (52.38) | – (–) |
| fixtureHeavy | 10000 | 354.9 | 19998 | 9997 | 46 | 26291 | 6212 | 301 (211) | 21.224 | 0.003 | 2572.2 / 21.408 / 24.06 | 2822.3 | 2788.8 | 1.5 (108.4) | 63.086 | 38.282 | 63.40 (66.62) | – (–) |
| mixed | 10000 | 410.6 | 22688 | 10710 | 49 | 23780 | 2698 | 294 (203) | 16.966 | 0.003 | 1711.7 / 14.139 / 17.92 | 2409.1 | 2438.2 | 1.5 (99.0) | 89.200 | 47.707 | 57.49 (62.85) | – (–) |
| meshHeavy | 10000 | 384.5 | 23904 | 10727 | 74 | 22587 | 2861 | 323 (226) | 18.366 | 0.004 | 2019.9 / 16.724 / 22.07 | 2062.4 | 2270.6 | 1.6 (116.5) | 62.936 | 27.278 | 53.18 (56.09) | – (–) |
wrote /Users/eliranelisha/.t3/worktrees/Vision/t3-2cc1d22e-53661dccd95349ae/docs/perf/raw/before-10000.json
