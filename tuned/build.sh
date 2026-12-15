#!/bin/bash
# Copyright (c) Meta Platforms, Inc. and affiliates.
#
# This source code is licensed under the MIT license found in the
# LICENSE file in the root directory of this source tree.
#
# tuned/build.sh <variant> — build the FAISS C++ library (libfaiss) for a
# single GPU variant (gb10/rtx40/rtx50), single-arch.
#
# Consolidates what used to be three separate scripts (build_lib_gb10.sh,
# build_lib_rtx40.sh, build_lib_rtx50.sh), parameterized by
# tuned/common-data/devices/<variant>.conf (shared) and tuned/repo.env. gb10 remains structurally different from
# rtx40/rtx50 in BLAS choice only (OpenBLAS vs MKL, no AVX2/AVX512 -- see
# GPU_TUNED_BLAS in tuned/common-data/devices/<variant>.conf (shared) and tuned/repo.env) -- handled below as an
# explicit branch. cuVS wiring itself is now uniform across all three (see
# resolve_cuvs_release below) -- it used to be gb10-only, wired to a local
# sibling zbrad/cuvs checkout's build dir; now all three variants download
# and extract the matching published zbrad/cuvs tuned-builds release
# instead (see zbrad/cuvs tuned/package.sh), which also covers rtx40/rtx50
# for the first time -- they previously fell through to bare
# find_package(cuvs)'s default (conda/system) discovery, silently NOT
# consuming the tuned single-arch cuvs build at all.
#
# See tuned/wheel.sh for the next stage (Python/SWIG bindings + wheel).
set -e

