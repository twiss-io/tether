import Testing
import Foundation
@testable import RemoteClient

@Test func orbitMotionRespectsQuietAndReducedMotion() {
    #expect(OrbitPose.sample(seconds: 4, working: false, level: 0) == .rest)
    #expect(OrbitPose.sample(seconds: 1, working: true, level: 1, reduced: true) == .rest)
    #expect(OrbitPose.sample(seconds: 0, working: false, level: 3) == OrbitPose.sample(seconds: 0, working: false, level: 1))
    #expect(OrbitPose.sample(seconds: 0, working: false, level: 0.8).scale > 1)
}

@Test func orbitCompletesASeamlessCycle() {
    let a = OrbitPose.sample(seconds: 0, working: true, level: 0)
    let b = OrbitPose.sample(seconds: OrbitPose.period, working: true, level: 0)
    #expect(a == b)
    #expect(a != OrbitPose.sample(seconds: 0.8, working: true, level: 0))
}

@Test func orbitLaunchSettlesAndReleasesTheScreen() {
    let start = OrbitLaunch(seconds: 0)
    #expect(start.trace == 0 && start.sweep == 0 && start.title == 0)
    let hold = OrbitLaunch(seconds: 1.15)
    #expect(hold.trace == 1 && hold.sweep == 1 && hold.fill == 1)
    #expect(hold.title == 1 && hold.opacity == 1)
    #expect(OrbitLaunch(seconds: OrbitLaunch.duration).opacity == 0)
}

@Test func orbitDrawPrecedesRingAndRipple() {
    let early = OrbitLaunch(seconds: 0.3)
    #expect(early.trace > 0 && early.fill == 0 && early.sweep == 0)
    let mid = OrbitLaunch(seconds: 0.8)
    #expect(mid.fill == 1 && mid.sweep > 0 && mid.sweep < 1 && mid.pulse == 0)
    #expect(OrbitLaunch(seconds: 1).pulse > 0)
}

@Test func orbitEchoRespondsToVoiceAndLoops() {
    let quiet = EchoRing(seconds: 0, index: 1, level: 0)
    let loud = EchoRing(seconds: 0, index: 1, level: 1)
    #expect(loud.radius > quiet.radius && loud.opacity > quiet.opacity)
    #expect(EchoRing(seconds: 1 / 0.64, index: 0, level: 1).opacity == 0)
}
