import Foundation
import Testing
import TuyaLocal

@testable import catLight

/// Stands in for the Core Audio tap: no audio, only counts starts and stops.
final class FakeAudioSource: MusicAudioSource {
    let ring: SampleRingBuffer
    let sampleRate = 44_100.0
    private let failure: SystemAudioTap.Failure?
    private(set) var started = 0
    private(set) var stopped = 0

    init(ring: SampleRingBuffer, failure: SystemAudioTap.Failure? = nil) {
        self.ring = ring
        self.failure = failure
    }

    func start() throws(SystemAudioTap.Failure) {
        if let failure { throw failure }
        started += 1
    }

    func stop() { stopped += 1 }
}

/// Hands out fake sources and remembers them, so tests can see every capture that was made.
final class MusicSources: @unchecked Sendable {
    var failure: SystemAudioTap.Failure?
    private(set) var made: [FakeAudioSource] = []

    func make(_ ring: SampleRingBuffer) -> MusicAudioSource {
        let source = FakeAudioSource(ring: ring, failure: failure)
        made.append(source)
        return source
    }
}

/// Host time for the tests: only moves when a test moves it.
final class ManualClock: @unchecked Sendable {
    var now: TimeInterval = 100
}

@MainActor
@Suite("Music mode in the app model")
struct MusicModeTests {
    static func make(lights: [(String, String)] = [("a", "Fita A"), ("b", "Fita B")]) async throws -> (Harness, MusicSources, ManualClock) {
        let sources = MusicSources()
        let clock = ManualClock()
        let harness = try await Harness.make(lights: lights, musicSource: { sources.make($0) }, musicClock: { clock.now })
        return (harness, sources, clock)
    }

    /// Reports steady 120 BPM music, with the next beat half a second after the clock's current time.
    static func feedSteadyMusic(_ h: Harness) {
        h.model.music?.receive([
            AnalysisFrame(time: 0, tempoBPM: 120, nextBeatTime: 0.5, loudness: 0.5, isSilent: false),
            AnalysisFrame(time: 0.02, tempoBPM: 120, nextBeatTime: 0.5, loudness: 0.6, isSilent: false),
        ])
    }

    @Test func framesReachEveryLightWithTheSameColour() async throws {
        let (h, _, clock) = try await Self.make()
        await h.connected("a")
        await h.connected("b")
        h.model.select(.all)
        h.model.toggleMusicMode()
        #expect(h.model.musicMode == .detecting)
        Self.feedSteadyMusic(h)
        h.model.music?.tick()

        let coloured = await eventually { await h.patches().filter { $0.patch[24] != nil }.count >= 2 }
        #expect(coloured)
        let patches = await h.patches().filter { $0.patch[24] != nil }
        let forA = patches.last { $0.ids == ["a"] }?.patch[24]
        let forB = patches.last { $0.ids == ["b"] }?.patch[24]
        #expect(forA != nil)
        #expect(forA == forB)  // one frame, the same colour on every light
        #expect(h.model.isMusicModeOn)
    }

    @Test func pickingASceneStopsTheModeAndAppliesIt() async throws {
        let (h, sources, _) = try await Self.make(lights: [("a", "Fita A")])
        await h.connected("a")
        h.model.toggleMusicMode()
        h.model.applyScene(LightScene.all[1])
        #expect(h.model.musicMode == nil)
        #expect(sources.made.last?.stopped == 1)
        #expect(await eventually { await h.patches().last?.patch[24] != nil })
    }

    @Test func turningTheLightOffStopsTheModeAndLeavesItOff() async throws {
        let (h, _, _) = try await Self.make(lights: [("a", "Fita A")])
        await h.connected("a")
        h.model.toggleMusicMode()
        h.model.setPower(false)
        #expect(h.model.musicMode == nil)
        #expect(await eventually { await h.patches().last?.patch == [20: .bool(false)] })
    }

