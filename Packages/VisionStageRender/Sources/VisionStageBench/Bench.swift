// VisionStageBench: the F-10 performance benchmark. Run from Packages/VisionStageRender:
//
//   swift run -c release VisionStageBench                       # all profiles × 500/2,000/10,000
//   swift run -c release VisionStageBench --profiles mixed --sizes 2000 --runs 9 --json out.json
//
// Uses only the public renderer API (load, apply, root, statistics), so the same harness measures
// every version of the renderer. Timings are medians of N runs after one discarded warm-up run.

import CoreGraphics
import Darwin
import Foundation
import Metal
import RealityKit
import simd
import VisionStageCore
import VisionStageRender

struct Options {
    var profiles: [StressDocuments.Profile] = StressDocuments.Profile.allCases
    var sizes = StressDocuments.standardSizes
    var runs = 7
    var frames = 60
    var renderFrames = true
    var memory = true
    var json: String?
    var probe = false
    var memoryChild: (StressDocuments.Profile, Int)?

    init(_ args: [String]) {
        var i = 1
        func value() -> String { i += 1; return i < args.count ? args[i] : "" }
        while i < args.count {
            switch args[i] {
            case "--profiles": profiles = value().split(separator: ",").compactMap { StressDocuments.Profile(rawValue: String($0)) }
            case "--sizes": sizes = value().split(separator: ",").compactMap { Int($0) }
            case "--runs": runs = max(1, Int(value()) ?? runs)
            case "--frames": frames = max(1, Int(value()) ?? frames)
            case "--no-frames": renderFrames = false
            case "--no-memory": memory = false
            case "--json": json = value()
            case "--probe": probe = true
            case "--memory-child":
                let p = StressDocuments.Profile(rawValue: value())!
                memoryChild = (p, Int(value())!)
            default: print("unknown option \(args[i])"); exit(2)
            }
            i += 1
        }
    }
}

/// One row of results. Times in milliseconds; nil where the scenario does not apply.
struct Row: Codable {
    var profile: String
    var objects: Int
    var buildMs: Double
    var entities: Int
    var modelEntities: Int
    var uniqueMeshes: Int
    var meshParts: Int
    var materialSlots: Int
    var beams: Int
    var footprintMB: Double?
    var renderMB: Double?
    var moveFixtureMs: Double?
    var storeMoveMs: Double?
    var dragSpanTotalMs: Double?
    var dragSpanSampleMs: Double?
    var dragSpanMaxMs: Double?
    var dragFocusTotalMs: Double?
    var dragDeckTotalMs: Double?
    var storeDragTotalMs: Double?
    var classEditMs: Double?
    var materialAddMs: Double?
    var frameMs: Double?
    var frameP90Ms: Double?
}

// MARK: - Timing

@inline(__always) func now() -> UInt64 { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }
func ms(_ start: UInt64, _ end: UInt64) -> Double { Double(end - start) / 1e6 }

func median(_ xs: [Double]) -> Double {
    let s = xs.sorted()
    guard !s.isEmpty else { return .nan }
    return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
}

func percentile(_ xs: [Double], _ p: Double) -> Double {
    let s = xs.sorted()
    guard !s.isEmpty else { return .nan }
    return s[min(s.count - 1, Int((Double(s.count - 1) * p).rounded()))]
}

/// Runs `body` runs + 1 times and returns the median of all but the first (warm-up) result.
@MainActor func measure(_ runs: Int, _ body: () throws -> Double) rethrows -> Double {
    _ = try body()
    var xs: [Double] = []
    for _ in 0..<runs { xs.append(try body()) }
    return median(xs)
}

func footprintMB() -> Double {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
    let kr = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
    }
    return kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : .nan
}

// MARK: - Scene statistics

struct SceneStats { var entities = 0, models = 0, meshes = 0, parts = 0, materials = 0 }

@MainActor func sceneStats(_ root: Entity) -> SceneStats {
    var s = SceneStats()
    var meshes = Set<ObjectIdentifier>()
    func visit(_ e: Entity) {
        s.entities += 1
        if let m = e.components[ModelComponent.self] {
            s.models += 1
            meshes.insert(ObjectIdentifier(m.mesh))
            s.parts += m.mesh.contents.models.reduce(0) { $0 + $1.parts.count }
            s.materials += m.materials.count
        }
        for c in e.children { visit(c) }
    }
    visit(root)
    s.meshes = meshes.count
    return s
}

