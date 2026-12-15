# faiss 1.15.1 — GB10 / DGX Spark (CUDA 13.3) — v1.15.1-20261215.0-gb10-cu133

**Package**: `faiss-1.15.1-20261215.0-gb10-cu133.tar.gz` · aarch64 · SM_121a · built and tested at `98627e2cf`

**Built against cuVS**: `v26.10.0-20261215.0-gb10-cu133`

## Install

The toolkit is part of the release name: `-cu133` is built with CUDA 13.3, `-cu134` with CUDA 13.4. This note is for **cu133**.

```
CUDA_TAG=cu133
TAG=v1.15.1-20261215.0-gb10-${CUDA_TAG}
# cuVS first (faiss links its libraries; see the cuVS release notes for the commands)
CUVS_PREFIX=~/opt/cuvs-26.10.0-20261215.0-gb10-${CUDA_TAG}
PREFIX=~/opt/faiss-1.15.1-20261215.0-gb10-${CUDA_TAG}
mkdir -p "${PREFIX}" && cd "${PREFIX}"
gh release download "${TAG}" -R zbrad/faiss -p "faiss-*-gb10-${CUDA_TAG}.tar.gz*"
sha256sum -c faiss-*-gb10-${CUDA_TAG}.tar.gz.sha256
tar xzf faiss-*-gb10-${CUDA_TAG}.tar.gz                   # extracts into the current directory
export LD_LIBRARY_PATH="${PREFIX}/lib:${CUVS_PREFIX}/lib:/usr/local/cuda-13.3/lib64:${LD_LIBRARY_PATH:-}"
```

- **Path:** `~/opt/faiss-1.15.1-20261215.0-gb10-cu133/` (`lib/`, `include/`, `share/faiss/`). Extract into a directory of its own.
- **Build against it:** `cmake -Dfaiss_DIR=${PREFIX}/share/faiss ...`.
- **Needs the matching cuVS release** (`v26.10.0-20261215.0-gb10-cu133`, which in turn bundles raft): the faiss tarball does not contain the cuVS libraries.
- **Toolkit:** `libfaiss-gb10-cu133.so` has `RUNPATH /usr/local/cuda-13.3/lib64` built in; a toolkit installed elsewhere needs `LD_LIBRARY_PATH`, as in the export above.
- **Needs:** aarch64, GB10 (SM 12.1), driver R580 or newer.

## This release

- **Per-toolkit cuVS and rapids names.** Built against the new cuVS release `v26.10.0-20261215.0-gb10-cu133`, so
  `libfaiss-gb10-cu133.so` links `libcuvs-gb10-cu133.so` and `librmm-cu133.so`; the previous cu133 release linked the
  `-tuned.so` names of cuVS `v0.20261015.0-gb10-cu133`. Use it with the new cuVS release, not the old one.
- **No system BLAS or LAPACK** (new for cu133; cu134 has had it since `v0.20261028.0-gb10-cu134`). BLAS and LAPACK are a pinned
  OpenBLAS (v0.3.34, `e0166008be8e`, `TARGET=NEOVERSEV2`, OpenMP threading, C LAPACK) built from source and linked statically.
  The shipped libraries have no `DT_NEEDED` on `libopenblas`, `libblas`, `liblapack` or `libgfortran` and export no BLAS symbols.
  `libopenblas-dev` is no longer needed to build or run. OpenBLAS's license and pin record are in `share/licenses/openblas/`.
  The previous cu133 release linked the system `libopenblas.so.0`.
- **Tag format**: `v<upstream>-<YYYYMMDD>.<seq>-<variant>-<cuda>`, naming the upstream release; earlier tags were `v0.<YYYYMMDD>.<seq>-...`.
- Built with the toolkit's build venv (Python 3.14, CMake 4.4.4, pytest 9.2.0) and the tuned-common gates. Consumers of the
  C++ package need **CMake 4.0 or newer** (the cuVS and RMM config files require it).

**Supersedes** `v0.20261015.0-gb10-cu133`, which stays published for consumers that pin its URL.

## Tested

- Full suite (`tuned/full_test.sh`, 2026-12-15, 03:58Z–04:02Z): pytest **1368 passed, 248 skipped**, 800 subtests passed (log attached).
  Its gates passed: the process mapped `librmm-cu133.so`, `librapids_logger-cu133.so` and `libkvikio-cu133.so` and no stock RAPIDS name.
- Smoke-tested as packaged: the tarball was extracted and imported; the loaded `libfaiss-gb10-cu133.so` is the package's (20 libraries
  mapped, none from the build stage), and 72 tests passed, 3 skipped (`test_wheel_smoke_gpu`, `test_index`, `test_clustering`).
  Not the full suite.

**Not in this release:** the Python wheel (built and dependency-audited, not published).
