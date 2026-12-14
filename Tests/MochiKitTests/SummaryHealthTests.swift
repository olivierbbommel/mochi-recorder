import Foundation
import Testing
@testable import MochiKit

// Made-up people and projects only.

@Test func goodNotesAreNotBroken() {
    let s = Summary(text: "Dana and Lee planned the harbour opening.",
                    topics: [.init(title: "Opening", lead: "The opening moves to 4:30 pm, ending near sunset.",
                                   points: ["Dana's 'plan B': rain tent.", "Lists like [a, b] are fine."])],
                    actionItems: [], provider: "Claude",
                    details: [.init(title: "Opening", lines: [.init(text: "Lee said \"we can do it\".", at: 12)])])
    #expect(!s.looksBroken)
}

@Test func emptyOverviewIsBroken() {
    let s = Summary(text: "  ", topics: [.init(title: "Opening", lead: "Fine.", points: [])],
                    actionItems: [], provider: "Claude")
    #expect(s.looksBroken)
}

@Test func nothingToShowIsBroken() {
    let s = Summary(text: "An overview.", topics: [], actionItems: [], provider: "Claude", details: [])
    #expect(s.looksBroken)
}

@Test func leakedJSONIsBroken() {
    // The shape of the broken notes from a long call: the schema's own syntax inside a lead.
    let s = Summary(text: "An overview.",
                    topics: [.init(title: "Day plan", lead: "Dancing outside until 11:30 pm.','points':[]}", points: [])],
                    actionItems: [], provider: "Claude")
    #expect(s.looksBroken)
    #expect(Summary.hasLeakedJSON(#"ends here", "points": ["#))
    #expect(!Summary.hasLeakedJSON("Dana said: 'yes', then left."))
}
