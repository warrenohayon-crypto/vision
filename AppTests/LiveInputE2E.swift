//
//  LiveInputE2E.swift
//  VisionStage live DMX input, end to end on this Mac (card L2-01). Built like the viewport
//  render check (every app source but the `@main` app file) by `scripts/live-input-e2e.sh`,
//  which also builds the `dmx-send` test sender and passes its path in DMX_SEND.
//
//  The demo rig's MegaPointes get a channel count (8: the default moving-head layout Pan, Tilt,
//  Dimmer, R, G, B, Shutter, Zoom), except the last, which becomes a GDTF fixture (16-bit pan/tilt,
//  read through the editor's GDTF files as after an MVR import); all are auto-patched from 1.1. The 3D view (`ViewportObjects`,
//  whose `SpaceRig` registers its renderer with the document's `FixtureOutputHub`, fed by `LiveInputController`) is rendered
//  offscreen before any DMX, after a sACN look (pan 90°, tilt 45°, full red) sent by `dmx-send`
//  to 127.0.0.1, and after the same look at 20 % sent to the sACN multicast group on lo0 at a higher priority. The
//  checks compare fixture states, the beams the renderer draws and the pixels. Then `dmx-send
//  --stamp` sweeps a channel at 44 Hz and the latency from the sender's `sendto` to the beams
//  updated is measured.
//

import AppKit
import Metal
import RealityKit
import UniformTypeIdentifiers
import VisionStageCore
import VisionStageDMX
import VisionStageInterchange
import VisionStageRender

@main
struct LiveInputE2E {
    static var failures = 0

    static func check(_ condition: Bool, _ name: String) {
        print(condition ? "ok    \(name)" : "FAIL  \(name)")
        if !condition { failures += 1 }
    }

    static let width = 1280, height = 800

