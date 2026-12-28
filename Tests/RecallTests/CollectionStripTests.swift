import Foundation
@testable import RecallDesignSystem
import Testing

@MainActor @Test func collectionToolbarAdaptsToSpaceWithoutChangingPinnedOrder() {
    let custom: [CollectionFacet] = [.provider, .tag, .dimensions, .source, .rating, .folder]
    #expect(CollectionFilterBar.visibleFacets([], width: 900).isEmpty)
    #expect(CollectionFilterBar.visibleFacets(custom, width: 155).isEmpty)
    let narrow = CollectionFilterBar.visibleFacets(custom, width: 320)
    #expect(!narrow.isEmpty && narrow.count < custom.count)
    #expect(narrow == custom.prefix(narrow.count))
    #expect(CollectionFilterBar.visibleFacets(custom, width: 900) == custom[...])
}

@Test func collectionTagStripLeavesRoomForRemainingCount() {
    let names = ["JPEG", "doc", "这是一条很长的标签，用来验证卡片的收起状态", "参考"]
    #expect(CollectionStrip.visibleTags([], width: 240).isEmpty)
    #expect(CollectionStrip.visibleTags(names, width: 180) == names.prefix(2))
    #expect(CollectionStrip.visibleTags(names, width: 800) == names[...])
    let batch = names + (0..<100).map { "标签\($0)" }
    #expect(CollectionStrip.visibleTags(batch, width: 130) == names.prefix(1))
    #expect(CollectionStrip.visibleTags(Array(names.dropFirst(2)), width: 130).isEmpty)
}
