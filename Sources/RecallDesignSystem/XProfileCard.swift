import AppKit
import SwiftUI
import RecallContracts

extension WorkspaceRecord {
    var hasXCard: Bool {
        let kind = webResource
        return kind == .profile || kind == .post
    }

    var xDestination: URL? {
        if let profile = xProfileLink { return URL(string: profile.identity) }
        return postLink
    }

    var analysisTitle: String {
        switch webResource {
        case .post: L10n.text("分析推文")
        case .profile: L10n.text("分析博主")
        case .repository: L10n.text("分析仓库")
        default: L10n.text("分析网页")
        }
    }

    var refreshTitle: String {
        switch webResource {
        case .post: L10n.text("刷新推文")
        case .profile: L10n.text("刷新博主资料")
        default: L10n.text("重新读取网页资料")
        }
    }

    var profileWebsite: URL? {
        values["meta.website"].flatMap(XProfileLink.website)
    }

    var profileName: String {
        if let name = values["sourceTitle"], !name.isEmpty { return name }
        return xAuthorHandle ?? title
    }

    var profileVerification: String? {
        switch values["meta.verification"] {
        case "organization", "business": L10n.text("认证组织")
        case "government": L10n.text("政府认证")
        case nil: nil
        default: L10n.text("已认证")
        }
    }
}

struct XProfileCard: View {
    let model: Workbench
    let row: WorkspaceRecord
    var layout: CollectionLayout?
    var width: CGFloat = 0
    @State private var avatar: NSImage?
    @State private var banner: NSImage?

    private var expanded: Bool { layout == nil }
    private var hasBanner: Bool { row.values["meta.banner"] != nil }
    private var portraitSize: CGFloat { expanded ? 76 : 52 }