// MARK: - Scenarios

@MainActor
struct Scenarios {
    let doc: StageDocument
    let runs: Int

    var fixture: NodeID? { doc.fixtures().first?.node.id }
    /// The truss span with the most children (fixtures and hoists).
    var span: NodeID? {
        doc.nodeIDs { n in if case .parametric(let p) = n.kind { p.typeID == .truss } else { false } }
            .max { (doc.node($0)?.childIDs.count ?? 0) < (doc.node($1)?.childIDs.count ?? 0) }
    }
    var focus: NodeID? { doc.nodeIDs(ofKind: .focusPoint).first }
    var deck: NodeID? { doc.nodeIDs { n in if case .parametric(let p) = n.kind { p.typeID == .deck } else { false } }.first }

    func build() -> (ms: Double, renderer: DocumentRenderer) {
        var last: DocumentRenderer?
        let t = measure(runs) {
            let r = DocumentRenderer()
            let a = now(); r.load(doc); let b = now()
            last = r
            return ms(a, b)
        }
        return (t, last!)
    }

    /// Renderer time for one transform change of `id` (store time excluded).
    func move(_ id: NodeID?) throws -> Double? {
        guard let id else { return nil }
        let store = DocumentStore(document: doc)
        let r = DocumentRenderer()
        r.load(doc)
        let base = doc.node(id)!.transform
        var k = 0
        return try measure(max(runs, 15)) {
            k += 1
            var t = base
            t.translation += SIMD3(Double(k % 7) * 0.1, 0, 0)
            let change = try store.apply(SetTransformsCommand.setTransform(t, of: id))
            let a = now(); r.apply(change, to: store.document); let b = now()
            return ms(a, b)
        }
    }

    func storeMove(_ id: NodeID?) throws -> Double? {
        guard let id else { return nil }
        let store = DocumentStore(document: doc)
        let base = doc.node(id)!.transform
        var k = 0
        return try measure(max(runs, 15)) {
            k += 1
            var t = base
            t.translation += SIMD3(Double(k % 7) * 0.1, 0, 0)
            let a = now(); _ = try store.apply(SetTransformsCommand.setTransform(t, of: id)); let b = now()
            return ms(a, b)
        }
    }

    struct Drag { var total: Double; var sample: Double; var max: Double }

    /// A 120-sample drag of `id` (one coalesced interaction): renderer time per sample and in total.
    func drag(_ id: NodeID?, samples: Int = 120, withRenderer: Bool = true) throws -> Drag? {
        guard let id else { return nil }
        var totals: [Double] = [], perSample: [Double] = [], maxes: [Double] = []
        for run in 0...max(1, runs / 2) {
            let store = DocumentStore(document: doc)
            let r = DocumentRenderer()
            if withRenderer { r.load(doc) }
            let base = doc.node(id)!.transform
            var xs: [Double] = []
            for s in 0..<samples {
                var t = base
                t.translation += SIMD3(Double(s) * 0.02, Double(s) * 0.01, 0)
                let a0 = now()
                let change = try store.apply(SetTransformsCommand.setTransform(t, of: id), coalescingKey: "drag")
                let a = now()
                if withRenderer { r.apply(change, to: store.document) }
                let b = now()
                xs.append(withRenderer ? ms(a, b) : ms(a0, a))
            }
            store.endCoalescing()
            if run == 0 { continue }   // warm-up
            totals.append(xs.reduce(0, +)); perSample.append(median(xs)); maxes.append(xs.max()!)
        }
        return Drag(total: median(totals), sample: median(perSample), max: median(maxes))
    }