# resolve_cuvs_release <variant> <cuda_tag> — download + extract the
# matching zbrad/cuvs tuned-builds release (see that repo's
# tuned/package.sh) into tuned/build/<cuda_tag>/cuvs/, unless
# already present there. Prints the extracted root on stdout via the
# CUVS_RELEASE_DIR variable set in the caller's scope.
resolve_cuvs_release() {
    local variant="$1" cuda_tag="$2"
    CUVS_RELEASE_DIR="${GPU_TUNED_BUILD_ROOT}/cuvs"

    local tag tarball dl_dir=""
    if [[ -n "${CUVS_RELEASE_TARBALL:-}" ]]; then
        # A cuvs package built locally by cuvs's tuned/package.sh before it is published
        # (cuvs/tuned/build/<cuda>/dist/libcuvs-<upstream>-<YYYYMMDDhhmm>-<variant>-<cuda>.tar.gz, or the older <upstream>-<date>.<seq> and 0.<date>.<seq> forms). The tag is derived from the
        # file name and always re-extracted; the marker below records it, so a later normal run (whose newest
        # published tag differs) fetches the published release instead of reusing this one.
        [[ -f "${CUVS_RELEASE_TARBALL}" ]] || { echo "ERROR: CUVS_RELEASE_TARBALL=${CUVS_RELEASE_TARBALL} does not exist." >&2; exit 1; }
        tag="$(basename "${CUVS_RELEASE_TARBALL}" .tar.gz)"; tag="v${tag#libcuvs-}"
        [[ "${tag}" =~ ^v(0\.[0-9]{8}\.[0-9]+|[0-9]+(\.[0-9]+){0,3}-([0-9]{12}|[0-9]{8}\.[0-9]+))-${variant}-${cuda_tag}$ ]] || { echo "ERROR: ${tag} does not look like a cuvs ${variant}-${cuda_tag} date-label package name." >&2; exit 1; }
        tarball="${CUVS_RELEASE_TARBALL}"
        echo "Using local, unpublished cuVS package: ${tarball} (${tag})"
    else
    echo "Looking up zbrad/cuvs tuned-builds release for ${variant}-${cuda_tag}..."
    # Newest by date label, ranked as numbers (gpu_tuned_newest_release_tag); an older-form
    # v<ver>-<variant>-<cuda_tag>-g<sha> tag is only a loud fallback while no date-label release exists.
    tag="$(gh release list --repo zbrad/cuvs --limit 100 --json tagName -q '.[].tagName' 2>/dev/null \
        | gpu_tuned_newest_release_tag "${variant}" "${cuda_tag}")" || true

    # An extracted directory is reused only if it came from that newest release. Reusing one
    # blindly linked a build against a stale cuvs (stock library names, no nvtx3) once; the
    # marker file records which release the directory holds.
    if [[ -n "$(find "${CUVS_RELEASE_DIR}" -maxdepth 4 -iname 'cuvs-config.cmake' 2>/dev/null)" ]]; then
        local have
        have="$(cat "${CUVS_RELEASE_DIR}/.release_tag" 2>/dev/null || true)"
        if [[ -n "${tag}" && "${have}" == "${tag}" && "${FORCE_CUVS_DOWNLOAD:-0}" != "1" ]]; then
            echo "cuVS release already extracted: ${CUVS_RELEASE_DIR} (${have})"
            return 0
        fi
        echo "Extracted cuVS release (${have:-unknown}) is not the newest (${tag:-lookup failed}); re-fetching."
    fi
    if [[ -z "${tag}" ]]; then
        echo "ERROR: no zbrad/cuvs release found matching '*-${variant}-${cuda_tag}'." >&2
        echo "  Available releases:" >&2
        gh release list --repo zbrad/cuvs --json tagName -q '.[].tagName' 2>/dev/null | sed 's/^/    /' >&2
        echo "  Build and publish one first: cd \$(dirname "'"'"${FAISS_ROOT}"'"'")/cuvs && bash tuned/build.sh ${variant} && bash tuned/package.sh ${variant}" >&2
        exit 1
    fi
    echo "Found release: ${tag}"
    dl_dir="$(mktemp -d)"
    gh release download "${tag}" --repo zbrad/cuvs --pattern '*.tar.gz' --dir "${dl_dir}"
    tarball="$(ls "${dl_dir}"/*.tar.gz | head -1)"
    [[ -z "${tarball}" ]] && { echo "ERROR: release ${tag} has no .tar.gz asset." >&2; exit 1; }
    fi

    rm -rf "${CUVS_RELEASE_DIR}"
    mkdir -p "${CUVS_RELEASE_DIR}"
    tar -xzf "${tarball}" -C "${CUVS_RELEASE_DIR}"
    [[ -z "${dl_dir}" ]] || rm -rf "${dl_dir}"

    if [[ ! -f "${CUVS_RELEASE_DIR}/lib/libcuvs-${variant}-${cuda_tag}.so" ]]; then
        echo "ERROR: extracted release ${tag} does not contain lib/libcuvs-${variant}-${cuda_tag}.so" >&2
        echo "  Contents: $(find "${CUVS_RELEASE_DIR}" -maxdepth 2)" >&2
        exit 1
    fi
    echo "${tag}" > "${CUVS_RELEASE_DIR}/.release_tag"
    echo "Extracted to: ${CUVS_RELEASE_DIR}"
}

GPU_TUNED_ARG_VARIANT="$1"
FAISS_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$FAISS_ROOT"

# shellcheck source=env.sh
source "${FAISS_ROOT}/tuned/env.sh" "${GPU_TUNED_ARG_VARIANT}"

# The toolkit's build venv (C9, tuned-common), activated for CMake 4: the cuVS and RMM CMake config files need 4.0 and
# the host has 3.30. The library build itself is native; only these tools come from the venv.
gpu_tuned_setup_build_venv "${GPU_TUNED_VENV_DIR}" "${FAISS_ROOT}" || exit 1
gpu_tuned_pip_install_requirements "${FAISS_ROOT}/tuned/requirements-build.txt" || exit 1
gpu_tuned_install_setuptools || exit 1

