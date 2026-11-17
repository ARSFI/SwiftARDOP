//
//  ARDOPHostInterface.swift
//  ARDOP
//
//  ARDOP_Win's host command semantics (HostInterfaceNoIPWorks.vb
//  ProcessCommandFromHost, 1.0.2.9) without the TCP transport: command
//  lines in, reply and event lines out, data in both directions.  A host
//  written for ardopcf's or ARDOP_Win's TCP interface can be pointed at
//  this instead, with the same parsing.
//
//  Replies keep upstream's exact spellings, including .NET Boolean text
//  ("CWID NOW True"), "LISTEN NOW  TRUE" (two spaces) and the FAULT text
//  "<CMD> not recoginized".  Deviations (see PORTING.md):
//  - CAPTURE / PLAYBACK keep the parameter's case (CoreAudio UIDs are
//    case-sensitive); upstream upper-cases the whole line.
//  - CAPTUREDEVICES / PLAYBACKDEVICES list CoreAudio device names.
//  - RADIO* (rig control is SwiftRigControl's job), DISPLAY, SETUPMENU,
//    DEBUGLOG and CMDTRACE are not recognised.
//

import ARDOPAudio
import ARDOPCore
import ARDOPProtocol
import Foundation

public struct ARDOPHostData: Sendable, Equatable {
    public let tag: ARDOPDataTag
    public let bytes: [UInt8]
}