    /// A table change that touches few nodes: recolour the hoist class (or the first used class).
    func classEdit() throws -> Double {
        let store = DocumentStore(document: doc)
        let r = DocumentRenderer()
        r.load(doc)
        let cls = doc.stageClass(named: "Hoist") ?? doc.classes.first { $0.id != StageClass.noneID }!
        var k = 0
        return try measure(runs) {
            k += 1
            let cmd = try SetDocumentTablesCommand.editClass(cls.id, in: store.document) {
                $0.color = StageColor(red: Double(k % 5) / 5, green: 0.2, blue: 0.2)
            }
            let change = try store.apply(cmd)
            let a = now(); r.apply(change, to: store.document); let b = now()
            return ms(a, b)
        }
    }

    /// A table change that touches no node: add an unused material.
    func materialAdd() throws -> Double {
        let store = DocumentStore(document: doc)
        let r = DocumentRenderer()
        r.load(doc)
        var k = 0
        return try measure(runs) {
            k += 1
            var materials = store.document.materials
            materials.upsert(StageMaterial(name: "Unused \(k)", baseColor: StageColor(red: 1, green: 0, blue: 0)))
            let change = try store.apply(SetDocumentTablesCommand(DocumentTablesEdit(materials: materials), actionName: "Add Material"))
            let a = now(); r.apply(change, to: store.document); let b = now()
            return ms(a, b)
        }
    }
}

// MARK: - Offscreen frames

@MainActor
func frameTimes(_ root: Entity, frames: Int) async throws -> [Double]? {
    guard let device = MTLCreateSystemDefaultDevice() else { return nil }
    let (w, h) = (1920, 1080)
    let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
    td.usage = [.renderTarget, .shaderRead]
    td.storageMode = .private
    guard let texture = device.makeTexture(descriptor: td) else { return nil }
    let rr = try RealityRenderer()
    rr.cameraSettings.colorBackground = .color(CGColor(red: 0.04, green: 0.05, blue: 0.08, alpha: 1))
    let camera = Entity()
    camera.components.set(PerspectiveCameraComponent(near: 0.05, far: 300, fieldOfViewInDegrees: 60))
    // Fixed camera: front of house, 3 m up, looking at the rig. Model (x, y, z) shows at (x, z, −y).
    camera.look(at: [0, 5, -4], from: [6, 6, 26], relativeTo: nil)
    let key = Entity()
    key.components.set(DirectionalLightComponent(color: .white, intensity: 4000))
    key.look(at: .zero, from: [6, 12, 10], relativeTo: nil)
    rr.entities.append(contentsOf: [camera, key, root])
    rr.activeCamera = camera
    let output = try RealityRenderer.CameraOutput(.singleProjection(colorTexture: texture))
    func frame() async -> Double {
        let a = now()
        await withCheckedContinuation { (k: CheckedContinuation<Void, Never>) in
            do { try rr.updateAndRender(deltaTime: 1 / 90, cameraOutput: output, onComplete: { _ in k.resume() }) } catch { k.resume() }
        }
        return ms(a, now())
    }
    for _ in 0..<10 { _ = await frame() }    // upload meshes and materials
    var xs: [Double] = []
    for _ in 0..<frames { xs.append(await frame()) }
    rr.entities.removeAll()
    return xs
}

// MARK: - Main

