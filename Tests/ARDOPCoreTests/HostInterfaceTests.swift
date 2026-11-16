//
//  HostInterfaceTests.swift
//  ARDOPCoreTests
//
//  ARDOP_Win host command semantics (no audio), CW identification and the
//  two-tone test.
//

import Foundation
import Testing
@testable import ARDOP
@testable import ARDOPCore
import ARDOPProtocol

@Suite("Host interface")
struct HostInterfaceTests {

    /// Runs commands and returns every line produced, up to an end marker.
    private func run(_ commands: [String]) async -> [String] {
        let host = ARDOPHostInterface()
        await host.start()
        var iterator = host.lines.makeAsyncIterator()
        for command in commands { await host.execute(command) }
        await host.execute("ENDMARKER")
        var lines: [String] = []
        while let line = await iterator.next() {
            if line == "FAULT ENDMARKER not recoginized" { break }
            lines.append(line)
        }
        return lines
    }

    @Test("Settings commands reply exactly as ARDOP_Win does")
    func settingsReplies() async {
        let lines = await run([
            "INITIALIZE", "mycall k1abc", "MYCALL", "MYCALL K1", "GRIDSQUARE fn42ab", "GRIDSQUARE ZZ99",
            "ARQBW 2000MAX", "ARQBW 300MAX", "ARQTIMEOUT 90", "ARQTIMEOUT 10", "CWID FALSE", "CWID",
            "AUTOBREAK TRUE", "LISTEN TRUE", "LISTEN FALSE", "LEADER 250", "TRAILER 30", "TUNERANGE 150",
            "SQUELCH 4", "BUSYDET 7", "BUSYBLOCK TRUE", "DRIVELEVEL 80", "DRIVELEVEL XX", "PROTOCOLMODE ARQ",
            "MYAUX K1ABC-1,W1AW", "MYAUX", "STATE", "BUFFER", "VERSION", "FOO",
        ])
        let expected = [
            "INITIALIZE", "MYCALL NOW K1ABC", "MYCALL K1ABC", "FAULT Syntax Err:MYCALL K1 K1",
            "GRIDSQUARE NOW FN42AB", "FAULT Syntax Err:GRIDSQUARE ZZ99",
            "ARQBW NOW 2000MAX", "FAULT Syntax Err:ARQBW 300MAX", "ARQTIMEOUT NOW 90", "FAULT Syntax Err:ARQTIMEOUT 10",
            "CWID NOW False", "CWID False", "AUTOBREAK NOW TRUE", "LISTEN NOW  TRUE", "LISTEN NOW FALSE",
            "LEADER NOW 240", "TRAILER NOW 40", "TUNERANGE NOW 150", "SQUELCH NOW 4", "BUSYDET NOW 7",
            "BUSYBLOCK NOW True", "DRIVELEVEL NOW 80", "PROTOCOLMODE NOW ARQ",
            "MYAUX NOW K1ABC-1,W1AW", "MYAUX K1ABC-1,W1AW", "STATE DISC", "BUFFER 0",
            "VERSION SwiftARDOP_\(ARDOP.version)", "FAULT FOO not recoginized",
        ]
        // NEWSTATE lines come from the engine (start, LISTEN, PROTOCOLMODE); compare the command replies.
        #expect(lines.filter { !$0.hasPrefix("NEWSTATE") } == expected, "\(lines)")
    }