    static func main() async throws {
        let args = CommandLine.arguments
        guard args.count >= 2, let sender = ProcessInfo.processInfo.environment["DMX_SEND"] else {
            print("usage: DMX_SEND=<dmx-send> LiveInputE2E <output dir>"); exit(2)
        }
        let outDir = URL(filePath: args[1])
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        // The demo rig. The last MegaPointe becomes a GDTF fixture (`moverXML`: 16-bit pan/tilt,
        // 9 channels), as an MVR import leaves it; the others keep their library product and get a
        // channel count of 8 (the default moving-head layout). All are patched from 1.1.
        var document = try SampleDocuments.festivalDemo(createdAt: Date())
        let megas = document.nodes.values
            .filter { $0.kind.fixture?.catalogProductID == "robe-megapointe" }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            .map(\.id)
        check(megas.count >= 4, "demo rig has MegaPointes (\(megas.count))")
        let gdtfName = "Test@Live_Mover@1.0.gdtf"
        let type = GDTFFixtureType(name: "Live Mover", manufacturer: "Test", fileName: gdtfName,
                                   modes: [.init(name: "Standard", footprint: 9)])
        _ = document.fixtureTypes.insertNew(type)
        let gdtfFixture = megas.last!
        try document.updateNode(gdtfFixture) { node in
            guard case .fixture(var f) = node.kind else { return }
            f.gdtf = GDTFReference(fixtureTypeID: type.id)
            f.modeName = "Standard"
            node.kind = .fixture(f)
        }
        var archive = ZipWriter()
        try archive.add("description.xml", Data(moverXML.utf8))
        let editor = StageEditor(document: document, gdtfFiles: [gdtfName: try archive.finish()])
        check(editor.setChannelCount("robe-megapointe", 8), "channel count set for the MegaPointe")
        check(editor.autoPatch(megas, options: AutoPatchOptions()), "MegaPointes auto-patched")
        let addresses = megas.compactMap { editor.document.node($0)?.kind.fixture?.patch?.primary }
        check(addresses.count == megas.count && addresses.allSatisfy { $0.universe == 1 },
              "patched in universe 1 (\(addresses.map { "\($0.universe).\($0.address)" }.joined(separator: " ")))")

        // The 3D view, as the Mac window builds it.
        let objects = ViewportObjects()
        objects.attach(editor)
        await objects.rig.renderer.waitForPendingWork()
        objects.frameAll(aspect: Float(width) / Float(height))
        let renderer = objects.rig.renderer

        let controller = LiveInputController.for(editor)
        controller.settings = LiveInputSettings(sACN: true, artNet: false, multicast: true, interfaceName: nil)
        controller.start()
        check(controller.isRunning && controller.problems.isEmpty,
              "receiver started (problems: \(controller.problems.map { "\($0)" }))")
        check(controller.map.bindings.count == megas.count,
              "fixture map drives the \(megas.count) MegaPointes (\(controller.map.bindings.count) bound, \(controller.map.skipped.count) skipped)")
        let sources = Dictionary(uniqueKeysWithValues: controller.map.bindings.map { ($0.nodeID, $0.source) })
        check(sources[gdtfFixture] == .gdtf(fileName: gdtfName) && sources[megas[0]] == .defaultProfile(channels: 8),
              "one MegaPointe follows its GDTF mode, the others the default profile")

        let first = megas[0]
        let designBeams = renderer.drawnBeams(of: first)
        check(!designBeams.isEmpty, "design beam drawn before any DMX (\(designBeams.count))")
        let before = try await render(objects, to: outDir.appending(path: "live-0-design.png"))

        // 1. Unicast to 127.0.0.1: pan 90°, tilt 45°, full, red, open, mid zoom. 16-bit pan/tilt
        // 170/170 = 43690 = exactly 90° and 45° (coarse alone would give 88.6° and 44.3°).
        func look(dimmer: Int) -> String {
            zip(megas, addresses).map { id, a in
                let v = id == gdtfFixture
                    ? [170, 170, 170, 170, dimmer, 30, 255, 0, 128]     // Pan, Tilt (16-bit), Dimmer, Shutter open, R, wheel open, Zoom
                    : [170, 170, dimmer, 255, 0, 0, 0, 128]             // Pan, Tilt, Dimmer, R, G, B, Shutter, Zoom
                return v.enumerated().map { "\(a.address + $0.offset)=\($0.element)" }.joined(separator: ",")
            }.joined(separator: ",")
        }
        try run(sender, ["--universe", "1", "--set", look(dimmer: 255), "--seconds", "1.5", "--no-terminate", "--name", "E2E unicast"])
        let moved = await waitUntil { controller.states[first]?.intensity ?? 0 > 0.99 }
        let s1 = controller.states[first]
        check(moved, "unicast sACN reached the fixture states")
        if let s1 {
            print(String(format: "      state: intensity %.2f pan %.1f° tilt %.1f° colour %@ zoom %.1f°",
                         s1.intensity, s1.pan ?? .nan, s1.tilt ?? .nan, s1.color.map { "\($0)" } ?? "-", s1.beamAngle ?? .nan))
            check(abs((s1.pan ?? 0) - 90) < 2 && abs((s1.tilt ?? 0) - 45) < 2, "pan ≈ 90°, tilt ≈ 45°")
            check(s1.color.map { $0.x > 0.95 && $0.y < 0.05 && $0.z < 0.05 } == true, "colour is red")
        }
        if let g = controller.states[gdtfFixture] {
            print(String(format: "      GDTF fixture: intensity %.2f pan %.3f° tilt %.3f° zoom %.1f°", g.intensity, g.pan ?? .nan,
                         g.tilt ?? .nan, g.beamAngle ?? .nan))
            check(abs((g.pan ?? 0) - 90) < 0.05 && abs((g.tilt ?? 0) - 45) < 0.05 && g.intensity > 0.99,
                  "GDTF fixture: 16-bit pan/tilt land on 90° / 45° (fine bytes used), full")
            check(g.shutter == .open, "GDTF fixture shutter open")
        } else {
            check(false, "GDTF fixture has a live state")
        }
        let listed = await waitUntil {
            controller.universes.contains { $0.universe == 1 && $0.isLive && $0.sources.contains { $0.name == "E2E unicast" } }
        }
        check(listed, "the panel lists universe 1 with the source \"E2E unicast\" (\(controller.universes.first.map { String(format: "%.0f packets/s", $0.packetRate) } ?? "none"))")
        let movedBeams = renderer.drawnBeams(of: first)
        if let d0 = designBeams.first, let d1 = movedBeams.first {
            let angle = acos(max(-1, min(1, simd_dot(d0.direction, d1.direction)))) * 180 / .pi
            check(angle > 30, String(format: "beam direction turned %.0f° from the design", angle))
            check(d1.color.red > 0.9 && d1.color.green < 0.1, "beam drawn red")
        } else {
            check(false, "beam drawn after the move")
        }
        let afterMove = try await render(objects, to: outDir.appending(path: "live-1-moved-red.png"))
        let changed = diff(before, afterMove)
        check(changed > 0.002, String(format: "the picture changed where the beams moved (%.2f%% of pixels)", changed * 100))
        let red1 = redness(afterMove), red0 = redness(before)
        check(Double(red1) > Double(red0) * 1.5 + 1000, "red beams visible (red score \(red0) → \(red1))")

        // 2. Multicast on lo0: the same look at 20 %.
        controller.settings.interfaceName = NetworkInterface.list().first { $0.isLoopback }?.name
        try await Task.sleep(for: .milliseconds(200))
        check(controller.joinedUniverses.contains(1), "joined the sACN multicast group of universe 1 (\(controller.joinedUniverses.sorted()))")
        // Priority 120: the unicast source (100) is still live for its 2.5 s timeout, and at equal
        // priority the merge would keep the higher level (HTP).
        try run(sender, ["--mode", "multicast", "--universe", "1", "--set", look(dimmer: 51), "--seconds", "1.5",
                         "--priority", "120", "--no-terminate", "--name", "E2E multicast"])
        let dimmed = await waitUntil { abs((controller.states[first]?.intensity ?? 1) - 0.2) < 0.01 }
        let live = controller.store.status().first { $0.universe == 1 }?.sources.map { "\($0.name) p\($0.priority)" } ?? []
        print("      universe 1 sources: \(live.joined(separator: ", "))")
        check(abs((controller.states[gdtfFixture]?.intensity ?? 1) - 0.2) < 0.01, "GDTF fixture dimmed to 20 % too")
        check(dimmed, String(format: "multicast sACN dimmed the fixture to 20%% (%.3f)", controller.states[first]?.intensity ?? -1))
        if let d1 = movedBeams.first, let d2 = renderer.drawnBeams(of: first).first {
            check(d2.opacity < d1.opacity * 0.3, String(format: "beam opacity %.3f → %.3f", d1.opacity, d2.opacity))
        }
        let afterDim = try await render(objects, to: outDir.appending(path: "live-2-dimmed.png"))
        let red2 = redness(afterDim)
        check(red2 < red1, "dimmed beams are fainter (red score \(red1) → \(red2))")

        // 3. Latency: sendto (dmx-send --stamp, slots 505...512) → beams updated, 44 Hz for 3 s.
        controller.settings.interfaceName = nil
        try await Task.sleep(for: .milliseconds(200))
        let process = try start(sender, ["--universe", "1", "--sweep", "\(addresses[0].address)", "--stamp", "--seconds", "3", "--priority", "200",
                                         "--name", "E2E latency"])
        var samples: [Double] = []
        var lastApplied = controller.appliedFrames
        let deadline = UniverseStore.now() + 4_000_000_000
        while process.isRunning, UniverseStore.now() < deadline {
            try await Task.sleep(for: .microseconds(500))
            guard controller.appliedFrames != lastApplied else { continue }
            lastApplied = controller.appliedFrames
            let now = UniverseStore.now()
            let levels = controller.store.snapshot(now: now).levels[1] ?? []
            guard levels.count >= 512 else { continue }
            let stamp = levels[504..<512].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
            guard stamp > 0, stamp < now else { continue }
            samples.append(Double(now - stamp) / 1e6)
        }
        process.waitUntilExit()
        samples.sort()
        check(samples.count > 50, "latency samples (\(samples.count))")
        if !samples.isEmpty {
            func pct(_ p: Double) -> Double { samples[min(samples.count - 1, Int(Double(samples.count) * p))] }
            print(String(format: "      latency sendto → beams applied: median %.2f ms, p95 %.2f ms, max %.2f ms (n=%d; includes ≤0.5 ms polling)",
                         pct(0.5), pct(0.95), samples.last!, samples.count))
            print(String(format: "      controller's receive → applied mean: %.2f ms", controller.meanLatency ?? .nan))
            check(pct(0.95) < 25, "95 % of packets on screen within 25 ms (about one or two frames at 60 Hz)")
        }

        // Stopping restores the design.
        controller.stop()
        check(renderer.liveNodeCount == 0 && renderer.drawnBeams(of: first) == designBeams, "stopping restores the designed beams")
        print(failures == 0 ? "all checks passed" : "\(failures) check(s) failed")
        exit(failures == 0 ? 0 : 1)
    }