    @Test func stoppingFromTheCardKeepsTheCurrentColour() async throws {
        let (h, sources, clock) = try await Self.make(lights: [("a", "Fita A")])
        await h.connected("a")
        h.model.toggleMusicMode()
        Self.feedSteadyMusic(h)
        h.model.music?.tick()
        #expect(await eventually { await h.patches().contains { $0.patch[24] != nil } })
        let shown = h.model.music?.lastApplied

        h.model.toggleMusicMode()
        #expect(h.model.musicMode == nil)
        #expect(sources.made.last?.stopped == 1)
        #expect(await eventually { await h.patches().last?.patch[24] != nil })
        #expect(await h.patches().last?.patch[20] == nil)  // the light is not switched off
        #expect(shown != nil)
    }

    @Test func permissionDeniedLeavesTheLightsAloneUntilGrantedLater() async throws {
        let (h, sources, clock) = try await Self.make(lights: [("a", "Fita A")])
        await h.connected("a")
        sources.failure = .permissionDenied
        h.model.toggleMusicMode()
        #expect(h.model.musicMode == .permissionNeeded)
        #expect(!h.model.isMusicModeOn)
        #expect(h.model.music?.isRunning == false)
        Self.feedSteadyMusic(h)
        h.model.music?.tick()
        try await Task.sleep(for: .milliseconds(150))
        #expect(await h.patches().isEmpty)  // no power-on and no colour

        sources.failure = nil
        h.model.toggleMusicMode()
        #expect(h.model.musicMode == .detecting)
    }

    @Test func wakingFromSleepRecreatesTheCaptureWhileTheModeIsOn() async throws {
        let (h, sources, _) = try await Self.make(lights: [("a", "Fita A")])
        await h.connected("a")
        h.model.toggleMusicMode()
        h.model.systemDidWake()
        #expect(sources.made.count == 2)
        #expect(sources.made[0].stopped == 1)
        #expect(sources.made[1].started == 1)
        #expect(h.model.isMusicModeOn)
    }

    @Test func quittingStopsCaptureAndTheModeIsOffAfterRelaunch() async throws {
        let (h, sources, _) = try await Self.make(lights: [("a", "Fita A")])
        await h.connected("a")
        h.model.toggleMusicMode()
        await h.model.shutdown()
        #expect(sources.made.last?.stopped == 1)
        #expect(h.model.musicMode == nil)

        let (relaunched, _, _) = try await Self.make(lights: [("a", "Fita A")])
        #expect(relaunched.model.musicMode == nil)
    }

    @Test func noSceneIsHighlightedWhileTheModeIsOn() async throws {
        let (h, _, _) = try await Self.make(lights: [("a", "Fita A")])
        await h.connected("a")
        h.model.applyScene(LightScene.all[1])
        #expect(h.model.activeSceneID != nil)
        h.model.toggleMusicMode()
        #expect(h.model.activeSceneID == nil)
    }

    @Test func theMenuBarColourFollowsEachFrameAtFullBrightness() async throws {
        let (h, _, _) = try await Self.make(lights: [("a", "Fita A")])
        await h.connected("a", dps: FakeDefaults.v2On)
        h.model.toggleMusicMode()
        h.model.applyMusicFrame(HSV(h: 200, s: 800, v: 300))
        #expect(h.model.indicatorColor?.hex == HSV(h: 200, s: 800, v: 1000).rgb.hex)
        h.model.applyMusicFrame(HSV(h: 20, s: 900, v: 150))
        #expect(h.model.indicatorColor?.hex == HSV(h: 20, s: 900, v: 1000).rgb.hex)
    }

    @Test func beatLeadFollowsTheSlowestLightsSendAckTime() async throws {
        let (h, _, _) = try await Self.make()
        await h.connected("a")
        await h.connected("b")
        h.model.select(.all)
        h.model.toggleMusicMode()
        #expect(h.model.music?.lead == MusicEngine.defaultLead)  // nothing acknowledged yet
        await h.manager.setAckEstimate(.milliseconds(180))
        #expect(await eventually { abs((h.model.music?.lead ?? 0) - 0.18) < 0.001 })
        h.model.toggleMusicMode()
        #expect(h.model.music?.lead == nil)  // the mode is off
    }
}