PYTHON="${PYTHON:-python3}"
# Resolve to an absolute path: CMake's find_package(Python) can otherwise
# resolve a bare "python3" differently than the shell just did (e.g. picking
# up a different interpreter from a conda env on PATH), causing
# Development.Module/NumPy detection to fail against a Python that lacks dev
# headers. Not directly invoked in this script, but kept consistent with
# tuned/wheel.sh.
PYTHON="$(command -v "$PYTHON")" || { echo "ERROR: Python interpreter '$PYTHON' not found on PATH. Set PYTHON to an absolute path." >&2; exit 1; }
FAISS_ENABLE_CUVS="${FAISS_ENABLE_CUVS:-ON}"
CUDA_ARCHS="${GPU_TUNED_CUDA_ARCH}-real"
BUILD_DIR="$(gpu_tuned_out_dir build "${FAISS_ROOT}" "${FAISS_CUDA_TAG}" "${GPU_TUNED_VARIANT}")"
STAGE_DIR="${GPU_TUNED_BUILD_ROOT}/stage"

export PATH="$CUDA_HOME/bin:$PATH"

echo "========================================="
echo "Building FAISS C++ Library (${GPU_TUNED_HW_LABEL})"
echo "========================================="
echo "CUDA_HOME:         $CUDA_HOME"
echo "CUDA_ARCHS:        $CUDA_ARCHS"
echo "FAISS_ENABLE_CUVS: $FAISS_ENABLE_CUVS"
echo "BUILD_DIR:         $BUILD_DIR"
echo ""

# ccache as compiler launcher when available (no benefit on a cold cache,
# but every subsequent rebuild against the same sources hits the cache
# instead of recompiling -- see zbrad/cuvs tuned/build.sh's identical note).
CMAKE_LAUNCHER_ARGS=()
if command -v ccache >/dev/null 2>&1; then
    echo "ccache found -- using as compiler launcher (CCACHE_DIR=${CCACHE_DIR:-\$HOME/.cache/ccache})"
    CMAKE_LAUNCHER_ARGS=(
        -DCMAKE_CUDA_COMPILER_LAUNCHER=ccache
        -DCMAKE_CXX_COMPILER_LAUNCHER=ccache
        -DCMAKE_C_COMPILER_LAUNCHER=ccache
    )
fi

CMAKE_ARGS=(
    -DBUILD_SHARED_LIBS=ON
    -DFAISS_ENABLE_C_API=ON
    -DFAISS_ENABLE_GPU=ON
    -DFAISS_ENABLE_CUVS="$FAISS_ENABLE_CUVS"
    -DBUILD_TESTING=OFF
    -DFAISS_OPT_LEVEL="$GPU_TUNED_OPT_LEVEL"
    -DCMAKE_CUDA_ARCHITECTURES="$CUDA_ARCHS"
    -DFAISS_ENABLE_PYTHON=OFF
    -DCMAKE_CUDA_COMPILER="$CUDA_HOME/bin/nvcc"
    -DCMAKE_CUDA_TOOLKIT_INCLUDE_DIR="$CUDA_HOME/include"
    -DCMAKE_INSTALL_LIBDIR=lib
    -DCMAKE_BUILD_TYPE=Release
    -DFAISS_OUTPUT_NAME="faiss-${GPU_TUNED_VARIANT}-${FAISS_CUDA_TAG}"
    -DFAISS_C_OUTPUT_NAME="faiss_c-${GPU_TUNED_VARIANT}-${FAISS_CUDA_TAG}"
    -DCMAKE_INSTALL_RPATH_USE_LINK_PATH=TRUE
    "${CMAKE_LAUNCHER_ARGS[@]}"
)

