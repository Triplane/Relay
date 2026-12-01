# Vendored BorderBeamKit

BorderBeamKit from [Libraries.dev](https://github.com/Jakubantalik/Libraries.dev)
at `9a42e88847dab0ac145733f15cf90535e9cb59ab`, MIT (`LICENSE`, from
`packages/border-beam/LICENSE`), used as a local Swift package for the beam
around the Agent prompt field. SwiftUI and Metal only, no I/O.

Copied from `packages/border-beam/ports/ios/BorderBeamKit/`: `Package.swift`,
`README.md`, `Sources/` and `Tests/BorderBeamKitTests/BeamSpecTests.swift`.
Left out: `snapshot.sh` and `Tests/BorderBeamKitTests/SnapshotTests.swift`
(parity snapshots against the upstream web demo). Nothing else from that
repository is used; its model files are under a separate license and must not
be added.

The upstream repository has no usable version tags, so the commit is the
version. Its Metal shader is compiled by Xcode's build system, so build through
`xcodebuild`, not `swift build`.

## Patches

None.

## Files

SHA-256 of each file as copied:

```
915a283980628a0ca9e7b423ebafc6f3a0fa1e630ff17d34e59034808d92011c  LICENSE
bc180d71501583b29659f870d4d901089e06d3efddd2657bc49a410995b5aa5f  Package.swift
57cf1d4496a66808786a587abb176b04a2f75e5b3446be32c40434ac12794b9c  README.md
2c3dee84e3ac29358531dee47bdb262572694604c844f715936de7f9ed694a95  Sources/BorderBeamKit/BeamAnimation.swift
8de65a9a8e8e15647f998fa52e89364bb86fc52d55adcb8e951cbc08c1a6af65  Sources/BorderBeamKit/BeamColorMatrix.swift
6ab13fedd7b1bf5ee8b0483cdd0edf063248f6d824c72680ac0b24925824eaf7  Sources/BorderBeamKit/BeamFrozenTime.swift
6209835e4bc1ccb2478145485ea36fbe1bd1f8c053d427c56cad4d3e6e3ab83c  Sources/BorderBeamKit/BeamShaders.metal
fac1fbefcff0d0bb43e70a783fb3857e023abbf7aa463e1928dea08ff3f62c0c  Sources/BorderBeamKit/BeamSpec.swift
af633613a57a8dce2942f515b51d4102ccafc9301bf0ba4d19ac1cfd0f08e7ac  Sources/BorderBeamKit/BeamTuning.swift
6500b0025c20e7752fbe38532a6e082d401f31de02d5ac924c2dd4976be9ac14  Sources/BorderBeamKit/BeamTypes.swift
131abe17cc4be0fecf7649997bb5f34108bcb96026e53bc0c2d613dbd054f714  Sources/BorderBeamKit/BorderBeam.swift
d74c3a0270d8a24123592674557264d4cfeb1432f2edc37104154d1cd0e71f04  Sources/BorderBeamKit/LineBeamLayers.swift
94bf4f1d007796a721618746b987643ffc927f803cb4427b48f99e31f98e2dd8  Sources/BorderBeamKit/PulseBeamLayers.swift
fbeb911d4576efd2a2fc697014f1209c1b727db3fd7204d21f6dfa6115d72a45  Sources/BorderBeamKit/PulseDriver.swift
390e8bac9bc10e7ea0ba5069c0967286c8b792c710ac0a0cda4f17099844d18f  Sources/BorderBeamKit/Resources/beam-spec.json
54c6b9a6ce58aa7b9e9c805bd84941f39193abdc2ad6988e0691bbfb460e6135  Sources/BorderBeamKit/RotateBeamLayers.swift
4b0b60ae74f210172cedc694d673bc0da1fe9ec07cd99c3453bd968e32962c49  Tests/BorderBeamKitTests/BeamSpecTests.swift
```

To update, review the upstream changes to these files, copy them from a new
commit, and update the commit and hashes here.