public actor ARDOPHostInterface {
    public nonisolated let modem: ARDOPModem
    /// Replies to commands and asynchronous events (NEWSTATE, BUFFER, PTT, …), in order.
    public nonisolated let lines: AsyncStream<String>
    /// Data the TNC passes to the host (ARQ, FEC, ERR, IDF).
    public nonisolated let data: AsyncStream<ARDOPHostData>
    private let lineContinuation: AsyncStream<String>.Continuation
    private let dataContinuation: AsyncStream<ARDOPHostData>.Continuation
    private var forwarding: Task<Void, Never>?

    private static let bandwidths = ["200MAX", "500MAX", "1000MAX", "2000MAX", "200FORCED", "500FORCED", "1000FORCED", "2000FORCED"]

    public init(modem: ARDOPModem = ARDOPModem()) {
        self.modem = modem
        (lines, lineContinuation) = AsyncStream.makeStream(bufferingPolicy: .unbounded)
        (data, dataContinuation) = AsyncStream.makeStream(bufferingPolicy: .unbounded)
    }

    /// Starts forwarding the modem's events.  Call once.
    public func start() async {
        guard forwarding == nil else { return }
        let events = modem.events
        let lineContinuation = lineContinuation, dataContinuation = dataContinuation
        forwarding = Task {
            for await event in events {
                switch event {
                case .host(let host): lineContinuation.yield(host.hostText)
                case .data(let tag, let bytes): dataContinuation.yield(ARDOPHostData(tag: tag, bytes: bytes))
                case .ptt(let on): lineContinuation.yield("PTT " + (on ? "TRUE" : "FALSE"))
                }
            }
        }
        if await modem.state == .offline { await modem.start() }
    }

    public func stop() async {
        await modem.stop()
        forwarding?.cancel()
        forwarding = nil
    }

    /// Data from the host for transmission (upstream's data port).
    public func send(data payload: [UInt8]) async {
        await modem.send(payload)
    }

    private func reply(_ text: String) { lineContinuation.yield(text) }

    /// .NET `Boolean.ToString`.
    private static func dotNet(_ value: Bool) -> String { value ? "True" : "False" }

    /// VB `20 * Math.Round(x / 20)` (banker's rounding).
    private static func roundTo20(_ value: Int) -> Int { 20 * Int((Double(value) / 20).rounded(.toNearestOrEven)) }

    /// Upstream `CheckGSSyntax`.
    static func isValidGridSquare(_ grid: String) -> Bool {
        let characters = Array(grid)
        guard [4, 6, 8].contains(characters.count) else { return false }
        for (index, character) in characters.enumerated() {
            let upper = Character(character.uppercased())
            switch index {
            case 0, 1: if !"ABCDEFGHIJKLMNOPQR".contains(upper) { return false }
            case 4, 5: if !"ABCDEFGHIJKLMNOPQRSTUVWX".contains(upper) { return false }
            default: if !character.isASCII || !character.isNumber { return false }
            }
        }
        return true
    }

    /// Upstream `ProcessCommandFromHost`.
    public func execute(_ line: String) async {
        let original = line.trimmingCharacters(in: .whitespacesAndNewlines)
        let commandLine = original.uppercased()
        var command = commandLine
        var parameters = ""
        var originalParameters = ""
        let hasParameters = commandLine.contains(" ")
        if let space = commandLine.firstIndex(of: " ") {
            parameters = commandLine[space...].trimmingCharacters(in: .whitespaces)
            command = String(commandLine[..<space])
            originalParameters = original[original.index(original.startIndex, offsetBy: commandLine.distance(from: commandLine.startIndex, to: space))...].trimmingCharacters(in: .whitespaces)
        }
        var fault = ""
        let settings = await modem.settings

        func boolSetting(_ name: String, current: Bool, apply: (Bool) async -> Void) async {
            if !hasParameters {
                reply("\(name) \(Self.dotNet(current))")
            } else if parameters == "TRUE" || parameters == "FALSE" {
                await apply(parameters == "TRUE")
                reply("\(name) NOW \(Self.dotNet(parameters == "TRUE"))")
            } else {
                fault = "Syntax Err:" + commandLine
            }
        }

        switch command {
        case "ABORT":
            await modem.abort()
            reply(command)
        case "ARQBW":
            if !hasParameters {
                reply("ARQBW \(settings.arqBandwidth.hostName)")
            } else if Self.bandwidths.contains(parameters), let bandwidth = ARDOPConnectBandwidth(parameters) {
                await modem.updateSettings { $0.arqBandwidth = bandwidth }
                reply("ARQBW NOW \(parameters)")
            } else {
                fault = "Syntax Err:" + commandLine
            }
        case "ARQCALL":
            let fields = parameters.split(separator: " ").map(String.init)
            if fields.count == 2, fields[0] == "CQ" || ARDOPCallsign.isValidSyntax(fields[0]), let repeats = Int(fields[1]) {
                if repeats > 1, repeats < 16 {
                    if settings.protocolMode != .arq {
                        fault = "Not from mode " + settings.protocolMode.rawValue
                    } else {
                        reply(commandLine)
                        await modem.connect(to: fields[0], repeats: repeats)
                    }
                } else {
                    fault = "Syntax Err:" + commandLine
                }
            } else {
                fault = "Syntax Err:" + commandLine
            }
        case "ARQTIMEOUT":
            if !hasParameters {
                reply("ARQTIMEOUT \(settings.arqTimeout)")
            } else if let value = Int(parameters), value > 29, value < 601 {
                await modem.updateSettings { $0.arqTimeout = value }
                reply("ARQTIMEOUT NOW \(value)")
            } else {
                fault = "Syntax Err:" + commandLine
            }
        case "AUTOBREAK":
            if !hasParameters {
                reply("AUTOBREAK \(Self.dotNet(settings.autoBreak))")
            } else if parameters == "TRUE" || parameters == "FALSE" {
                await modem.updateSettings { $0.autoBreak = parameters == "TRUE" }
                reply("AUTOBREAK NOW \(parameters)")
            } else {
                fault = "Syntax Err:" + commandLine
            }
        case "BREAK":
            await modem.requestBreak()
            reply(commandLine)
        case "BUFFER":
            if hasParameters { fault = "Syntax Err:" + commandLine } else { reply("BUFFER \(await modem.bufferedOutbound)") }
        case "BUSYBLOCK":
            await boolSetting("BUSYBLOCK", current: settings.busyBlock) { value in await modem.updateSettings { $0.busyBlock = value } }
        case "BUSYDET":
            if !parameters.isEmpty {
                if let value = Int(parameters), (0 ... 10).contains(value) {
                    await modem.setBusyThreshold(value)
                    reply("BUSYDET NOW \(value)")
                } else {
                    fault = "Syntax Err:" + commandLine
                }
            } else {
                reply("BUSYDET \(await modem.busyThreshold)")
            }
        case "CAPTURE", "PLAYBACK":
            if !originalParameters.isEmpty {
                if command == "CAPTURE" { await modem.setDevices(capture: originalParameters) } else { await modem.setDevices(playback: originalParameters) }
                reply("\(command) NOW \(originalParameters)")
            } else {
                reply("\(command) \(command == "CAPTURE" ? await modem.captureDevice : await modem.playbackDevice)")
            }
        case "CAPTUREDEVICES", "PLAYBACKDEVICES":
            if !parameters.isEmpty {
                fault = "Syntax Err:" + commandLine
            } else {
                let devices = ARDOPAudioDevices.all().filter { command == "CAPTUREDEVICES" ? $0.hasInput : $0.hasOutput }
                reply("\(command) " + devices.map { $0.name.uppercased() }.joined(separator: ","))
            }
        case "CLOSE":
            await modem.stop()
            reply(commandLine)
        case "CODEC":
            if !hasParameters {
                reply("CODEC \(await modem.isAudioRunning ? "TRUE" : "FALSE")")
            } else if parameters == "TRUE" {
                do {
                    try await modem.startAudio()
                    reply("CODEC NOW TRUE")
                } catch {
                    fault = "\(error)"
                }
            } else if parameters == "FALSE" {
                await modem.stop()
                reply("CODEC NOW FALSE")
            } else {
                fault = "Syntax Err:" + commandLine
            }
        case "CWID":
            await boolSetting("CWID", current: settings.cwIdentification) { value in await modem.updateSettings { $0.cwIdentification = value } }
        case "DATATOSEND":
            if !hasParameters {
                reply("DATATOSEND \(await modem.bufferedOutbound)")
            } else if parameters == "0" {
                await modem.purgeBuffer()
                reply("DATATOSEND NOW 0")
            } else {
                fault = "Syntax Err:" + commandLine
            }
        case "DISCONNECT":
            reply(await modem.disconnect() ? "DISCONNECT NOW TRUE" : "DISCONNECT IGNORED")
        case "DRIVELEVEL":
            if !hasParameters {
                reply("DRIVELEVEL \(await modem.driveLevel)")
            } else if let value = Int(parameters) {
                if (0 ... 100).contains(value) {
                    await modem.setDriveLevel(value)
                    reply("DRIVELEVEL NOW \(value)")
                } else {
                    fault = "Syntax Err:" + commandLine
                }
            }
            // Upstream silently ignores a non-numeric level.
        case "ENABLEPINGACK":
            await boolSetting("ENABLEPINGACK", current: settings.enablePingAcknowledgement) { value in await modem.updateSettings { $0.enablePingAcknowledgement = value } }
        case "FAULT":
            break
        case "FECID":
            await boolSetting("FECID", current: settings.fecIdentification) { value in await modem.updateSettings { $0.fecIdentification = value } }
        case "FECMODE":
            if !hasParameters {
                reply("FECMODE \(settings.fecMode)")
            } else if ARDOPFrameCatalog.allDataModeNames.contains(parameters) {
                await modem.updateSettings { $0.fecMode = parameters }
                reply("FECMODE NOW \(parameters)")
            } else {
                fault = "Syntax Err:" + commandLine
            }
        case "FECREPEATS":
            if !hasParameters {
                reply("FECREPEATS \(settings.fecRepeats)")
            } else if let value = Int(parameters) {
                if (0 ... 5).contains(value) {
                    await modem.updateSettings { $0.fecRepeats = value }
                    reply("FECREPEATS NOW \(value)")
                } else {
                    fault = "Syntax Err:" + commandLine
                }
            }
        case "FECSEND":
            if !hasParameters {
                fault = "Syntax Err:" + commandLine
            } else if parameters == "TRUE" {
                await modem.startFEC()
                reply("FECSEND NOW TRUE")
            } else if parameters == "FALSE" {
                await modem.abort()
                reply("FECSEND NOW FALSE")
            } else {
                fault = "Syntax Err:" + commandLine
            }
        case "GRIDSQUARE":
            if !hasParameters {
                reply("GRIDSQUARE \(settings.gridSquare ?? "")")
            } else if Self.isValidGridSquare(parameters) {
                await modem.updateSettings { $0.gridSquare = parameters }
                reply("GRIDSQUARE NOW \(parameters)")
            } else {
                fault = "Syntax Err:" + commandLine
            }
        case "INITIALIZE":
            reply(command)
        case "LEADER":
            if !hasParameters {
                reply("LEADER \(settings.leaderLengthMs)")
            } else if let value = Int(parameters), (120 ... 2_500).contains(value) {
                let rounded = Self.roundTo20(value)
                await modem.updateSettings { $0.leaderLengthMs = rounded }
                reply("LEADER NOW \(rounded)")
            } else {
                fault = "Syntax Err:" + commandLine
            }
        case "LISTEN", "MONITOR":
            if !hasParameters {
                reply("\(command) \(Self.dotNet(command == "LISTEN" ? await modem.isListening : await modem.isMonitoring))")
            } else if parameters == "TRUE" || parameters == "FALSE" {
                let value = parameters == "TRUE"
                if command == "LISTEN" { await modem.setListen(value) } else { await modem.setMonitor(value) }
                reply(value ? "\(command) NOW  TRUE" : "\(command) NOW FALSE")
            } else {
                fault = "Syntax Err:" + commandLine
            }
        case "MYAUX":
            if !parameters.isEmpty {
                var auxiliary: [String] = []
                for call in parameters.split(separator: ",").prefix(10).map({ $0.trimmingCharacters(in: .whitespaces) }) {
                    guard ARDOPCallsign.isValidSyntax(call) else {
                        fault = "Syntax Err:\(commandLine) \(call)"
                        break
                    }
                    auxiliary.append(call)
                }
                if fault.isEmpty {
                    await modem.updateSettings { $0.auxiliaryCallsigns = auxiliary }
                    reply("MYAUX NOW \(parameters)")
                }
            } else {
                reply("MYAUX " + settings.auxiliaryCallsigns.joined(separator: ","))
            }
        case "MYCALL":
            if !hasParameters {
                reply("MYCALL \(settings.callsign)")
            } else if ARDOPCallsign.isValidSyntax(parameters) {
                await modem.updateSettings { $0.callsign = parameters }
                reply("MYCALL NOW \(parameters)")
            } else {
                fault = "Syntax Err:\(commandLine) \(parameters)"
            }
        case "PING":
            let fields = parameters.split(separator: " ").map(String.init)
            if fields.count == 2, ARDOPCallsign.isValidSyntax(fields[0]), let repeats = Int(fields[1]) {
                if (1 ... 15).contains(repeats) {
                    let state = await modem.state
                    if state != .disc {
                        fault = "No PING from state " + state.rawValue
                    } else {
                        reply(commandLine)
                        await modem.ping(fields[0], repeats: repeats)
                    }
                } else {
                    fault = "Syntax Err:" + commandLine
                }
            } else {
                fault = "Syntax Err:" + commandLine
            }
        case "PROTOCOLMODE":
            if !hasParameters {
                reply("PROTOCOLMODE \(settings.protocolMode.rawValue)")
            } else if let mode = ARDOPProtocolMode(rawValue: parameters) {
                await modem.setProtocolMode(mode)
                reply("PROTOCOLMODE NOW \(mode.rawValue)")
            } else {
                fault = "Syntax Err:" + commandLine
            }
        case "PURGEBUFFER":
            await modem.purgeBuffer()
            reply(command)
        case "RESTOREBUFFER":
            await modem.restoreBuffer()
            reply(command)
        case "SENDID":
            let state = await modem.state
            if state == .disc {
                reply(command)
                await modem.sendIdentification()
            } else {
                fault = "Not From State " + state.rawValue
            }
        case "SLOWCPU":
            await boolSetting("SLOWCPU", current: settings.slowCPU) { value in await modem.updateSettings { $0.slowCPU = value } }
        case "SQUELCH":
            if !parameters.isEmpty {
                if let value = Int(parameters), (1 ... 10).contains(value) {
                    await modem.updateSettings { $0.squelch = value }
                    reply("SQUELCH NOW \(value)")
                } else {
                    fault = "Syntax Err:" + commandLine
                }
            } else {
                reply("SQUELCH \(settings.squelch)")
            }
        case "STATE":
            if hasParameters { fault = "Syntax Err:" + commandLine } else { reply("STATE \(await modem.state.rawValue)") }
        case "TRAILER":
            if !hasParameters {
                reply("TRAILER \(settings.trailerLengthMs)")
            } else if let value = Int(parameters), (0 ... 200).contains(value) {
                let rounded = Self.roundTo20(value)
                await modem.updateSettings { $0.trailerLengthMs = rounded }
                reply("TRAILER NOW \(rounded)")
            } else {
                fault = "Syntax Err:" + commandLine
            }
        case "TUNERANGE":
            if !hasParameters {
                reply("TUNERANGE \(settings.tuningRange)")
            } else if ["0", "50", "100", "150", "200"].contains(parameters), let value = Int(parameters) {
                await modem.updateSettings { $0.tuningRange = value }
                reply("TUNERANGE NOW \(value)")
            } else {
                fault = "Syntax Err:" + commandLine
            }
        case "TWOTONETEST":
            let state = await modem.state
            if state == .disc {
                reply(command)
                await modem.twoToneTest()
            } else {
                fault = "Not from state " + state.rawValue
            }
        case "VERSION":
            reply("VERSION SwiftARDOP_\(ARDOP.version)")
        default:
            fault = command + " not recoginized"
        }
        if !fault.isEmpty { reply("FAULT " + fault) }
    }
}

extension ARDOPConnectBandwidth {
    /// The ARQBW spelling, e.g. 500MAX or 2000FORCED.
    public var hostName: String { "\(hertz)\(mode == .maximum ? "MAX" : "FORCED")" }
}