# --- cuVS wiring: uniform across all three variants (see resolve_cuvs_release above) ---
CUVS_DIR_ARGS=()
if [[ "$FAISS_ENABLE_CUVS" == "ON" ]]; then
    resolve_cuvs_release "${GPU_TUNED_VARIANT}" "${FAISS_CUDA_TAG}"
    CUVS_SO="${CUVS_RELEASE_DIR}/lib/libcuvs-${GPU_TUNED_VARIANT}-${FAISS_CUDA_TAG}.so"
    CUVS_CMAKE_DIR="$(dirname "$(find "${CUVS_RELEASE_DIR}" -maxdepth 4 -iname 'cuvs-config.cmake' | head -1)")"
    # A published cuvs release could have been built against a different
    # CUDA minor version than this environment's own FAISS_CUDA_VER --
    # check major-version compat before linking against it (see
    # gpu_tuned_verify_cuda_compat's docstring for why major-only).
    gpu_tuned_verify_cuda_compat "${CUVS_SO}" "${FAISS_CUDA_VER}" || exit 1
    CUVS_DIR_ARGS=(
        -DFAISS_CUVS_GB10_LIBRARY="${CUVS_SO}"
        -Dcuvs_DIR="${CUVS_CMAKE_DIR}"
    )
    echo "cuVS library: ${CUVS_SO}"
    echo "cuVS cmake config: ${CUVS_CMAKE_DIR}"

    # cuvs-dependencies.cmake's find_dependency(CCCL) chain (CUB/Thrust/
    # libcudacxx/CCCL) searches CMAKE_PREFIX_PATH + system paths broadly,
    # and can resolve to a DIFFERENT installed CUDA toolkit than the one
    # nvcc itself uses -- confirmed empirically on this exact host: WSL's
    # default Windows-PATH interop exposes side-by-side Windows CUDA
    # installs, and one of them won this search ahead of CUDA_HOME's own
    # bundled copy. Pin explicitly to CUDA_HOME's own CCCL so this can't
    # happen, rather than relying on search-order luck.
    #
    # This pin is only correct if CUDA_HOME's own bundled CCCL actually
    # satisfies whatever minimum version raft/cuvs's exported dependencies
    # declare -- confirmed empirically: CUDA 13.3 ships CCCL 3.3.3, which
    # satisfies the "3.3.3.0" minimum this build actually needed; CUDA
    # 13.2 ships only 3.2.0, which does NOT (this pin was briefly reverted
    # after a test run using CUDA_HOME=13.2 correctly failed the version
    # check and got rejected by CMake -- that wasn't a bug in the pin,
    # it was CUDA 13.2 genuinely being too old, exactly the same real risk
    # tuned/env.sh's "use the latest installed toolkit" default now exists
    # to avoid). If a toolkit's own bundled CCCL is ever insufficient, the
    # correct behavior is exactly what this produces: fail loudly and tell
    # the caller to use a newer toolkit -- not silently fall through to
    # whatever CMake's broader search happens to find instead.
    # Remember what we pinned (declare -A, associative array) so the
    # post-configure step can confirm CMake actually honored it -- see
    # gpu_tuned_verify_pin_honored's docstring for why a silent override
    # is unconditionally fatal, not just a version-mismatch warning.
    #
    # Deliberately NOT pinning/verifying the "CCCL" umbrella package
    # itself (only its CUB/Thrust/libcudacxx sub-components) -- confirmed
    # empirically its own _DIR resolution is vestigial here: even when
    # CCCL_DIR itself resolved to the wrong (Windows) install, the actual
    # cache variables that drive real compilation (_CUB_INCLUDE_DIR,
    # _THRUST_INCLUDE_DIR, _libcudacxx_INCLUDE_DIR) all still correctly
    # pointed at the Linux toolkit's own headers, because those come from
    # the CUB/Thrust/libcudacxx pins, not from CCCL_DIR. Pinning/checking
    # it anyway would fail the build over a resolution that doesn't
    # actually affect what gets compiled.
    declare -A CCCL_PINNED_DIR=()
    CCCL_ROOT="${CUDA_HOME}/targets/$(uname -m)-linux/lib/cmake"
    for _cccl_pkg in "CUB:cub" "Thrust:thrust" "libcudacxx:libcudacxx"; do
        _cccl_var="${_cccl_pkg%%:*}"
        _cccl_name="${_cccl_pkg#*:}"
        if [[ -f "${CCCL_ROOT}/${_cccl_name}/${_cccl_name}-config.cmake" ]]; then
            CUVS_DIR_ARGS+=("-D${_cccl_var}_DIR=${CCCL_ROOT}/${_cccl_name}")
            CCCL_PINNED_DIR["${_cccl_var}"]="${CCCL_ROOT}/${_cccl_name}"
        fi
    done
    unset _cccl_pkg _cccl_var _cccl_name