    // MARK: Helpers

    /// A moving head with 16-bit pan/tilt, a dimmer, a shutter with strobe, red, a colour wheel and
    /// a zoom (the GDTFDMXLayoutTests fixture, Standard mode only).
    static let moverXML = """
    <?xml version="1.0" encoding="UTF-8"?>
    <GDTF DataVersion="1.2">
      <FixtureType Name="Live Mover" ShortName="LM" LongName="Live Mover" Manufacturer="Test" Description="" FixtureTypeID="B0000000-0000-4000-8000-0000000000AB">
        <Wheels>
          <Wheel Name="Color1">
            <Slot Name="Open" Color="0.3127,0.3290,100"/>
            <Slot Name="Red" Color="0.64,0.33,21.3"/>
          </Wheel>
        </Wheels>
        <Geometries>
          <Geometry Name="Base"><Axis Name="Yoke"><Axis Name="Head"><Beam Name="Beam" BeamAngle="20"/></Axis></Axis></Geometry>
        </Geometries>
        <DMXModes>
          <DMXMode Name="Standard" Geometry="Base">
            <DMXChannels>
              <DMXChannel DMXBreak="1" Offset="1,2" Geometry="Yoke">
                <LogicalChannel Attribute="Pan"><ChannelFunction Name="Pan" Attribute="Pan" DMXFrom="0/1" PhysicalFrom="-270" PhysicalTo="270"/></LogicalChannel>
              </DMXChannel>
              <DMXChannel DMXBreak="1" Offset="3,4" Geometry="Head">
                <LogicalChannel Attribute="Tilt"><ChannelFunction Name="Tilt" Attribute="Tilt" DMXFrom="0/1" PhysicalFrom="-135" PhysicalTo="135"/></LogicalChannel>
              </DMXChannel>
              <DMXChannel DMXBreak="1" Offset="5" Geometry="Beam">
                <LogicalChannel Attribute="Dimmer"><ChannelFunction Name="Dimmer" Attribute="Dimmer" DMXFrom="0/1" PhysicalFrom="0" PhysicalTo="1"/></LogicalChannel>
              </DMXChannel>
              <DMXChannel DMXBreak="1" Offset="6" Geometry="Beam">
                <LogicalChannel Attribute="Shutter1">
                  <ChannelFunction Name="Closed" Attribute="Shutter1" DMXFrom="0/1"/>
                  <ChannelFunction Name="Open" Attribute="Shutter1" DMXFrom="20/1"/>
                  <ChannelFunction Name="Strobe" Attribute="Shutter1Strobe" DMXFrom="64/1" PhysicalFrom="1" PhysicalTo="20"/>
                </LogicalChannel>
              </DMXChannel>
              <DMXChannel DMXBreak="1" Offset="7" Geometry="Beam">
                <LogicalChannel Attribute="ColorAdd_R"><ChannelFunction Attribute="ColorAdd_R" DMXFrom="0/1"/></LogicalChannel>
              </DMXChannel>
              <DMXChannel DMXBreak="1" Offset="8" Geometry="Beam">
                <LogicalChannel Attribute="Color1">
                  <ChannelFunction Name="Wheel" Attribute="Color1" DMXFrom="0/1" Wheel="Color1">
                    <ChannelSet Name="Open" DMXFrom="0/1" WheelSlotIndex="1"/>
                    <ChannelSet Name="Red" DMXFrom="10/1" WheelSlotIndex="2"/>
                  </ChannelFunction>
                </LogicalChannel>
              </DMXChannel>
              <DMXChannel DMXBreak="1" Offset="9" Geometry="Beam">
                <LogicalChannel Attribute="Zoom"><ChannelFunction Attribute="Zoom" DMXFrom="0/1" PhysicalFrom="5" PhysicalTo="45"/></LogicalChannel>
              </DMXChannel>
            </DMXChannels>
          </DMXMode>
        </DMXModes>
      </FixtureType>
    </GDTF>
    """

