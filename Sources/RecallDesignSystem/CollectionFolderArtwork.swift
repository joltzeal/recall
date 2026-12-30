import SwiftUI
import RecallContracts

struct CollectionFolderLayout {
    let columns: Int
    let width: CGFloat

    init(available: CGFloat) {
        let gap = ControlMetrics.collectionCardGap
        let fit = (available + gap) / (ControlMetrics.collectionFolderMinimum + gap)
        columns = max(1, Int(fit))
        let fitted = (available + gap) / CGFloat(columns) - gap
        width = max(1, min(ControlMetrics.collectionFolderMaximum, fitted))
    }

    static func thumbnail(at index: Int, count: Int, raised: Bool) -> (x: CGFloat, y: CGFloat, angle: Double) {
        let middle = index == count - 1 && count != 2
        let spread: CGFloat = count == 2 ? 0.14 : 0.23
        let side: CGFloat = index == 0 ? -1 : 1
        let angle: Double = count == 2 ? 4 : 6
        let y: CGFloat = middle ? 0.38 : 0.43
        return (middle ? 0.5 : 0.5 + side * spread, y - (raised ? 0.075 : 0),
                middle ? -1.5 : Double(side) * (angle + (raised ? 2 : 0)))
    }
}

private struct CollectionFolderOutline: Shape {
    func path(in rect: CGRect) -> Path {
        // All four corners and the shoulder of the tab share a continuous silhouette.
        var path = Path()
        path.move(to: CGPoint(x: 0, y: 25))
        path.addQuadCurve(to: CGPoint(x: 25, y: 0), control: .zero)
        path.addLine(to: CGPoint(x: 94, y: 0))
        path.addCurve(to: CGPoint(x: 137, y: 21), control1: CGPoint(x: 114, y: 0), control2: CGPoint(x: 115, y: 21))
        path.addLine(to: CGPoint(x: 275, y: 21))
        path.addQuadCurve(to: CGPoint(x: 300, y: 46), control: CGPoint(x: 300, y: 21))
        path.addLine(to: CGPoint(x: 300, y: 193))
        path.addQuadCurve(to: CGPoint(x: 275, y: 218), control: CGPoint(x: 300, y: 218))
        path.addLine(to: CGPoint(x: 25, y: 218))
        path.addQuadCurve(to: CGPoint(x: 0, y: 193), control: CGPoint(x: 0, y: 218))
        path.closeSubpath()
        return path.applying(CGAffineTransform(scaleX: rect.width / 300, y: rect.height / 218))
    }
}

struct CollectionFolderArtwork<Contents: View, Label: View>: View {
    @Environment(\.recallTheme) private var theme
    @Environment(\.accessibilityReduceTransparency) private var opaque
    let width: CGFloat
    var raised = false
    var targeted = false
    var editing = false
    @ViewBuilder let contents: () -> Contents
    @ViewBuilder let label: () -> Label

    var body: some View {
        let height = width / ControlMetrics.collectionFolderAspect
        let outline = CollectionFolderOutline()
        let face = RoundedRectangle(cornerRadius: ControlMetrics.collectionFolderRadius, style: .continuous)
        let inset = ControlMetrics.collectionFolderInset
        ZStack(alignment: .bottomLeading) {
            outline.fill(Palette.folderBack)
                .overlay(outline.stroke(targeted ? Palette.focus : Palette.outline,
                                        lineWidth: targeted ? 2 : ControlMetrics.hairline))
            contents()
            face.fill(Palette.folderFace(theme))
                .background {
                    if opaque {
                        face.fill(Palette.input)
                    } else {
                        face.fill(.ultraThinMaterial)
                    }
                }
                .overlay(face.fill(Palette.writingSurface))
                .overlay(face.strokeBorder(targeted ? Palette.focus : Palette.folderRim,
                                           lineWidth: targeted ? 2 : ControlMetrics.hairline))
                .frame(height: editing ? max(height * 0.7, 92) : height * (raised ? 0.495 : 0.55))
            label()
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(inset)
        }
        .frame(width: width, height: height)
        .recallAnimation(Motion.folderReveal, value: raised)
        .recallAnimation(Motion.slide, value: editing)
    }
}

struct CollectionFolderFan: View {
    let model: Workbench
    let group: CollectionGroup
    let width: CGFloat
    let raised: Bool