fi
# cuvs-config.cmake's find_dependency(raft)/find_dependency(rmm) need
# CMAKE_PREFIX_PATH to include the release's ROOT (not just lib/cmake/cuvs)
# so CMake's standard <prefix>/lib/cmake/<name> search suffix finds their
# sibling raft-config.cmake/rmm-config.cmake (vendored in by zbrad/cuvs's
# tuned/build.sh -- see that repo's notes). Confirmed empirically: without
# this, cuvs_DIR alone finds cuvs-config.cmake fine but CMake still errors
# "target rmm::rmm not found" resolving cuvs::cuvs's link interface.
#
# Also need CUDA_HOME/targets/<arch>-linux on CMAKE_PREFIX_PATH (not just
# CUDA_HOME itself): raft-dependencies.cmake's find_dependency(CCCL) needs
# a real CCCLConfig.cmake, which the CUDA toolkit ships under
# targets/<arch>-linux/lib/cmake/cccl/, not under CUDA_HOME's own lib/cmake.
# Without it, CCCL::CCCL never gets defined, and rmm::rmm's link interface
# (which references CCCL::CCCL) fails to resolve -- cuvs_FOUND=FALSE even
# though cuvs-config.cmake itself was found fine. Unrelated to the
# deliberately-not-pinned CCCL_DIR above: that's about faiss's own direct
# CUB/Thrust/libcudacxx compile flags; this is raft/rmm's own transitive
# link-interface dependency, which really does need CCCL::CCCL to exist.
CUVS_PREFIX_PATH_EXTRA=""
if [[ "$FAISS_ENABLE_CUVS" == "ON" ]]; then
    # NVIDIA's CUDA toolkit target-triple directory name doesn't always
    # match uname -m: aarch64 servers (GB10/DGX Spark included) ship under
    # targets/sbsa-linux, not targets/aarch64-linux, even though `uname -m`
    # reports "aarch64". Try the uname-derived guess first (correct for
    # x86_64), fall back to sbsa-linux (confirmed present on this box).
    CUDA_TARGET_SUBDIR="$(uname -m)-linux"
    [[ -d "${CUDA_HOME}/targets/${CUDA_TARGET_SUBDIR}" ]] || CUDA_TARGET_SUBDIR="sbsa-linux"
    CUVS_PREFIX_PATH_EXTRA=";${CUVS_RELEASE_DIR};${CUDA_HOME}/targets/${CUDA_TARGET_SUBDIR}"
fi

if [[ "${GPU_TUNED_BLAS}" == "openblas" ]]; then
    # GB10: OpenBLAS (no MKL on aarch64).
    LD_LIBRARY_PATH="$CUDA_HOME/lib64:$LD_LIBRARY_PATH"
    export LD_LIBRARY_PATH

    # BLAS and LAPACK come from a pinned OpenBLAS built from source and linked statically (no system library, no
    # libgfortran); --exclude-libs keeps its symbols out of the shared objects' exports so they cannot interpose on
    # another BLAS loaded in the same process.
    bash "${FAISS_ROOT}/tuned/openblas_build.sh" "${GPU_TUNED_VARIANT}" || exit 1
    OPENBLAS_STATIC="${GPU_TUNED_BUILD_ROOT}/openblas/lib/libopenblas.a"
    echo "OpenBLAS library: ${OPENBLAS_STATIC}"

    CMAKE_ARGS+=(
        -DFAISS_ENABLE_MKL=OFF
        -DBLAS_LIBRARIES="${OPENBLAS_STATIC}"
        -DLAPACK_LIBRARIES="${OPENBLAS_STATIC}"
        -DCMAKE_SHARED_LINKER_FLAGS="-Wl,--exclude-libs,ALL"
        -DCMAKE_MODULE_LINKER_FLAGS="-Wl,--exclude-libs,ALL"
        -DCMAKE_PREFIX_PATH="${CUDA_HOME}${CUVS_PREFIX_PATH_EXTRA}"
        "${CUVS_DIR_ARGS[@]}"
    )

    # Redirect all output to a log file inside the build dir (gb10 convention).
    mkdir -p "$BUILD_DIR"
    exec > >(tee "$BUILD_DIR/build.log") 2>&1