    static func waitUntil(seconds: Double = 3, _ condition: () -> Bool) async -> Bool {
        let end = UniverseStore.now() + UInt64(seconds * 1e9)
        while UniverseStore.now() < end {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return condition()
    }

    @discardableResult
    static func start(_ tool: String, _ arguments: [String]) throws -> Process {
        let p = Process()
        p.executableURL = URL(filePath: tool)
        p.arguments = arguments
        p.standardOutput = FileHandle.nullDevice
        try p.run()
        return p
    }

    /// Starts the sender and waits a moment for its first packets (it keeps sending meanwhile).
    static func run(_ tool: String, _ arguments: [String]) throws {
        try start(tool, arguments)
    }

    struct Image { var pixels: [UInt8] }

    static func render(_ objects: ViewportObjects, to url: URL) async throws -> Image {
        let rr = try RealityRenderer()
        rr.entities.append(objects.scene)
        rr.activeCamera = objects.scene.findEntity(named: "camera")
        rr.cameraSettings.colorBackground = .color(CGColor(gray: 0.09, alpha: 1))
        let device = MTLCreateSystemDefaultDevice()!
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead, .shaderWrite]
        descriptor.storageMode = .shared
        let texture = device.makeTexture(descriptor: descriptor)!
        let output = try RealityRenderer.CameraOutput(.singleProjection(colorTexture: texture))
        for _ in 0..<6 {
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                do { try rr.updateAndRender(deltaTime: 1 / 60, cameraOutput: output, onComplete: { _ in done.resume() }) }
                catch { print("render error: \(error)"); done.resume() }
            }
        }
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        texture.getBytes(&pixels, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        rr.entities.removeAll()
        try writePNG(bgra: pixels, to: url)
        print("wrote \(url.path())")
        return Image(pixels: pixels)
    }

