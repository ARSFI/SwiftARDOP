//
//  ARDOPMonitorApp.swift
//  ardop-monitor
//
//  Developer harness: one SwiftARDOP station on chosen sound devices, with
//  ARDOP_Win's monitor window (ARDOPMonitorUI) and a few host controls.
//  Everything goes through ARDOPHostInterface command lines, as a host
//  would send them.  Use it over BlackHole against ardopcf, or with a
//  radio keyed by VOX (no rig control here).
//
//      swift run ardop-monitor
//

import AppKit
import ARDOP
import ARDOPAudio
import ARDOPMonitorUI
import SwiftUI

@main
struct ARDOPMonitorApp: App {
    init() {
        // A bare SwiftPM executable starts as a background process.
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate()
    }

    var body: some Scene {
        WindowGroup("SwiftARDOP Monitor") {
            StationView()
                .frame(minWidth: 640, minHeight: 560)
        }
    }
}

@MainActor
@Observable
final class Station {
    let host = ARDOPHostInterface()
    let monitor = ARDOPMonitorModel()
    var log: [String] = []
    var running = false
    private var tasks: [Task<Void, Never>] = []

    func start() {
        guard tasks.isEmpty else { return }
        let host = host, monitor = monitor
        tasks.append(Task { await host.start() })
        tasks.append(Task { [weak self] in
            for await line in host.lines { self?.append("< " + line) }
        })
        tasks.append(Task { [weak self] in
            for await item in host.data { self?.append("< data \(item.tag) \(item.bytes.count) bytes") }
        })
        tasks.append(Task { await monitor.run(host.modem) })
    }

    func send(_ command: String) {
        append("> " + command)
        let host = host
        Task { await host.execute(command) }
    }

    private func append(_ line: String) {
        log.append(line)
        if log.count > 500 { log.removeFirst(log.count - 500) }
    }
}

struct StationView: View {
    @State private var station = Station()
    @State private var callsign = "K1ABC"
    @State private var grid = ""
    @State private var target = ""
    @State private var bandwidth = "500MAX"
    @State private var capture = ""
    @State private var playback = ""
    @State private var driveLevel = 80.0
    private let devices = ARDOPAudioDevices.all()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ARDOPMonitorView(model: station.monitor)
                .background(.background.secondary, in: RoundedRectangle(cornerRadius: 8))

            Form {
                HStack {
                    TextField("Callsign", text: $callsign).frame(width: 110)
                    TextField("Grid", text: $grid).frame(width: 80)
                    Picker("ARQBW", selection: $bandwidth) {
                        ForEach(["200MAX", "500MAX", "1000MAX", "2000MAX", "200FORCED", "500FORCED", "1000FORCED", "2000FORCED"], id: \.self) { Text($0) }
                    }
                    .frame(width: 180)
                }
                HStack {
                    Picker("Capture", selection: $capture) {
                        Text("Choose…").tag("")
                        ForEach(devices.filter(\.hasInput)) { Text($0.name).tag($0.uid) }
                    }
                    Picker("Playback", selection: $playback) {
                        Text("Choose…").tag("")
                        ForEach(devices.filter(\.hasOutput)) { Text($0.name).tag($0.uid) }
                    }
                }
                HStack {
                    Slider(value: $driveLevel, in: 0 ... 100, step: 1) { Text("Drive \(Int(driveLevel))") }
                        .onChange(of: driveLevel) { station.send("DRIVELEVEL \(Int(driveLevel))") }
                    Button(station.running ? "Stop" : "Start") { toggle() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(capture.isEmpty || playback.isEmpty || callsign.isEmpty)
                }
                HStack {
                    TextField("Call", text: $target).frame(width: 110)
                    Button("ARQCALL") { station.send("ARQCALL \(target) 5") }.disabled(!station.running || target.isEmpty)
                    Button("PING") { station.send("PING \(target) 3") }.disabled(!station.running || target.isEmpty)
                    Button("Disconnect") { station.send("DISCONNECT") }.disabled(!station.running)
                    Button("Abort") { station.send("ABORT") }.disabled(!station.running)
                    Button("Send ID") { station.send("SENDID") }.disabled(!station.running)
                    Button("Two-tone") { station.send("TWOTONETEST") }.disabled(!station.running)
                }
            }

            ScrollViewReader { proxy in
                List(Array(station.log.enumerated()), id: \.offset) { item in
                    Text(item.element).font(.system(.caption, design: .monospaced)).id(item.offset)
                }
                .onChange(of: station.log.count) { proxy.scrollTo(station.log.count - 1, anchor: .bottom) }
            }
        }
        .padding()
        .onAppear {
            station.start()
            capture = devices.first { $0.hasInput && $0.name.localizedCaseInsensitiveContains("BlackHole") }?.uid ?? ""
            playback = devices.first { $0.hasOutput && $0.name.localizedCaseInsensitiveContains("BlackHole") }?.uid ?? ""
        }
    }

    private func toggle() {
        if station.running {
            station.send("CODEC FALSE")
            station.running = false
            return
        }
        station.send("INITIALIZE")
        station.send("MYCALL \(callsign)")
        if !grid.isEmpty { station.send("GRIDSQUARE \(grid)") }
        station.send("ARQBW \(bandwidth)")
        station.send("DRIVELEVEL \(Int(driveLevel))")
        station.send("CAPTURE \(capture)")
        station.send("PLAYBACK \(playback)")
        station.send("CODEC TRUE")
        station.send("LISTEN TRUE")
        station.running = true
    }
}
