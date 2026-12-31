# Antgrid licensing map

This map applies to the repository revision that contains it. Earlier revisions,
tags and releases keep the licences under which they were published: the first
commit that changes the root `LICENSE.md` to MPL-2.0 is the relicensing boundary
for most of the tree, and the first commit that changes `relay/LICENSE.md` and
`web/LICENSE.md` from the Elastic License 2.0 to MPL-2.0 is the boundary for
those two directories.

| Path | Licence |
| --- | --- |
| First-party source and documentation, except the rows below | [Mozilla Public License 2.0](LICENSE.md) |
| Product-identifying names and artwork listed in `BRAND-ASSETS-LICENSE.md` | [Antgrid Brand Assets Licence](BRAND-ASSETS-LICENSE.md) |
| `app/assets/fonts/` | SIL Open Font License 1.1 (`app/assets/fonts/OFL.txt`) |
| Third-party dependencies, fonts, artwork, native binaries, and vendored code | Their existing upstream terms; see [THIRD-PARTY.md](THIRD-PARTY.md) |

The repository uses standard `MPL-2.0`; Exhibit B is not attached. MPL obligations attach at file
level to covered files and modifications to those files. Merely using Antgrid
does not license or impose terms on user projects, prompts, company source,
separately written plugins, or independent larger works.

The bridge contains separately licensed third-party components, including the
Anthropic Agent SDK. Describing the complete bridge executable as exclusively
MPL-2.0 is therefore inaccurate; its bundled notices distinguish Antgrid's MPL
files from embedded dependencies.

`REUSE.toml`, SPDX headers, and `npm run check:licenses` are the machine-readable
counterpart to this map. The nearest scoped licence controls where one exists.

MPL-2.0 does not require a per-file notice — §3.1 is satisfied by `LICENSE.md`
and this map — so `REUSE.toml` is the declaration for the tree and in-file SPDX
headers are optional. `check:licenses` rejects a header that disagrees with this
map.