    var body: some View {
        let thumbnails = Array(group.members.prefix(3).reversed())
        let height = width / ControlMetrics.collectionFolderAspect
        let shape = RoundedRectangle(cornerRadius: ControlMetrics.collectionFolderThumbnailRadius, style: .continuous)
        ZStack {
            ForEach(thumbnails, id: \.id) { row in
                let index = thumbnails.firstIndex { $0.id == row.id } ?? 0
                let slot = CollectionFolderLayout.thumbnail(at: index, count: thumbnails.count, raised: raised)
                thumbnail(row)
                    .frame(width: width * 0.46, height: height * 0.51)
                    .background(Palette.canvas)
                    .clipShape(shape)
                    .overlay(shape.strokeBorder(Palette.folderRim, lineWidth: ControlMetrics.hairline))
                    .shadow(color: Palette.railShade, radius: ControlMetrics.collectionFolderShadow, y: 2)
                    .rotationEffect(.degrees(slot.angle))
                    .position(x: width * slot.x, y: height * slot.y)
                    .transition(.offset(y: height * 0.38).combined(with: .opacity))
            }
        }
        .frame(width: width, height: height)
        .clipped()
        .recallAnimation(Motion.folderReveal, value: thumbnails.map(\.id))
        .accessibilityHidden(true)
    }

    @ViewBuilder private func thumbnail(_ row: WorkspaceRecord) -> some View {
        if row.values["previewAspect"] != nil, !row.hasSiteIconPreview {
            CollectionCover(model: model, row: row)
        } else {
            VStack(spacing: 4) {
                Glyph.mark(row.collectionKind.symbol)
                Text(verbatim: row.displayCollectionTitle)
                    .font(ContentFont.small).lineLimit(1).truncationMode(.middle)
            }
            .padding(.horizontal, 5)
            .offset(y: -width * 0.05)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Palette.icon.opacity(0.16))
        }
    }
}

struct CollectionFolderDraft: View {
    enum Phase { case idle, naming, awaitingDrop }

    let width: CGFloat
    let targeted: Bool
    @Binding var phase: Phase
    @Binding var name: String
    let save: () -> Void
    let cancel: () -> Void
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false
    @FocusState private var focused: Bool

    var body: some View {
        Group {
            if phase != .idle {
                CollectionFolderArtwork(width: width, raised: targeted, targeted: targeted, editing: phase == .naming) {
                    EmptyView()
                } label: {
                    if phase == .naming {
                        VStack(spacing: 6) {
                            RecallTextField(L10n.text("文件夹名称"), text: $name)
                                .focused($focused)
                                .onSubmit(save)
                                .task {
                                    // Let AppKit finish replacing the tapped button in the key view loop.
                                    await Task.yield()
                                    if !Task.isCancelled { focused = true }
                                }
                                .onExitCommand(perform: cancel)
                            HStack(spacing: 6) {
                                RecallButton(action: save) {
                                    Text(L10n.text("创建")).frame(maxWidth: .infinity)
                                }
                                .buttonStyle(PrimaryButton())
                                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                                RecallButton(action: cancel) {
                                    Text(L10n.text("取消")).frame(maxWidth: .infinity)
                                }
                                .buttonStyle(Pill())
                            }
                        }
                    } else {
                        HStack {
                            RecallButton { phase = .naming } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(verbatim: name).font(ContentFont.title).lineLimit(1)
                                    Text(L10n.text("拖入卡片以保存")).font(ContentFont.caption).foregroundStyle(Palette.muted)
                                }.frame(maxWidth: .infinity, alignment: .leading)
                            }.buttonStyle(FlatButton(.quiet))
                            IconButton("X", L10n.text("取消"), box: .compact, action: cancel)
                        }
                    }
                }
            } else {
                RecallButton { phase = .naming } label: {
                    let outline = CollectionFolderOutline()
                    VStack(alignment: .leading, spacing: 7) {
                        Glyph("Plus", 18)
                        Text(L10n.text("新建文件夹")).font(ContentFont.heading)
                    }
                    .padding(ControlMetrics.collectionFolderInset)
                    .frame(width: width, height: width / ControlMetrics.collectionFolderAspect, alignment: .bottomLeading)
                    .background(outline.fill(targeted || hovered ? Palette.hover : .clear))
                    .overlay(outline.stroke(targeted ? Palette.focus : Palette.folderRim,
                                            style: StrokeStyle(lineWidth: 1.5, dash: [5, 5])))
                    .foregroundStyle(hovered || targeted ? Palette.ink : Palette.muted)
                }
                .buttonStyle(FlatButton(.quiet))
                .recallHover($hovered, enabled: enabled)
                .recallAnimation(Motion.hover, value: hovered)
            }
        }
        .recallAnimation(Motion.reveal, value: phase)
    }
}