else
    # RTX 40/50: Intel MKL.
    MKL_ROOT="${GPU_TUNED_MKL_ROOT}"
    MKL_INCLUDE_DIR="${MKL_INCLUDE_DIR:-$MKL_ROOT/include}"
    MKL_LIB="${MKL_LIB:-$MKL_ROOT/lib/libmkl_rt.so}"
    LD_LIBRARY_PATH="$CUDA_HOME/lib64:$LD_LIBRARY_PATH"
    export LD_LIBRARY_PATH

    # Conda auto-detect (Windows/Git Bash only -- skip on Linux/WSL)
    if [[ "$OSTYPE" != "linux-gnu"* ]] && [ -z "${CONDA_PREFIX:-}" ]; then
        user_home="${USERPROFILE:-/c/Users/$USERNAME}"
        for candidate in \
            "$user_home/miniconda3" \
            "$user_home/anaconda3" \
            "/c/ProgramData/miniconda3" \
            "/c/ProgramData/Anaconda3"
        do
            if [ -d "$candidate" ]; then
                CONDA_PREFIX="$candidate"
                export CONDA_PREFIX
                break
            fi
        done
    fi

    if [ ! -f "$MKL_LIB" ]; then
        for candidate in \
            "$MKL_ROOT/lib/libmkl_rt.so" \
            "$MKL_ROOT/lib/intel64/libmkl_rt.so" \
            "$MKL_ROOT/libmkl_rt.so" \
            "$MKL_ROOT/lib/libmkl_rt.dylib" \
            "$MKL_ROOT/lib/intel64/libmkl_rt.dylib" \
            "$MKL_ROOT/Library/lib/mkl_rt.lib"
        do
            [ -f "$candidate" ] && { MKL_LIB="$candidate"; break; }
        done
    fi
    if [ ! -f "$MKL_LIB" ]; then
        echo "ERROR: MKL runtime library not found." >&2
        echo "Checked MKL_LIB=$MKL_LIB and fallback paths under MKL_ROOT=$MKL_ROOT" >&2
        echo "Set MKL_ROOT or MKL_LIB to your Intel MKL installation." >&2
        exit 1
    fi
    if [ ! -d "$MKL_INCLUDE_DIR" ] && [ -d "$MKL_ROOT/Library/include" ]; then
        MKL_INCLUDE_DIR="$MKL_ROOT/Library/include"
    fi
    if [ ! -d "$MKL_INCLUDE_DIR" ]; then
        echo "ERROR: MKL include directory not found at: $MKL_INCLUDE_DIR" >&2
        echo "Set MKL_INCLUDE_DIR to your Intel MKL include path." >&2
        exit 1
    fi

    CMAKE_PREFIX_PATH="$CUDA_HOME;$MKL_ROOT"
    [ -n "${CONDA_PREFIX:-}" ] && CMAKE_PREFIX_PATH="$CMAKE_PREFIX_PATH;$CONDA_PREFIX"
    CMAKE_PREFIX_PATH="${CMAKE_PREFIX_PATH}${CUVS_PREFIX_PATH_EXTRA}"

    CMAKE_ARGS+=(
        -DBLA_VENDOR=Intel10_64lp
        -DMKL_ROOT="$MKL_ROOT"
        -DMKL_INCLUDE_DIR="$MKL_INCLUDE_DIR"
        -DMKL_LIBRARIES="$MKL_LIB"
        -DBLAS_LIBRARIES="$MKL_LIB"
        -DLAPACK_LIBRARIES="$MKL_LIB"
        -DCMAKE_PREFIX_PATH="$CMAKE_PREFIX_PATH"
        "${CUVS_DIR_ARGS[@]}"
    )
fi

echo "[1/3] Verifying CUDA installation..."
command -v nvcc &>/dev/null || { echo "ERROR: nvcc not found. Please set CUDA_HOME correctly." >&2; exit 1; }
echo "CUDA compiler: $(nvcc --version | grep -E 'release|version')"

