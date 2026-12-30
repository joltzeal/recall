#!/bin/zsh
set -eu
# RTK is optional on clean checkouts and GitHub-hosted runners.
if ! command -v rtk >/dev/null; then
  function rtk() { "$@" }
fi
cd "${0:A:h}/.."
configuration=${1:-release}
[[ "$configuration" == release || "$configuration" == debug ]] || exit 2

version=${RECALL_VERSION:-$(rtk plutil -extract CFBundleShortVersionString raw Packaging/Info.plist)}
repository=${RECALL_REPOSITORY-${GITHUB_REPOSITORY:-joltzeal/recall}}
[[ "$version" =~ '^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$' ]] || exit 2
if [[ -n "$repository" ]]; then
  [[ "$repository" =~ '^[a-zA-Z0-9-]+/[a-zA-Z0-9_-][a-zA-Z0-9_.-]*$' ]] || exit 2
fi
if [[ "${RECALL_BUILT:-0}" != 1 ]]; then
  # Swift Build generates resource accessors that look inside Contents/Resources.
  rtk swift build --build-system swiftbuild -c "$configuration" --product Recall --disable-automatic-resolution
fi
bin=".build/$configuration"
stage=$(rtk mktemp -d "$PWD/.build/Recall-package.XXXXXXXX")
function cleanup() {
  if [[ -d "$stage/previous.app" && ! -e .build/Recall.app ]]; then
    rtk mv "$stage/previous.app" .build/Recall.app || return 1
  fi
  rtk rm -rf "$stage"
}
trap cleanup EXIT
bundle="$stage/Recall.app/Contents"
rtk mkdir -p "$bundle/MacOS" "$bundle/Resources" "$stage/icon"
rtk cp "$bin/Recall" "$bundle/MacOS/Recall"
for resource in GRDB_GRDB Recall_RecallContracts Recall_RecallDesignSystem \
                textual_Textual swiftui-math_SwiftUIMath SwiftStreamingMarkdown_SwiftStreamingMarkdown \
                HighlightSwift_HighlightSwift iosMath_iosMath; do
  rtk ditto "$bin/$resource.bundle" "$bundle/Resources/$resource.bundle"
done
for localization in Packaging/*.lproj; do
  rtk ditto "$localization" "$bundle/Resources/${localization:t}"
done
rtk xcrun actool Packaging/Recall.icon --compile "$stage/icon" \
  --output-format human-readable-text --output-partial-info-plist "$stage/icon/asset.plist" \
  --app-icon Recall --enable-on-demand-resources NO --target-device mac \
  --minimum-deployment-target 15.0 --platform macosx
rtk install -m 644 "$stage/icon/Assets.car" "$bundle/Resources/Assets.car"
rtk install -m 644 Packaging/Recall.icns "$bundle/Resources/Recall.icns"
rtk cp Packaging/Info.plist "$bundle/Info.plist"
rtk plutil -replace CFBundleShortVersionString -string "$version" "$bundle/Info.plist"
if [[ -n "$repository" ]]; then
  rtk plutil -insert RecallUpdateRepository -string "$repository" "$bundle/Info.plist"
fi
if [[ -n "${GITHUB_RUN_NUMBER:-}" ]]; then
  rtk plutil -replace CFBundleVersion -string "$GITHUB_RUN_NUMBER" "$bundle/Info.plist"
fi
rtk install -m 644 LICENSE "$bundle/Resources/Recall-LICENSE.txt"
rtk install -m 644 .build/checkouts/GRDB.swift/LICENSE "$bundle/Resources/GRDB-LICENSE.txt"
for dependency in textual swiftui-math swift-concurrency-extras SwiftStreamingMarkdown SwiftUI-Shimmer iosMath equatable; do
  rtk install -m 644 ".build/checkouts/$dependency/LICENSE" "$bundle/Resources/$dependency-LICENSE.txt"
done
rtk install -m 644 .build/checkouts/highlightswift/LICENSE.md "$bundle/Resources/HighlightSwift-LICENSE.md"
rtk install -m 644 .build/checkouts/swift-cmark/COPYING "$bundle/Resources/swift-cmark-COPYING.txt"
rtk install -m 644 .build/checkouts/swift-markdown/LICENSE.txt "$bundle/Resources/swift-markdown-LICENSE.txt"
rtk install -m 644 .build/checkouts/swift-markdown/NOTICE.txt "$bundle/Resources/swift-markdown-NOTICE.txt"
rtk codesign --force --sign - "$stage/Recall.app"
rtk codesign --verify --strict "$stage/Recall.app"
if [[ "${RECALL_DMG:-0}" == 1 ]]; then
  image="Recall-$version-macOS-$(rtk uname -m).dmg"
  rtk mkdir -p "$stage/disk"
  rtk ditto "$stage/Recall.app" "$stage/disk/Recall.app"
  rtk ln -s /Applications "$stage/disk/Applications"
  rtk hdiutil create -volname Recall -srcfolder "$stage/disk" -format UDZO "$stage/$image"
  rtk hdiutil verify "$stage/$image"
  (
    cd "$stage"
    rtk shasum -a 256 "$image" > "$image.sha256"
    rtk shasum -a 256 -c "$image.sha256"
  )
  rtk mkdir -p .build/distribution
  rtk mv "$stage/$image" "$stage/$image.sha256" .build/distribution/
fi
if [[ -d .build/Recall.app ]]; then
  rtk mv .build/Recall.app "$stage/previous.app"
fi
rtk mv "$stage/Recall.app" .build/Recall.app
