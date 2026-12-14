import Foundation
import Testing
@testable import MochiKit

private func unit(_ i: Int, _ noise: Float = 0) -> [Float] {
    var v = [Float](repeating: 0, count: 8)
    v[i] = 1
    v[(i + 1) % 8] = noise
    return v
}

@Test func liveVoicesJoinCloseAndSplitFar() {
    var live = LiveVoices(known: [])
    #expect(live.assign(unit(0), seconds: 6) == "s1")
    #expect(live.assign(unit(0, 0.2), seconds: 5) == "s1")
    #expect(live.assign(unit(3), seconds: 8) == "s2")
    #expect(live.assign(unit(3, 0.1), seconds: 2) == "s2")
    #expect(live.count == 2)
}

@Test func shortCaptionsNeverStartAVoice() {
    var live = LiveVoices(known: [])
    #expect(live.assign(unit(0), seconds: 0.5) == nil)
    #expect(live.assign(unit(0), seconds: 2) == nil)
    #expect(live.assign(unit(0), seconds: 5) == "s1")
    // Far away but too short to be sure it is someone new: stays with the closest voice.
    #expect(live.assign(unit(5), seconds: 3) == "s1")
    #expect(live.count == 1)
}

@Test func liveVoicesNameKnownPeopleButNeverMe() {
    let kay = Voice(name: "Kay Fischer", prints: [.init(callID: "old", speakerID: "s1", vector: unit(3))])
    let me = Voice(name: "Me", prints: [.init(callID: "old", speakerID: "s2", vector: unit(0))])
    var live = LiveVoices(known: [kay, me])
    _ = live.assign(unit(0), seconds: 6)
    _ = live.assign(unit(3, 0.05), seconds: 6)
    #expect(live.names() == ["s2": "Kay Fischer"])
}
