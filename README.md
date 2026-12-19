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
in [`PROVENANCE-binaries.txt`](PROVENANCE-binaries.txt).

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

## Licensing

This repo's own text (README, manifest) is provided as-is. **Each asset carries its
upstream license**, included inside the ZIP / recorded in the manifest: BLAST+
(public domain, NCBI), DIAMOND (GPL-3.0-only), HMMER (BSD-3-Clause), GLPK and glpkmex
(GPL-3.0), SCIP and SoPlex (Apache-2.0), MatlabSCIPInterface (BSD-2-Clause). KEGG-derived
data is redistributed under permission from KEGG and is subject to KEGG's terms.
