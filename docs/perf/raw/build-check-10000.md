# 10,000-object build-time check

Full build (`load`) only, `--no-frames --no-memory --runs 5`, three rounds alternating before / after / after + instancing. Load average 4.2–5.6 (another session was running tests). Each cell is the median of 3 runs after a warm-up.

| round | fixtureHeavy before | after | instancing | mixed before | after | instancing |
|---|---:|---:|---:|---:|---:|---:|
| 1 | 377.2 | 537.0 | 404.1 | 438.0 | 546.5 | 422.2 |
| 2 | 483.1 | 446.2 | 418.4 | 454.6 | 447.7 | 426.9 |
| 3 | 410.0 | 457.0 | 327.6 | 455.5 | 366.5 | 345.0 |
| median | 410.0 | 457.0 | 404.1 | 454.6 | 447.7 | 426.9 |