    @Test("Commands that need a state or a valid argument fault with upstream's text")
    func stateFaults() async {
        let lines = await run(["PROTOCOLMODE FEC", "ARQCALL W1XYZ 5", "ARQCALL W1XYZ 1", "PING W1XYZ 0", "DISCONNECT", "FECSEND", "TUNERANGE 75", "LEADER 100"])
        #expect(lines.filter { !$0.hasPrefix("NEWSTATE") } == [
            "PROTOCOLMODE NOW FEC", "FAULT Not from mode FEC", "FAULT Syntax Err:ARQCALL W1XYZ 1",
            "FAULT Syntax Err:PING W1XYZ 0", "DISCONNECT IGNORED", "FAULT Syntax Err:FECSEND",
            "FAULT Syntax Err:TUNERANGE 75", "FAULT Syntax Err:LEADER 100",
        ], "\(lines)")
    }

    @Test("ARQCALL echoes the command and the engine moves to ISS")
    func arqCall() async {
        let host = ARDOPHostInterface()
        await host.start()
        var iterator = host.lines.makeAsyncIterator()
        await host.execute("MYCALL K1ABC")
        await host.execute("ARQCALL w1xyz 3")
        // Replies are synchronous; NEWSTATE arrives on the event stream, so wait for it.
        var lines: [String] = []
        while let line = await iterator.next() {
            lines.append(line)
            if line == "NEWSTATE ISS" { break }
        }
        #expect(lines.contains("ARQCALL W1XYZ 3"), "\(lines)")
        #expect(lines.contains("NEWSTATE DISC"), "start-up state precedes ISS: \(lines)")
        #expect(await host.modem.state == .iss)
    }

    @Test("Grid squares follow upstream's syntax check")
    func gridSquares() {
        for grid in ["FN42", "fn42ab", "FN42AB12", "RR99XX99"] { #expect(ARDOPHostInterface.isValidGridSquare(grid), Comment(rawValue: grid)) }
        for grid in ["FN4", "SN42", "FN4A", "FN42AY", "FN42AB1"] { #expect(!ARDOPHostInterface.isValidGridSquare(grid), Comment(rawValue: grid)) }
    }

    @Test("CW identification is FSK Morse at about 12 WPM")
    func cwIdentification() {
        let dot = ARDOPCWIdentifier.dotSamples
        // "E" = one dot: 6 leading spaces, dot, 3 spaces after the letter, 3 at the end.
        let e = ARDOPCWIdentifier.waveform("E")
        #expect(e.count == (6 + 1 + 3 + 3) * dot)
        let markPower = ARDOPGoertzel.power(e, pointer: 6 * dot, count: dot, bin: 1_609.375 * Double(dot) / 12_000)
        let spacePower = ARDOPGoertzel.power(e, pointer: 6 * dot, count: dot, bin: 1_390.625 * Double(dot) / 12_000)
        #expect(markPower > 100 * spacePower, "the dot is the mark tone")
        // "T" = dash (three dot periods); SSIDs are dropped; spaces are six dot periods.
        #expect(ARDOPCWIdentifier.waveform("T").count == (6 + 3 + 3 + 3) * dot)
        #expect(ARDOPCWIdentifier.waveform("K1ABC-7") == ARDOPCWIdentifier.waveform("K1ABC"))
        #expect(ARDOPCWIdentifier.waveform("E E").count == (6 + 1 + 3 + 6 + 3 + 1 + 3 + 3) * dot)
    }

    @Test("SENDID sends an ID frame, a gap and CW; the two-tone test is 5 s of unfiltered leader")
    func sendIDAndTwoTone() throws {
        var settings = ARDOPEngineSettings()
        settings.callsign = "K1ABC"
        var engine = ARDOPARQEngine(settings: settings)
        _ = engine.start(now: 0)
        let sent = engine.sendIdentification(now: 1)
        #expect(sent.contains(.data(.identification, Array(" K1ABC:[NO-GS] ".utf8))))
        let frame = try #require(engine.tick(now: 1).compactMap { if case .transmit(let f) = $0 { return f } else { return nil } }.first)
        #expect(frame.frameType == 0x30)
        #expect(frame.cwIdentification == "DE K1ABC")
        let waveform = try ARDOPTransmitter.waveform(for: frame)
        let idOnly = try ARDOPTransmitter.prepare(encodedFrame: frame.encoded, leaderSymbols: frame.leaderSymbols).samples
        #expect(waveform.count == idOnly.count + 4_801 + ARDOPCWIdentifier.waveform("DE K1ABC").count)

        _ = engine.playbackFinished(now: 10)
        _ = engine.twoToneTest(now: 11)
        let tone = try #require(engine.tick(now: 11).compactMap { if case .transmit(let f) = $0 { return f } else { return nil } }.first)
        #expect(tone.isTwoToneTest)
        #expect(try ARDOPTransmitter.waveform(for: tone).count == 250 * 240)
    }

    @Test("SENDID and TWOTONETEST are refused outside DISC")
    func sendIDState() async {
        let lines = await run(["MYCALL K1ABC", "ARQCALL W1XYZ 3", "SENDID", "TWOTONETEST"])
        #expect(lines.contains("FAULT Not From State ISS"), "\(lines)")
        #expect(lines.contains("FAULT Not from state ISS"), "\(lines)")
    }
}
