import Foundation
import TuyaLocal

let usage = """
    Usage:
      tuya-probe <ip> <deviceID> <localKey> [--version 3.3|3.4|3.5] [--port 6668]
          Connects to a light, auto-detects the protocol version and prints its datapoints.
      tuya-probe <ip> <deviceID> <localKey> --stream [--version 3.3|3.4|3.5] [--port 6668]
          Sends 10 colour changes per second for 30 s and reports the send-to-ack time of each (the music mode's rate).
      tuya-probe --discover [seconds]
          Listens for Tuya UDP broadcasts (ports 6666, 6667, 7000) and prints announced devices (default 15 s).

    The local key is read from the command line only for probing; it is never logged.
    """

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

func describe(_ value: DPValue) -> String {
    switch value {
    case .bool(let b): return b ? "true" : "false"
    case .int(let i): return String(i)
    case .string(let s): return "\"\(s)\""
    }
}

func printDPs(_ dps: DPMap) {
    print("Datapoints:")
    for id in dps.keys.sorted() { print("  dp \(id) = \(describe(dps[id]!))") }
    let hasV2 = (20...24).allSatisfy { dps[$0] != nil }
    let hasLegacy = (1...5).allSatisfy { dps[$0] != nil }
    switch (hasV2, hasLegacy) {
    case (true, _): print("Profile: v2 (DPs 20–24: switch_led, work_mode, bright_value_v2, temp_value_v2, colour_data_v2)")
    case (_, true): print("Profile: legacy (DPs 1–5: switch, mode, bright, temp, colour)")
    default: print("Profile: unknown — record the DP map above in DEVICES.md")
    }
}

func runDiscovery(seconds: Int) async {
    let discovery = TuyaDiscovery()
    let status = discovery.start()
    if status.isUnavailable { fail("Discovery unavailable: \(status.failedPorts)") }
    if !status.failedPorts.isEmpty { print("Warning: could not bind \(status.failedPorts)") }
    print("Listening on UDP \(status.boundPorts) for \(seconds) s…")
    let stopper = Task {
        try? await Task.sleep(for: .seconds(seconds))
        discovery.stop()
    }
    var seen = Set<DiscoveredDevice>()
    for await d in discovery.devices where seen.insert(d).inserted {
        print("found id=\(d.deviceID) ip=\(d.ip) version=\(d.version?.rawValue ?? "?") product=\(d.productKey ?? "?")")
    }
    stopper.cancel()
    if seen.isEmpty { print("Nothing heard. Check Local Network permission and that the light is on this LAN.") }
}

/// Stops with a readable message for a failed connection.
func fail(for error: Error) -> Never {
    guard let error = error as? TuyaError else { fail("Error: \(error)") }
    switch error {
    case .invalidKey: fail("Error: invalid local key (or unsupported protocol version).")
    case .connectionRefused: fail("Error: connection refused — another app may hold the device's single local connection.")
    case .localNetworkDenied: fail("Error: Local Network permission denied for this terminal/app.")
    case .timeout: fail("Error: timed out — wrong IP, light off, or not on this LAN.")
    default: fail("Error: \(error)")
    }
}

/// Sends a colour change every 100 ms for 30 s and reports the send-to-ack time of each one.
/// This is the rate the music mode needs: stutter, dropped frames and the median latency decide how it feels.
func runStream(ip: String, port: UInt16, deviceID: String, key: String, version: TuyaVersion?) async {
    print("Connecting to \(ip):\(port) for a 10 Hz colour stream (300 changes, 30 s)…")
    let connected: (client: TuyaClient, result: DetectionResult)
    do {
        connected = try await VersionDetector.connect(host: ip, port: port, deviceID: deviceID, localKey: key, preferred: version)
    } catch {
        fail(for: error)
    }
    print("Protocol version: \(connected.result.version.rawValue)")
    let codec = LightCodec(profile: DPProfile.detect(from: connected.result.dps) ?? .v2)

    let clock = ContinuousClock()
    let interval = Duration.milliseconds(100)
    let frames = 300
    var acks: [Double] = []  // milliseconds
    var failures = 0
    var late = 0  // changes that could not start on their 100 ms slot
    let started = clock.now
    for index in 0..<frames {
        let slot = started.advanced(by: interval * index)
        try? await clock.sleep(until: slot)
        let hsv = HSV(h: (index * 7) % 360, s: 1000, v: 1000)
        let patch: DPMap = [codec.modeDP: .string("colour"), codec.colourDP: .string(codec.encodeColour(hsv))]
        let sent = clock.now
        do {
            try await connected.client.setDPs(patch)
            let elapsed = sent.duration(to: clock.now)
            acks.append(Double(elapsed.components.seconds) * 1000 + Double(elapsed.components.attoseconds) / 1e15)
        } catch {
            failures += 1
        }
        if clock.now > slot.advanced(by: interval) { late += 1 }
    }

    guard !acks.isEmpty else { fail("Error: no change was acknowledged.") }
    let sorted = acks.sorted()
    func percentile(_ p: Double) -> Double { sorted[min(sorted.count - 1, Int(p * Double(sorted.count - 1)))] }
    print(String(format: "Send-to-ack ms: median %.0f, p90 %.0f, max %.0f", percentile(0.5), percentile(0.9), percentile(1)))
    print("Changes: \(frames), acknowledged \(acks.count), failed \(failures), started late \(late)")
    print("Stutter: \(late) of \(frames) slots ran late (\(String(format: "%.1f", Double(late) * 100 / Double(frames)))%)")
    await connected.client.close()
}

func runProbe(arguments: [String]) async {
    var positional: [String] = []
    var version: TuyaVersion?
    var port: UInt16 = 6668
    var stream = false
    var it = arguments.makeIterator()
    while let a = it.next() {
        switch a {
        case "--version":
            guard let v = it.next(), let parsed = TuyaVersion(rawValue: v) else { fail("--version needs 3.3, 3.4 or 3.5") }
            version = parsed
        case "--port":
            guard let p = it.next(), let parsed = UInt16(p) else { fail("--port needs a number") }
            port = parsed
        case "--stream":
            stream = true
        default: positional.append(a)
        }
    }
    guard positional.count == 3 else { fail(usage) }
    let (ip, deviceID, key) = (positional[0], positional[1], positional[2])
    if stream {
        await runStream(ip: ip, port: port, deviceID: deviceID, key: key, version: version)
        return
    }
    print("Probing \(ip):\(port) (device \(deviceID))…")
    do {
        let result = try await VersionDetector.detect(host: ip, port: port, deviceID: deviceID, localKey: key, preferred: version)
        print("Protocol version: \(result.version.rawValue)")
        printDPs(result.dps)
    } catch {
        fail(for: error)
    }
}

let args = Array(CommandLine.arguments.dropFirst())
if args.first == "--discover" {
    await runDiscovery(seconds: args.dropFirst().first.flatMap(Int.init) ?? 15)
} else if args.isEmpty || args.contains("--help") || args.contains("-h") {
    print(usage)
} else {
    await runProbe(arguments: args)
}
