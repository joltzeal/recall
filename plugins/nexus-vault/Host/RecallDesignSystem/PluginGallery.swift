import SwiftUI
import RecallContracts

struct PluginPhoto: Hashable {
    let thumbnail: String
    let full: String

    static func photos(_ data: Values) -> [PluginPhoto] {
        var photos = [PluginPhoto]()
        while let key = data["image.\(photos.count)"], !key.isEmpty {
            photos.append(PluginPhoto(thumbnail: key, full: data["full.\(photos.count)"] ?? key))
        }
        if photos.isEmpty, let key = data["image"], !key.isEmpty {
            photos.append(PluginPhoto(thumbnail: key, full: key))
        }
        return photos
    }
}

struct PluginGallerySelection {
    let title: String
    let photos: [PluginPhoto]
    var index: Int
}

struct PluginGallery: View {
    let images: PluginImages
    let host: any PluginHosting
    let plugin: InstalledPlugin
    let title: String
    let photos: [PluginPhoto]
    let expand: (PluginGallerySelection) -> Void
    var fit = false
    @State private var index = 0

    var body: some View {
        if !photos.isEmpty {
            let selected = min(index, photos.count - 1)
            let photo = photos[selected]
            ZStack {
                RecallButton {
                    expand(PluginGallerySelection(title: title, photos: photos, index: selected))
                } label: {
                    PluginArtwork(images: images, host: host, plugin: plugin,
                                  path: fit ? photo.full : photo.thumbnail, fallback: fit ? photo.thumbnail : photo.full,
                                  fit: fit, reportFailure: true)
                        .id(photo).background(Palette.canvas)
                }.buttonStyle(FlatButton(.fitted, radius: 8))
                    .accessibilityLabel(L10n.text("放大图片 %@ / %@", "\(selected + 1)", "\(photos.count)"))
                if photos.count > 1 {
                    GalleryArrows(index: $index, count: photos.count).padding(.horizontal, 8)
                    VStack {
                        Spacer()
                        Text("\(selected + 1) / \(photos.count)").font(ContentFont.caption.monospacedDigit())
                            .padding(.horizontal, 8).padding(.vertical, 4).background(Palette.mediaControl, in: Capsule())
                    }.padding(.bottom, 8).allowsHitTesting(false)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .recallAnimation(Motion.change, value: selected)
        }
    }
}

private struct GalleryArrows: View {
    @Binding var index: Int
    let count: Int

    var body: some View {
        HStack {
            IconButton("chevron.left", L10n.text("上一张"), size: 14, tint: Palette.mediaInk) {
                index = (index + count - 1) % count
            }.background(Palette.mediaControl, in: Circle())
            Spacer()
            IconButton("chevron.right", L10n.text("下一张"), size: 14, tint: Palette.mediaInk) {
                index = (index + 1) % count
            }.background(Palette.mediaControl, in: Circle())
        }
    }
}

struct PluginLightbox: View {
    let images: PluginImages
    let host: any PluginHosting
    let plugin: InstalledPlugin
    @State var selection: PluginGallerySelection
    let close: () -> Void
    @FocusState private var focused: Bool
    @State private var retry = 0

    var body: some View {
        let photo = selection.photos[selection.index]
        ZStack {
            Palette.mediaScrim.onTapGesture(perform: close)
            VStack(spacing: 14) {
                HStack(spacing: 14) {
                    Text(verbatim: selection.title).font(ContentFont.heading).lineLimit(1)
                    Spacer()
                    Text("\(selection.index + 1) / \(selection.photos.count)").monospacedDigit()
                    IconButton("arrow.clockwise", L10n.text("重新加载图片"), size: 15) { retry += 1 }
                    IconButton("xmark", L10n.text("关闭图片"), size: 16, action: close)
                }
                PluginArtwork(images: images, host: host, plugin: plugin, path: photo.full,
                              fallback: photo.thumbnail, fit: true, reportFailure: true)
                    .id([photo.full, String(retry)]).allowsHitTesting(false)
                    .overlay {
                        if selection.photos.count > 1 {
                            GalleryArrows(index: $selection.index, count: selection.photos.count)
                        }
                    }
                if selection.photos.count > 1 { thumbnails }
            }.padding(20)
        }
        .background {
            Color.clear.frame(width: 1, height: 1)
                .focusable().focusEffectDisabled().focused($focused)
                .onAppear { focused = true }
        }
        .onExitCommand(perform: close)
        .onKeyPress(.leftArrow) { move(-1) }
        .onKeyPress(.rightArrow) { move(1) }
        .recallAnimation(Motion.change, value: selection.index)
    }

    private func move(_ step: Int) -> KeyPress.Result {
        let count = selection.photos.count
        selection.index = (selection.index + count + step) % count
        return .handled
    }

    private var thumbnails: some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 8) {
                    ForEach(selection.photos.indices, id: \.self) { index in
                        let photo = selection.photos[index]
                        RecallButton { selection.index = index } label: {
                            PluginArtwork(images: images, host: host, plugin: plugin, path: photo.thumbnail, fallback: photo.full)
                                .frame(width: 62, height: 46).clipShape(RoundedRectangle(cornerRadius: 6))
                                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(
                                    index == selection.index ? Palette.tones[2] : Palette.outline, lineWidth: 2))
                                .opacity(index == selection.index ? 1 : 0.6)
                        }.buttonStyle(FlatButton(.fitted)).accessibilityLabel(L10n.text("第 %@ 张", "\(index + 1)")).id(index)
                    }
                }.frame(minWidth: 0)
            }.frame(maxWidth: CGFloat(selection.photos.count * 70), maxHeight: 50).frame(height: 50)
                .onChange(of: selection.index, initial: true) { _, index in reader.scrollTo(index, anchor: .center) }
        }
    }
}
