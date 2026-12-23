# toolbox-assets

Downloadable **data artefacts and external-tool binaries** for
[RAVEN](https://github.com/CompMetEng/RAVEN) (MATLAB),
[raven-toolbox](https://github.com/CompMetEng/raven-toolbox) (Python),
[GECKO](https://github.com/CompMetEng/GECKO) (MATLAB) and
[geckopy](https://github.com/CompMetEng/geckopy) (Python).

This repository hosts the large files those tools fetch on demand — KEGG reference
data, prebuilt HMM libraries, and the BLAST+/DIAMOND/HMMER binaries — as **GitHub
Release assets**, indexed by a single [`manifest.json`](manifest.json). Keeping them
here (instead of attached to the code repositories) keeps the code releases clean,
isolates the assets' upstream licenses, and gives the MATLAB and Python tools
one shared, versioned source of truth.

It was `SysBioChalmers/raven-data` until October 2026; GitHub redirects the old
URLs here.

> The HMM libraries are ~140–160 MB each — past GitHub's 100 MB per-file git limit —
> so they can only live as release assets, never committed into a repo's tree.

## What's here

| Kind | Tags | Contents |
|---|---|---|
| **KEGG data** | `kegg118`, … | reference-model + tables (`*_core.tar.gz`), `*_taxonomy.gz`, prokaryote/eukaryote HMM libraries (`*.hmm.gz`) |
| **Binaries** | `blast-<v>`, `diamond-<v>`, `hmmer-<v>` | per-platform ZIPs `<bundle>-<version>-<os>-<arch>.zip` (executables + license + any runtime DLL) |
| **PolytopeSampler** | `polytopesampler-v<N>`, `polytopesolver-v<N>` | solver of the constrained Riemannian Hamiltonian Monte Carlo sampler (RAVEN `sampleCRHMC`, raven-toolbox `sample_crhmc`): per-platform ZIPs `polytopesampler[-openmp]-v<N>-<os>-<arch>.zip` (MATLAB mex files) and `polytopesolver[-openmp]-v<N>-<os>-<arch>.zip` (shared libraries for Python), with the GPL, QD, AMD and METIS licences and a `VERSION` file; the `-openmp` ZIPs exist for Linux x86_64 |
| **MEX solvers** | `glpkmex-<v>`, `scipmex-<v>`, `highsmex-<v>`, `libsbmlmex-<v>` | MATLAB interfaces of GLPK, SCIP (with SoPlex), HiGHS and libSBML for RAVEN (`downloadRavenBinaries`): per-platform ZIPs `<bundle>-<version>-<os>-<arch>.zip` with the mex file, the MATLAB wrapper and the licence texts; the solver libraries are linked statically |
| **Transporters** | `transporters-<date>` | transporter Pfam HMMs and the TCDB DIAMOND database, with TCDB substrates and ChEBI relations (raven-toolbox) |
| **BRENDA** | `brenda-<release>-<build>` | kcat, specific activity and molecular weight tables, screened kcat measurements with sequences and substrates, and combination parameters (GECKO, geckopy); `<build>` counts rebuilds from the same BRENDA release |
| **Manifest** | `manifest-v<N>` (+ [`manifest.json`](manifest.json) on `main`) | the index: every asset's URL + SHA256 + size |

## How the versioning works (no duplication)

Each artefact has its **own immutable release tag**, versioned by its *upstream*
version — `blast-2.17.0`, `diamond-2.1.17`, `hmmer-3.4.0`, `hmmer-3.3.2` (native
Windows), `kegg118`. An asset is uploaded **once** under its tag and **never
re-uploaded**. When a tool bumps (say DIAMOND → 2.1.18) you publish a *new* tag
`diamond-2.1.18` with only that tool's ZIPs; every other tag is untouched.

There is **no single "toolbox-assets version"**. The role of "a snapshot of the whole
set" is played by **`manifest.json`** (tiny text), versioned as `manifest-v1`,
`manifest-v2`, … — bumped only when the *pointer set* changes. The binaries
themselves are stored once and merely re-referenced across manifest versions.

`manifest_version` inside the JSON is the **schema** version (see
[`manifest.schema.json`](manifest.schema.json)), independent of the content snapshot.

## How consumers use it

Both tools read the same `manifest.json` and verify every file's SHA256 after
download:

- **raven-toolbox (Python)** bakes a pinned snapshot of the manifest into its
  default registries (`raven_toolbox.data` / `raven_toolbox.binaries`), so a given
  code release always fetches the exact, checksum-verified assets it was tested
  against. `RAVEN_PYTHON_MANIFEST=<url|path>` overrides it with a newer manifest.
- **RAVEN (MATLAB)** downloads the KEGG HMM libraries from the corresponding
  `kegg<NNN>` release.

Pinning is by `(tag, asset, sha256)`, so the two tools coordinate **through the
manifest**, not by matching version numbers.

## Publishing (maintainers)

Assets are produced and published from **raven-toolbox**'s scripts:

```bash
# in the raven-toolbox checkout:
python scripts/build_binary_bundles.py        # -> dist/binaries/*.zip (from RAVEN's vetted binaries)
python scripts/build_kegg_artefacts.py ...     # -> kegg<NNN>_*.{tar.gz,hmm.gz,gz}

# upload to this repo's releases (idempotent; skips assets already present):
python scripts/publish_to_toolbox_assets.py binaries --dir dist/binaries
python scripts/publish_to_toolbox_assets.py release --tag kegg118 --dir <kegg dir>
python scripts/publish_to_toolbox_assets.py release --tag manifest-v1 data/manifest.json
```

See `docs/maintenance/maintaining_binaries.md` and `maintaining_kegg_data.md` in
raven-toolbox for the full procedure. Per-asset upstream sources and checksums are
in [`PROVENANCE-binaries.txt`](PROVENANCE-binaries.txt),
[`PROVENANCE-polytopesampler.txt`](PROVENANCE-polytopesampler.txt), and those of the MEX
solver bundles in [`PROVENANCE-solver-mex.txt`](PROVENANCE-solver-mex.txt).

### MEX bundles for GLPK and SCIP

The workflow `build-solver-mex.yml` (manual start only) compiles the MATLAB interfaces of
GLPK ([glpkmex](https://github.com/blegat/glpkmex)) and SCIP
([MatlabSCIPInterface](https://github.com/scipopt/MatlabSCIPInterface), with SoPlex as LP
solver) on Linux x86_64, macOS Apple silicon, macOS Intel and Windows x86_64. The libraries
are linked statically, so a bundle holds the MEX file, the MATLAB wrapper and the licence
texts and needs no installed solver. Every MEX file is loaded in MATLAB and solves a small LP
and MILP before it is packed. The ZIPs `glpkmex-<glpk version>-<os>-<arch>.zip` and
`scipmex-<scip version>-<os>-<arch>.zip` and a SHA-256 table are uploaded as workflow
artifacts; nothing is released. `scripts/build_solver_mex.m` does the compiling, testing and
packing.

### MEX bundle for HiGHS

The workflow `build-highs-mex.yml` (manual start only) compiles the MATLAB interface of HiGHS
([HiGHSMEX](https://github.com/savyasachi/HiGHSMEX), MIT licence, not part of the HiGHS
distribution) on Linux x86_64, macOS Apple silicon, macOS Intel and Windows x86_64. HiGHS is
built from the release tarball without HiPO, BLAS and zlib and linked statically, so a bundle
needs no installed solver. The Linux file is built in the same glibc 2.28 container as the GLPK
and SCIP files. Every MEX file is loaded in MATLAB and solves a small LP and MILP before it is
packed. The ZIP `highsmex-<highs version>-<os>-<arch>.zip` holds `highsmex.<mexext>`,
`callhighs.m` (the only supported entry point), `highsoptset.m`, `verHiGHSMEX.m` and the licence
texts; the interface for the irreducible infeasible subsystem (`callhighs_iis`) is not included.
The macOS files require macOS 13.4 or later. The ZIPs and a SHA-256 table are uploaded as
workflow artifacts; nothing is released. `scripts/build_highs_mex.m` does the compiling,
testing and packing.

### MEX bundle for libSBML

The workflow `build-libsbml-mex.yml` (manual start only) compiles the MATLAB interface of
[libSBML](https://github.com/sbmlteam/libsbml) (LGPL-2.1, `TranslateSBML` and `OutputSBML`) on
Linux x86_64, macOS Apple silicon, macOS Intel and Windows x86_64. The sources are in this
repository: `third_party/libsbml` (version 5.22.0, with the stable packages `comp`, `distrib`,
`fbc`, `groups`, `layout`, `multi`, `qual`, `render` and `spatial`), `third_party/expat` (Expat
2.11.0, the XML parser) and `third_party/zlib` (zlib 1.4, for compressed SBML files). Compressed
`.bz2` files are not supported. `scripts/vendor_libsbml.py` copies the sources from the pinned
release archives after checking their SHA-256 sums (`--dry-run` lists what it would write); to
change a version, edit the table in that script and run it. `scripts/build_libsbml_libs.sh` builds
the three static libraries, the Linux files are compiled in the same glibc 2.28 container as the
solver files (`scripts/build_libsbml_manylinux.sh`), and `scripts/build_libsbml_mex.m` compiles the
other platforms, tests and packs. Every file is loaded in MATLAB, imports and exports the small
model `tests/libsbml/minimal.xml` (with the Flux Balance Constraints package) and reports its
libSBML version before it is packed. The ZIP `libsbmlmex-<libsbml version>-<os>-<arch>.zip` holds
the package folder `+raven_sbml` with `TranslateSBML.<mexext>` and `OutputSBML.<mexext>`, called as
`raven_sbml.TranslateSBML` and `raven_sbml.OutputSBML`, so that a libSBML of the same name on the
MATLAB path is never called. The MATLAB files that the compiled files call by name (`isoctave`,
`getStructure`, `isSBML_Model` and others) are in `+raven_sbml/private`; a file that is missing
there ends MATLAB instead of raising an error. Two of them, `getStructureFieldnames` and
`getDefaultValues`, are also callable as `raven_sbml.getStructureFieldnames` and
`raven_sbml.getDefaultValues` (forwarders that RAVEN's `exportModel` uses). The licence texts and `VERSION.txt` sit next to the
package folder. The macOS files require macOS 13.4 or later. The ZIPs and a SHA-256 table are
uploaded as workflow artifacts; nothing is released.

## Building the PolytopeSampler bundles (maintainers)

The releases `polytopesampler-v1` and `polytopesolver-v1` hold the bundles of version `v1`
(upstream commit f85505c with the changes of the RAVEN copy). The version is the one in the
`VERSION` file, in the asset names and in RAVEN's `downloadPolytopeSolver` and raven-toolbox's
manifest entries. The Linux files are built in a manylinux container with glibc 2.28, with
libstdc++ and libgcc linked statically: the mex files need glibc 2.25 or newer and the libraries
glibc 2.27 or newer, and the OpenMP bundles also need libgomp. Compilers, run ids and checksums
are in [`PROVENANCE-polytopesampler.txt`](PROVENANCE-polytopesampler.txt).

The C++ source of the solver is in this repository (see [polytope-solver/README.md](polytope-solver/README.md)): the
upstream solver in `third_party/PolytopeSamplerMatlab`, our patch and C interface in `polytope-solver`, and AMD and
METIS in `third_party/order`. Both workflows below assemble it with `scripts/prepare_polytope_source.py`.

The workflow [`build-polytopesampler.yml`](.github/workflows/build-polytopesampler.yml)
compiles the solver on the platform it is meant for, so that the file extension
(`mexa64`, `mexmaca64`, `mexmaci64`, `mexw64`) is the one of the MATLAB that loads it. It
starts only by hand: **Actions** tab, **Build PolytopeSampler solver bundles**, **Run
workflow**, with the inputs `raven_ref` (branch, tag or commit of CompMetEng/RAVEN with
the sampler code that the tests run; default `develop`), `version` (the `VERSION` file and the
asset names; must equal the version in RAVEN's `downloadPolytopeSolver`) and
`matlab_release`.

Each platform job runs [`scripts/build_polytopesampler.m`](scripts/build_polytopesampler.m)
(serial build everywhere, OpenMP build on Linux), loads every compiled file, unpacks the
ZIPs and runs the RAVEN tests `tSampling` and `tPolytopeSampler` against them, then uploads
the ZIPs as the artifact `polytopesampler-<platform>`. A last job uploads
`polytopesampler-checksums` with `SHA256SUMS.txt` and `manifest-platforms.json` (the
`platforms` blocks for the manifest entries). The workflow creates no release and changes no
file of this repository; publishing the ZIPs and the manifest stays a separate step.

### Shared libraries of the PolytopeSampler solver (Python)

The workflow `build-polytope-library.yml` (manual start only) compiles the C interface of the
PolytopeSampler solver (`polytope_solver_c.h`, folder `polytope-solver`) into shared libraries that Python loads
with `ctypes`, on Linux x86_64, macOS Apple silicon, macOS Intel and Windows x86_64. The input is
`version` (default `v1`).
The Linux files of both workflows are compiled by `scripts/build_polytopesampler_linux_manylinux.sh` in
the manylinux container, which also checks the symbol versions that they need.
`scripts/build_polytope_library.py` compiles with Clang (macOS) or MSVC (Windows), tests every file, and packs the ZIPs `polytopesolver-<version>-<os>-<arch>.zip`
(serial, every platform) and `polytopesolver-openmp-<version>-linux-x86_64.zip`. A ZIP holds
`libpolytopesolver{0,1,4}.<ext>` (AVX2 and FMA), `libpolytopesolver{0,1,4}SSE.<ext>`, `VERSION`, `LICENSE`,
`COPYING-qd`, `COPYING-amd`, `COPYING-metis` and `README.txt`; the Apple silicon ZIP has the first set only, built with plain arrays,
and on Intel macOS the files with the AVX2 names contain no AVX2 instructions. Each library exports
`polytope_cpu_features` and `polytope_cpu_supports_avx2`, so Python needs no separate feature detection.

The tests are in `tests/polytope_library`: `make_reference.m` runs the mex solver on small random
systems (some of them ill-conditioned, so that lanes run in double-double precision) and saves inputs and outputs to `reference.mat`;
`test_polytope_library.py` loads the libraries and compares `decompose`, `solve`, `logdet`,
`leverageScoreComplement`, `diagL` and `L` with them (tolerances in the docstring), and
`polytopesolver.py` is the `ctypes` binding it uses. The test needs numpy and scipy, not MATLAB.
The workflow runs it on each platform and uploads the ZIPs and a checksum table; it creates no
release and changes no manifest.

## Licensing

This repo's own text (README, manifest) is provided as-is. **Each asset carries its
upstream license**, included inside the ZIP / recorded in the manifest: BLAST+
(public domain, NCBI), DIAMOND (GPL-3.0-only), HMMER (BSD-3-Clause), GLPK and glpkmex
(GPL-3.0), SCIP and SoPlex (Apache-2.0), MatlabSCIPInterface (BSD-2-Clause), PolytopeSampler
(GPL-3.0-only; the QD library under the modified BSD licence of LBNL, SuiteSparse AMD under
BSD-3-Clause, METIS under Apache-2.0). KEGG-derived
data is redistributed under permission from KEGG and is subject to KEGG's terms.
