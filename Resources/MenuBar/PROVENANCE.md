# Provenance — the menu bar app's icons

Dozable's own icon set (the toy bulldozer, the owner's final pick, 2026-12-02), made with the workspace's icon builder
and copied here byte for byte — nothing in this repository renders them. Source: `dozable-kit/icon/final/` at commit
`2a19886213da7aebee035106a4d1dfc940371b56`. To change one, replace it from the icon set and update this table
(`AssembleAppTests.testTheIconsAreTheRecordedCopies` compares every file with it). `Scripts/assemble-app.sh` copies them
into the bundle: `AppIcon.icns` → `Contents/Resources/AppIcon.icns`, `StatusIcons/*` → `Contents/Resources/StatusIcons/`.

The menu bar images are 26 × 18 pt (52 × 36 px at @2x — the app reads the size from the file), coloured, NOT template
images: `<state>-dark` is drawn for a dark menu bar, `<state>-light` for a light one; `template` is the one-colour
fallback. The dashboard's icons come from the same set: `Sources/DozableWeb/WebSource/icons/PROVENANCE.json`.

| File | From | sha256 |
|---|---|---|
| `AppIcon.icns` | `app/Dozable.icns` | `b775cd05933ea5cdd59884afc5bfea034feaea9e546ea60f776ae68208343973` |
| `StatusIcons/needs-you-dark.png` | `menubar/needs-you-dark.png` | `752197a5acc55c5b15947e9640fc788486917a8c5f428cddff45b4b28e191ed7` |
| `StatusIcons/needs-you-dark@2x.png` | `menubar/needs-you-dark@2x.png` | `0f58bd795b09be5e9a2d37ac777b35adbc23b140d270d37c9ba62a46321d2a79` |
| `StatusIcons/needs-you-light.png` | `menubar/needs-you-light.png` | `76f167919814577caf483dbc63cd7924d28d24bece3410c843a03125cf53d24a` |
| `StatusIcons/needs-you-light@2x.png` | `menubar/needs-you-light@2x.png` | `3ee044882c236796192bf6012f5ba9d44599e1f3d2d3b5eef1cdf32c5d21639c` |
| `StatusIcons/normal-dark.png` | `menubar/normal-dark.png` | `071a2cbc6ce988083c67bbaac3a8710fd72418b221f7aadbda1607768fe3c4e2` |
| `StatusIcons/normal-dark@2x.png` | `menubar/normal-dark@2x.png` | `77f1329d1272899fbc88a0a3f8f9360249577f25bb31bf6380d91ec1ea38104c` |
| `StatusIcons/normal-light.png` | `menubar/normal-light.png` | `3f3719b6386d9180665b56ac609de117b674ea0e214a1a1011e9f7e3ec2d2875` |
| `StatusIcons/normal-light@2x.png` | `menubar/normal-light@2x.png` | `8dc08f43a594f6f9ae0281e3907930cf655446f0dec057bfbdd9dd87aaf7c0cd` |
| `StatusIcons/problem-dark.png` | `menubar/problem-dark.png` | `68e57d337b5c8b1429917b8d911eb20565588d2c4836f922261726449f40eff2` |
| `StatusIcons/problem-dark@2x.png` | `menubar/problem-dark@2x.png` | `03d3e999deec6e52dfa2c51dc9f4fd67679451545b5f75c43bed835d8bc00343` |
| `StatusIcons/problem-light.png` | `menubar/problem-light.png` | `269361572b6b58d63dc0526f37e674ffb0a8142b95e52e0307f04ea190b31c90` |
| `StatusIcons/problem-light@2x.png` | `menubar/problem-light@2x.png` | `a1649033a42f48128d99a0fb8d0bdc4dac213a1ae3be2fd46ce8104d6b89aef1` |
| `StatusIcons/running-dark.png` | `menubar/running-dark.png` | `0d97ede09f6bbc88a9e744c2fc2d06bd76500e5d508bc0362f2144f7a4f7a0fa` |
| `StatusIcons/running-dark@2x.png` | `menubar/running-dark@2x.png` | `32e6590008f89d3dab6b19dc0998c1f2b40ab8832b26c42b4e0401803d8fac53` |
| `StatusIcons/running-light.png` | `menubar/running-light.png` | `8c7cd1c8343b5a0e44240709f4b546187558d21fa90c0f7f8ad84c4499e28fc1` |
| `StatusIcons/running-light@2x.png` | `menubar/running-light@2x.png` | `020c5a95b178342f20fb6b1435868b5459d35d42114a9251eee8625bf2945e99` |
| `StatusIcons/stopped-dark.png` | `menubar/stopped-dark.png` | `f5f2285e9f4d37ee9352f8d33384039bccd617c410ed508fb03af595a3f79a66` |
| `StatusIcons/stopped-dark@2x.png` | `menubar/stopped-dark@2x.png` | `474ad57460fc59bc24a3753c1236b883c5f9d97660915b747011082191939cc3` |
| `StatusIcons/stopped-light.png` | `menubar/stopped-light.png` | `efee71d1e84d8d575e1770ce691dcfe5bfd27181b862f8efcc7ddf85f9502259` |
| `StatusIcons/stopped-light@2x.png` | `menubar/stopped-light@2x.png` | `ddc081d72ec509d4e19b09a163d2cdd3143322b80af70b245d279e45168c170b` |
| `StatusIcons/template.png` | `menubar/template.png` | `0d2e368d0342c22c7060dde414a1b8da931ac530eed99a841d7b876e6f3b6b1a` |
| `StatusIcons/template@2x.png` | `menubar/template@2x.png` | `4c8d7af2409a284622ab96d8126b26c45cae27d073c660a4d80281beb9697b20` |
