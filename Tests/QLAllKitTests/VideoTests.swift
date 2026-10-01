import Foundation
import Testing
@testable import QLAllKit
@testable import QLAllVideoKit

@Suite struct ContactSheetPlanTests {

    @Test func implausibleChaptersAreIgnored() {
        let chapters = (0..<12).map { VideoChapter(start: Double($0) * 1e12, end: Double($0 + 1) * 1e12, title: "c\($0)") }
            + [VideoChapter(start: .nan, end: 1, title: "nan"), VideoChapter(start: -5, end: 1, title: "neg")]
        let plan = ContactSheetPlan.make(duration: 0, chapters: chapters)
        #expect(!plan.slots.contains { $0.time.plausibleSeconds == nil })
    }

    @Test func evenSpreadForLongVideoWithoutChapters() {
        let plan = ContactSheetPlan.make(duration: 7_200, chapters: [])
        #expect(plan.slots.count == ContactSheetPlan.maximumSlots)
        #expect(!plan.fromChapters)
    }

    @Test func singleFrameIsTheThumbnailFrame() {
        // Anything the sheet shows as one picture is the picture Finder shows.
        for duration in [4.0, 30, 61, 120] {
            let plan = ContactSheetPlan.make(duration: duration, chapters: [])
            #expect(plan.slots.count == 1)
            #expect(plan.slots[0].time == RepresentativeFrame.time(duration: duration))
        }
    }

    @Test func representativeFrameRules() {
        #expect(RepresentativeFrame.time(duration: 0) == 0)
        #expect(RepresentativeFrame.time(duration: .nan) == 0)
        #expect(RepresentativeFrame.time(duration: 4) == 2)        // short clip: midpoint
        #expect(RepresentativeFrame.time(duration: 60) == 6)       // 10 %
        #expect(RepresentativeFrame.time(duration: 7_200) == 90)   // never deeper than 90 s
    }

    @Test func frameCountFollowsLength() {
        #expect(ContactSheetPlan.evenCount(duration: 60) == 1)
        #expect(ContactSheetPlan.evenCount(duration: 180) == 2)
        #expect(ContactSheetPlan.evenCount(duration: 7_200) == ContactSheetPlan.maximumSlots)
        #expect(ContactSheetPlan.maximumSlots == 12)
    }

    @Test func timecodeSurvivesHostileValues() {
        #expect(VideoDocument.timecode(9e18) == "--:--")
        #expect(VideoDocument.timecode(271) == "4:31")
    }
}

@Suite struct TransportStreamGuardTests {

    @Test func typeScriptIsRefused() throws {
        let fixture = try Fixture()
        let url = try fixture.file("main.ts", String(repeating: "export const x = 1;\n", count: 30))
        #expect(throws: QLAllError.self) { try TransportStreamGuard.check(url) }
    }

    @Test func realTransportStreamPasses() throws {
        let fixture = try Fixture()
        var packet = [UInt8](repeating: 0xFF, count: 188)
        packet[0] = 0x47
        let url = try fixture.file("rec.ts", Data(packet + packet))
        #expect(throws: Never.self) { try TransportStreamGuard.check(url) }
    }
}
