import Foundation
import Testing
@testable import Postie

@Suite("Marketing filter")
struct MarketingFilterTests {
    @Test func hidesOnlyGmailPromotions() {
        #expect(MarketingFilter.hides(["INBOX", "CATEGORY_PROMOTIONS"], isOn: true))
        #expect(!MarketingFilter.hides(["INBOX", "CATEGORY_PERSONAL"], isOn: true))
        #expect(!MarketingFilter.hides(["INBOX", "CATEGORY_UPDATES", "CATEGORY_SOCIAL"], isOn: true))
        #expect(!MarketingFilter.hides(["INBOX", "CATEGORY_PROMOTIONS"], isOn: false))
    }

    @Test func inboxQueryLeavesOutPromotionsOnlyWhenOn() {
        #expect(MarketingFilter.inboxQueryTerm(isOn: true) == "-category:promotions")
        #expect(MarketingFilter.inboxQueryTerm(isOn: false) == nil)
    }

    @Test func hiddenMailIsFoundInTheInbox() {
        #expect(MarketingFilter.hiddenMailQuery == "in:inbox category:promotions")
        #expect(MarketingFilter.hiddenUnreadQuery.contains("is:unread"))
    }
}