echo "[2/3] Configuring with CMake..."
# pip wheels (librmm, rmm, libucx, ...) install CMake packages into user site-packages, and
# find_package searches there. Ignore those prefixes so rmm, rapids_logger and nvtx3 resolve
# from the cuvs release package alone (the same fix as raft and cuvs, see tuned-common).
gpu_tuned_warn_pip_cmake_packages
rm -rf "$BUILD_DIR"
cmake -B "$BUILD_DIR" "${CMAKE_ARGS[@]}" \
    "-DCMAKE_IGNORE_PREFIX_PATH=$(gpu_tuned_cmake_ignore_pip_prefixes)" \
    -Unvtx3_DIR \
    .
# Fail if any *_DIR in the cache points into a pip wheel (it would resolve at build time and
# be missing from consumers' view of the package).
gpu_tuned_verify_no_pip_cmake_deps "${BUILD_DIR}/CMakeCache.txt" || exit 1

# Verify what CUB/Thrust/libcudacxx actually resolved to, not just what we
# asked for -- the explicit pin above is best-effort (only applies when
# CUDA_HOME bundles its own CCCL copy; older toolkits might not), so check
# the real outcome via CMakeCache.txt rather than trusting the pin
# blindly. gpu_tuned_verify_pin_honored runs FIRST and is unconditionally
# fatal on any override (a rejected pin is itself the real signal
# something's wrong, regardless of whether the fallback happens to land
# on an acceptable version) -- gpu_tuned_verify_cccl_toolkit_match after
# it is a secondary, version-level diagnostic for cases where no pin was
# ever attempted (e.g. CUDA_HOME had no bundled CCCL at all). The "CCCL"
# umbrella package itself is deliberately excluded here too -- see the
# pin loop's comment above for why its own _DIR resolution doesn't
# reflect what's actually compiled against.
if [[ "$FAISS_ENABLE_CUVS" == "ON" ]]; then
    for _cccl_pkg in CUB Thrust libcudacxx; do
        # Match BOTH :PATH= (find_package's own cache type) and
        # :UNINITIALIZED= (the type an explicit `-D<var>=...` command-line
        # pin creates, unlike find_package's own :PATH -- confirmed
        # empirically our CUB/Thrust/libcudacxx pins landed as
        # UNINITIALIZED, not PATH). `|| true`: no match is a real,
        # legitimate outcome (e.g. this package was never pinned/found at
        # all), not a script-fatal condition -- grep's own exit 1 on no
        # match must not trip `set -e` here, or the whole verification
        # loop silently vanishes with zero output, which is exactly what
        # happened the first time this ran.
        _cccl_dep_dir="$(grep -oP "^${_cccl_pkg}_DIR:(PATH|UNINITIALIZED)=\K.*" "${BUILD_DIR}/CMakeCache.txt" 2>/dev/null || true)"
        gpu_tuned_verify_pin_honored "${_cccl_pkg}" "${CCCL_PINNED_DIR[${_cccl_pkg}]:-}" "${_cccl_dep_dir}" || exit 1
        gpu_tuned_verify_cccl_toolkit_match "${_cccl_dep_dir}" "${_cccl_pkg}" "${FAISS_CUDA_VER}" || exit 1
    done
    unset _cccl_pkg _cccl_dep_dir
fi

echo "[3/3] Building libraries..."
num_jobs=${FAISS_BUILD_JOBS:-$(gpu_tuned_jobs)}
echo "Using $num_jobs parallel jobs"
# shellcheck disable=SC2086
make -C "$BUILD_DIR" -j"$num_jobs" ${GPU_TUNED_MAKE_TARGETS}

FAISS_VERSION="$(grep -m1 -A2 '^project(faiss' CMakeLists.txt | grep -oP 'VERSION\s+\K[0-9.]+')"

# Verify + stamp the built libraries BEFORE cmake --install, so the staged
# copy (what actually ships) already carries both the confirmed-good
# checks and the embedded build-info section -- a plain file copy
# preserves objcopy's added ELF section.
MAIN_LIB="$BUILD_DIR/faiss/libfaiss-${GPU_TUNED_VARIANT}-${FAISS_CUDA_TAG}.so"
C_LIB="$BUILD_DIR/c_api/libfaiss_c-${GPU_TUNED_VARIANT}-${FAISS_CUDA_TAG}.so"