    /// Share of pixels whose colour changed noticeably.
    static func diff(_ a: Image, _ b: Image) -> Double {
        var n = 0
        for i in stride(from: 0, to: a.pixels.count, by: 4) {
            let d = abs(Int(a.pixels[i]) - Int(b.pixels[i])) + abs(Int(a.pixels[i + 1]) - Int(b.pixels[i + 1]))
                + abs(Int(a.pixels[i + 2]) - Int(b.pixels[i + 2]))
            if d > 24 { n += 1 }
        }
        return Double(n) / Double(width * height)
    }

    /// How much red-dominant light there is (sum of red excess over green and blue).
    static func redness(_ img: Image) -> Int {
        var total = 0
        for i in stride(from: 0, to: img.pixels.count, by: 4) {
            let b = Int(img.pixels[i]), g = Int(img.pixels[i + 1]), r = Int(img.pixels[i + 2])
            let excess = r - max(g, b)
            if excess > 8 { total += excess }
        }
        return total
    }

    static func writePNG(bgra: [UInt8], to url: URL) throws {
        var data = bgra
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        guard let ctx = CGContext(data: &data, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                  space: space, bitmapInfo: info.rawValue),
              let image = ctx.makeImage(),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dest, image, nil)
        CGImageDestinationFinalize(dest)
    }
}
