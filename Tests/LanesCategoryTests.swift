import Testing
@testable import Postie

@Suite("Lanes categories")
struct LanesCategoryTests {
    @Test func labelNamesMapToCategories() {
        #expect(CategoryRules.placement(forLabelNamed: "Kunden") == .category(.clients))
        #expect(CategoryRules.placement(forLabelNamed: "Rechnungen") == .category(.finance))
        #expect(CategoryRules.placement(forLabelNamed: "Termine") == .category(.calendar))
        #expect(CategoryRules.placement(forLabelNamed: "Webroids/Account") == .category(.tools))
        #expect(CategoryRules.placement(forLabelNamed: "Projects") == .category(.projects))
        #expect(CategoryRules.placement(forLabelNamed: "Privat") == .category(.personal))
        #expect(CategoryRules.placement(forLabelNamed: "Newsletter") == .marketing)
        #expect(CategoryRules.placement(forLabelNamed: "Dringend") == nil)
    }

    @Test func categoryWinsOverMarketing() {
        let table: [String: CategoryPlacement] = ["L1": .category(.clients), "L2": .marketing]
        #expect(CategoryRules.placement(labelIDs: ["INBOX", "L1", "L2"], table: table) == .category(.clients))
        #expect(CategoryRules.placement(labelIDs: ["INBOX", "L2"], table: table) == .marketing)
        #expect(CategoryRules.placement(labelIDs: ["INBOX", "CATEGORY_PROMOTIONS"], table: table) == .marketing)
        #expect(CategoryRules.placement(labelIDs: ["INBOX"], table: table) == .category(.other))
    }
}