# libfaiss (MAIN_LIB) has real .cu sources -- verify arch + CUDA compat,
# then stamp. libfaiss_c (C_LIB) is a pure C++ wrapper with zero .cu
# sources of its own (confirmed: c_api/CMakeLists.txt only ever
# target_link_libraries(faiss_c PRIVATE faiss), never compiles device
# code directly) -- it correctly has NO embedded cubins at all, so
# gpu_tuned_verify_arch does not apply to it. Confirmed empirically: a
# real build hit exactly this false-positive the first time this ran.
if [[ -f "$MAIN_LIB" ]]; then
    gpu_tuned_verify_arch "$MAIN_LIB" "${GPU_TUNED_CUDA_ARCH}" || exit 1
    gpu_tuned_verify_cuda_compat "$MAIN_LIB" "${FAISS_CUDA_VER}" || exit 1
    embed_build_info "$MAIN_LIB" "${GPU_TUNED_VARIANT}" "faiss" "${FAISS_VERSION}+${FAISS_CUDA_TAG}" "${GPU_TUNED_HW_LABEL}"
fi
if [[ -f "$C_LIB" ]]; then
    embed_build_info "$C_LIB" "${GPU_TUNED_VARIANT}" "faiss" "${FAISS_VERSION}+${FAISS_CUDA_TAG}" "${GPU_TUNED_HW_LABEL}"
fi

mkdir -p "${STAGE_DIR}/"
cmake --install "$BUILD_DIR" --prefix "${STAGE_DIR}/" --config Release

# cmake --install omits avx512 variants on x86 (rtx40/rtx50); copy manually.
if [[ "${GPU_TUNED_VARIANT}" != "gb10" ]]; then
    cp -f "$BUILD_DIR/faiss/libfaiss_avx512.so" "${STAGE_DIR}/lib/" 2>/dev/null || true
    cp -f "$BUILD_DIR/c_api/libfaiss_c_avx512.so" "${STAGE_DIR}/lib/" 2>/dev/null || true
fi

# GB10 links its BLAS and LAPACK statically: no shipped library may need a system BLAS, LAPACK or the Fortran runtime,
# and none may export the BLAS symbols (they would interpose on another BLAS in the same process).
if [[ "${GPU_TUNED_BLAS}" == "openblas" ]]; then
    for so in "${STAGE_DIR}"/lib/libfaiss*.so; do
        if readelf -d "${so}" | grep -E 'NEEDED.*\[(libopenblas|libblas|liblapack|libgfortran)' >/dev/null; then
            echo "ERROR: ${so} needs a system BLAS, LAPACK or Fortran library:" >&2
            readelf -d "${so}" | grep NEEDED >&2
            exit 1
        fi
        if nm -D --defined-only "${so}" | grep -E ' (sgemm_|sgetrf_|ssyev_|dgemm_)$' >/dev/null; then
            echo "ERROR: ${so} exports BLAS symbols; link OpenBLAS with --exclude-libs." >&2
            exit 1
        fi
    done
    echo "OK: no faiss library needs a system BLAS, LAPACK or libgfortran, and none exports BLAS symbols"
    # OpenBLAS is linked into the shipped libraries, so its (BSD 3-clause) license ships with them.
    mkdir -p "${STAGE_DIR}/share/licenses/openblas"
    cp -f "${GPU_TUNED_BUILD_ROOT}/openblas/LICENSE" "${STAGE_DIR}/share/licenses/openblas/LICENSE"
    cp -f "${GPU_TUNED_BUILD_ROOT}/openblas/build-info.txt" "${STAGE_DIR}/share/licenses/openblas/BUILD_INFO.txt"
fi

echo ""
echo "========================================="
echo "✓ C++ library build complete (${GPU_TUNED_HW_LABEL})"
echo "========================================="
echo "Libraries built in: $BUILD_DIR/faiss/"
echo "  libfaiss-${GPU_TUNED_VARIANT}-${FAISS_CUDA_TAG}.so    (main C++ library)"
echo "  libfaiss_c-${GPU_TUNED_VARIANT}-${FAISS_CUDA_TAG}.so  (C API wrapper)"
echo "Staged in: ${STAGE_DIR}/"
