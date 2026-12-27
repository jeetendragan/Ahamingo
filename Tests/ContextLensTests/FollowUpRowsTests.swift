import CoreGraphics
import Testing
@testable import ContextLens

struct FollowUpRowsTests {
    @Test func neverMoreThanTwoRowsAndNothingOverlaps() {
        for widths in [[200], [200, 210], [200, 210, 190], [520, 90, 90, 90], [90, 520, 300]] as [[CGFloat]] {
            let f = TwoRows.frames(widths.map { CGSize(width: $0, height: 26) }, spacing: 6)
            #expect(Set(f.map(\.minY)).count <= 2)
            #expect(f.map(\.width) == widths)
            for i in f.indices { for j in f.indices where j > i { #expect(!f[i].intersects(f[j])) } }
            if f.count > 1 { #expect(f[0].minX == 0 && f[1].minX == 0 && f[0].minY < f[1].minY) }
        }
    }
}