    var body: some View {
        let sideBySide = layout == .list && width >= 440
        let columns = sideBySide ? AnyLayout(HStackLayout(alignment: .top, spacing: 18))
                                 : AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
        columns {
            header.frame(width: sideBySide ? 178 : nil)
            details.padding(.trailing, sideBySide ? 24 : 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: "\(row.id.key)-\(row.revision)") {
            avatar = nil
            banner = nil
            guard hasBanner || row.values["previewAspect"] != nil,
                  let reader = model.workspace.collectionReader as? any XPostImageReading,
                  let images = try? await reader.postImages(for: row.id, revision: row.revision),
                  !Task.isCancelled else { return }
            avatar = images["media0"].flatMap(NSImage.init(data:))
            banner = images["banner"].flatMap(NSImage.init(data:))
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let caption = row.postCaption, caption != row.profileName, !expanded {
                Text(verbatim: caption).font(ContentFont.heading).foregroundStyle(Palette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            let bio = row.profileBio
            if !bio.isEmpty {
                XCardText(text: bio, expanded: expanded)
            }
            facts
            statistics
            if let layout {
                XCardInsights(model: model, row: row, layout: layout)
                HStack {
                    if !row.stars.isEmpty { Text(row.stars).foregroundStyle(Palette.gold) }
                    Spacer(minLength: 0)
                    CollectionTime(row: row)
                }.font(ContentFont.caption).foregroundStyle(Palette.muted)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 0) {
            if hasBanner {
                Palette.action.aspectRatio(3, contentMode: .fit)
                    .overlay {
                        if let banner {
                            Image(nsImage: banner).resizable().scaledToFill().accessibilityLabel(L10n.text("主页横幅"))
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: ControlMetrics.rowRadius))
            }
            HStack(alignment: .bottom, spacing: 8) {
                Group {
                    if let avatar {
                        Image(nsImage: avatar).resizable().scaledToFill().accessibilityLabel(L10n.text("博主头像"))
                    } else {
                        Text(verbatim: String(row.profileName.drop(while: { $0 == "@" }).prefix(1)).uppercased())
                            .font(ContentFont.display).foregroundStyle(Palette.focus)
                            .frame(maxWidth: .infinity, maxHeight: .infinity).background(Palette.action)
                    }
                }
                .frame(width: portraitSize, height: portraitSize).clipShape(Circle())
                .overlay(Circle().strokeBorder(Palette.surface, lineWidth: 3))
                .padding(.leading, hasBanner ? 8 : 0)
                Spacer(minLength: 0)
                XCardStatus(row: row)
            }
            .padding(.top, hasBanner ? -portraitSize / 2 : 0)
            .padding(.trailing, hasBanner || expanded ? 0 : 24)
            HStack(spacing: 5) {
                if expanded {
                    RecordTitle(model: model, row: row, displayTitle: row.postCaption ?? row.profileName)
                } else {
                    Text(verbatim: row.profileName).font(ContentFont.title)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let verification = row.profileVerification {
                    Glyph("checkmark.seal.fill", 14).foregroundStyle(Palette.link)
                        .recallHelp(verification).accessibilityLabel(verification)
                }
                if row.values["meta.protected"] == "1" {
                    Glyph("lock.fill", 12).foregroundStyle(Palette.muted).recallHelp(L10n.text("受保护的账号"))
                }
            }.padding(.top, 5)
            if expanded, let caption = row.postCaption, caption != row.profileName {
                Text(verbatim: row.profileName).font(ContentFont.heading)
            }
            let handle = row.xAuthorHandle == row.profileName ? nil : row.xAuthorHandle
            let labels = [handle, row.xProfileLink?.tab?.label].compactMap { $0 }
            Text(verbatim: labels.isEmpty ? WebResource.profile.localizedLabel : labels.joined(separator: "  ·  "))
                .font(ContentFont.caption).foregroundStyle(Palette.muted)
                .fixedSize(horizontal: false, vertical: true).padding(.top, 2)
        }
    }

    private var facts: some View {
        let location = row.value("meta.location")
        return VStack(alignment: .leading, spacing: 5) {
            if !location.isEmpty {
                RecallLabel(location, symbol: "mappin", size: 12).fixedSize(horizontal: false, vertical: true)
            }
            if let url = row.profileWebsite, let host = url.host {
                if expanded {
                    RecallLink(destination: url) { RecallLabel(host, symbol: "link", size: 12) }
                        .recallHelp(url.absoluteString)
                } else {
                    RecallLabel(host, symbol: "link", size: 12).foregroundStyle(Palette.link)
                }
            }
            if expanded, !row.postDate.isEmpty {
                RecallLabel(L10n.text("%@ 加入 X", row.postDate), symbol: "calendar", size: 12)
            }
        }.font(ContentFont.caption).foregroundStyle(Palette.secondary)
    }

    private var statistics: some View {
        let fields = [("followers", L10n.text("粉丝")), ("following", L10n.text("关注")), ("posts", L10n.text("推文"))]
        return HStack(spacing: 6) {
            ForEach(fields, id: \.0) { key, label in
                if let number = Int(row.value("meta." + key)), number >= 0 {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: expanded ? number.formatted() : Self.count(number))
                            .font(expanded ? ContentFont.title : ContentFont.heading).monospacedDigit()
                            .lineLimit(1).minimumScaleFactor(0.75)
                        Text(label).font(ContentFont.caption).foregroundStyle(Palette.muted)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                        .recallHelp(label + " " + number.formatted())
                }
            }
        }
    }

    private static func count(_ value: Int) -> String {
        if AppLanguage.current == .english {
            return value.formatted(.number.notation(.compactName).locale(AppLanguage.current.locale))
        }
        guard value >= 10_000 else { return String(value) }
        let unit = value >= 100_000_000 ? 100_000_000 : 10_000
        let amount = Double(value) / Double(unit)
        return amount.formatted(.number.grouping(.never).precision(.fractionLength(0...1))) + (unit == 10_000 ? L10n.text("万") : L10n.text("亿"))
    }
}