@main
@MainActor
enum Bench {
    static func main() async throws {
        let opts = Options(CommandLine.arguments)
        if let (profile, size) = opts.memoryChild {
            // Child process: footprint after one build, relative to the document alone.
            let doc = try StressDocuments.make(profile, objects: size)
            // Load RealityKit and the renderer's code first, so the delta is this document's cost only.
            let warm = DocumentRenderer()
            warm.load(try SampleDocuments.demoRig())
            withExtendedLifetime(warm) {}
            let before = footprintMB()
            let r = DocumentRenderer()
            r.load(doc)
            let after = footprintMB()
            print(String(format: "%.1f %.1f", after, after - before))
            withExtendedLifetime(r) {}
            return
        }
        if opts.probe { try await Probes.run(opts); return }

        print("VisionStageBench — \(machine()), runs \(opts.runs), frames \(opts.frames)")
        var rows: [Row] = []
        for size in opts.sizes {
            for profile in opts.profiles {
                let doc = try StressDocuments.make(profile, objects: size)
                let sc = Scenarios(doc: doc, runs: size >= 10_000 ? max(3, opts.runs / 2) : opts.runs)
                let (buildMs, renderer) = sc.build()
                let stats = sceneStats(renderer.root)
                var row = Row(profile: profile.rawValue, objects: size, buildMs: buildMs, entities: stats.entities,
                              modelEntities: stats.models, uniqueMeshes: stats.meshes, meshParts: stats.parts,
                              materialSlots: stats.materials, beams: renderer.beamCount)
                if opts.memory, let (total, delta) = memoryChild(profile, size) { row.footprintMB = total; row.renderMB = delta }
                row.moveFixtureMs = try sc.move(sc.fixture)
                row.storeMoveMs = try sc.storeMove(sc.fixture)
                if let d = try sc.drag(sc.span) { row.dragSpanTotalMs = d.total; row.dragSpanSampleMs = d.sample; row.dragSpanMaxMs = d.max }
                row.dragFocusTotalMs = try sc.drag(sc.focus)?.total
                row.dragDeckTotalMs = try sc.drag(sc.deck)?.total
                row.storeDragTotalMs = try sc.drag(sc.span ?? sc.deck, withRenderer: false)?.total
                row.classEditMs = try sc.classEdit()
                row.materialAddMs = try sc.materialAdd()
                if opts.renderFrames {
                    await renderer.prepareBeamMaterials()
                    if let xs = try await frameTimes(renderer.root, frames: opts.frames) {
                        row.frameMs = median(xs); row.frameP90Ms = percentile(xs, 0.9)
                    }
                }
                rows.append(row)
                printRow(row, header: rows.count == 1)
            }
        }
        if let path = opts.json {
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            try enc.encode(rows).write(to: URL(fileURLWithPath: path))
            print("wrote \(path)")
        }
    }

    static func memoryChild(_ profile: StressDocuments.Profile, _ size: Int) -> (Double, Double)? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        p.arguments = ["--memory-child", profile.rawValue, String(size)]
        let pipe = Pipe()
        p.standardOutput = pipe
        do { try p.run() } catch { return nil }
        p.waitUntilExit()
        let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let parts = out.split(whereSeparator: \.isWhitespace).compactMap { Double($0) }
        return parts.count == 2 ? (parts[0], parts[1]) : nil
    }

    static func machine() -> String {
        var size = 0
        sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0)
        var buf = [CChar](repeating: 0, count: size)
        sysctlbyname("machdep.cpu.brand_string", &buf, &size, nil, 0)
        let mem = ProcessInfo.processInfo.physicalMemory / 1_073_741_824
        return "\(String(decoding: buf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)), \(mem) GB, macOS \(ProcessInfo.processInfo.operatingSystemVersionString)"
    }

    static func f(_ x: Double?, _ digits: Int = 2) -> String { x.map { String(format: "%.\(digits)f", $0) } ?? "–" }

    static func printRow(_ r: Row, header: Bool) {
        if header {
            print("| profile | objects | build ms | entities | models | meshes | parts | beams | MB (render) | move ms | store move ms | span drag total / sample / max ms | focus drag ms | deck drag ms | store drag ms | class edit ms | material add ms | frame ms (p90) |")
            print("|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|")
        }
        print("| \(r.profile) | \(r.objects) | \(f(r.buildMs, 1)) | \(r.entities) | \(r.modelEntities) | \(r.uniqueMeshes) | \(r.meshParts) | \(r.beams) | \(f(r.footprintMB, 0)) (\(f(r.renderMB, 0))) | \(f(r.moveFixtureMs, 3)) | \(f(r.storeMoveMs, 3)) | \(f(r.dragSpanTotalMs, 1)) / \(f(r.dragSpanSampleMs, 3)) / \(f(r.dragSpanMaxMs, 2)) | \(f(r.dragFocusTotalMs, 1)) | \(f(r.dragDeckTotalMs, 1)) | \(f(r.storeDragTotalMs, 1)) | \(f(r.classEditMs, 3)) | \(f(r.materialAddMs, 3)) | \(f(r.frameMs)) (\(f(r.frameP90Ms))) |")
        fflush(stdout)
    }
}

enum Probes {
    @MainActor static func run(_ opts: Options) async throws {
        print("no probes yet")
    }
}
