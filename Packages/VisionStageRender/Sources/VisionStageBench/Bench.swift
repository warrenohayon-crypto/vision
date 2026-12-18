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
    var frameSessions = 3
    var renderFrames = true
    var memory = true
    var json: String?
    var probe = false
    /// Render with ``RenderOptions/instancing`` (F-10 option; the baseline had no such option).
    var instancing = false
    /// Render without beams (`RenderOptions.beams = .off`), to separate their frame cost.
    var beams = true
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
            case "--frame-sessions": frameSessions = max(1, Int(value()) ?? frameSessions)
            case "--no-memory": memory = false
            case "--json": json = value()
            case "--probe": probe = true
            case "--instancing": instancing = true
            case "--no-beams": beams = false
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
    /// Store time of the span drag while a renderer holds the previous document (copy-on-write cost).
    var storeDragAttachedTotalMs: Double?
    var classEditMs: Double?
    var materialAddMs: Double?
    var frameMs: Double?
    var frameP90Ms: Double?
    /// Main-thread `load` after `await prepare(_:)` built the document meshes off the main actor
    /// (F-10 API; nil in the baseline), and the wall time of that prepare.
    var preparedBuildMs: Double?
    var prepareMs: Double?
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
            let r = DocumentRenderer(options: Bench.renderOptions)
            let a = now(); r.load(doc); let b = now()
            last = r
            return ms(a, b)
        }
        return (t, last!)
    }

    #if !BASELINE
    /// `await prepare(doc)` (off the main actor), then the main-thread `load`.
    func preparedBuild() async -> (prepare: Double, load: Double) {
        var prepares: [Double] = [], loads: [Double] = []
        for run in 0...runs {
            let r = DocumentRenderer(options: Bench.renderOptions)
            let a = now(); await r.prepare(doc); let b = now()
            r.load(doc); let c = now()
            if run > 0 { prepares.append(ms(a, b)); loads.append(ms(b, c)) }
        }
        return (median(prepares), median(loads))
    }
    #endif

    /// Renderer time for one transform change of `id` (store time excluded).
    func move(_ id: NodeID?) throws -> Double? {
        guard let id else { return nil }
        let store = DocumentStore(document: doc)
        let r = DocumentRenderer(options: Bench.renderOptions)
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

    struct Drag { var total: Double; var sample: Double; var max: Double; var storeTotal: Double }

    /// A 120-sample drag of `id` (one coalesced interaction): renderer time per sample and in total.
    func drag(_ id: NodeID?, samples: Int = 120, withRenderer: Bool = true) throws -> Drag? {
        guard let id else { return nil }
        var totals: [Double] = [], perSample: [Double] = [], maxes: [Double] = [], storeTotals: [Double] = []
        for run in 0...max(1, runs / 2) {
            let store = DocumentStore(document: doc)
            let r = DocumentRenderer(options: Bench.renderOptions)
            if withRenderer { r.load(doc) }
            let base = doc.node(id)!.transform
            var xs: [Double] = [], storeXs: [Double] = []
            for s in 0..<samples {
                var t = base
                t.translation += SIMD3(Double(s) * 0.02, Double(s) * 0.01, 0)
                let a0 = now()
                let change = try store.apply(SetTransformsCommand.setTransform(t, of: id), coalescingKey: "drag")
                let a = now()
                if withRenderer { r.apply(change, to: store.document) }
                let b = now()
                xs.append(withRenderer ? ms(a, b) : ms(a0, a))
                storeXs.append(ms(a0, a))
            }
            store.endCoalescing()
            if run == 0 { continue }   // warm-up
            totals.append(xs.reduce(0, +)); perSample.append(median(xs)); maxes.append(xs.max()!)
            storeTotals.append(storeXs.reduce(0, +))
        }
        return Drag(total: median(totals), sample: median(perSample), max: median(maxes), storeTotal: median(storeTotals))
    }

    /// A table change that touches few nodes: recolour the hoist class (or the first used class).
    func classEdit() throws -> Double {
        let store = DocumentStore(document: doc)
        let r = DocumentRenderer(options: Bench.renderOptions)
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
        let r = DocumentRenderer(options: Bench.renderOptions)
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
    static var renderOptions = RenderOptions()
    static var instancingFlag = false
    static func main() async throws {
        let opts = Options(CommandLine.arguments)
        instancingFlag = opts.instancing
        #if BASELINE
        renderOptions = RenderOptions(beams: opts.beams ? .simple : .off)
        #else
        renderOptions = RenderOptions(beams: opts.beams ? .simple : .off, instancing: opts.instancing)
        #endif
        if let (profile, size) = opts.memoryChild {
            // Child process: footprint after one build, relative to the document alone.
            let doc = try StressDocuments.make(profile, objects: size)
            // Load RealityKit and the renderer's code first, so the delta is this document's cost only.
            let warm = DocumentRenderer(options: Bench.renderOptions)
            warm.load(try SampleDocuments.demoRig())
            withExtendedLifetime(warm) {}
            let before = footprintMB()
            let r = DocumentRenderer(options: Bench.renderOptions)
            r.load(doc)
            let after = footprintMB()
            print(String(format: "%.1f %.1f", after, after - before))
            withExtendedLifetime(r) {}
            return
        }
        if opts.probe { try await Probes.run(opts); return }

        #if BASELINE
        let flavour = ", BASELINE renderer"
        #else
        let flavour = opts.instancing ? ", instancing on" : ""
        #endif
        print("VisionStageBench — \(machine()), runs \(opts.runs), frames \(opts.frames) × \(opts.frameSessions) sessions\(flavour)\(opts.beams ? "" : ", beams off")")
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
                #if !BASELINE
                if !doc.meshes.isEmpty {
                    let p = await sc.preparedBuild()
                    row.prepareMs = p.prepare; row.preparedBuildMs = p.load
                }
                #endif
                if opts.memory, let (total, delta) = memoryChild(profile, size) { row.footprintMB = total; row.renderMB = delta }
                row.moveFixtureMs = try sc.move(sc.fixture)
                row.storeMoveMs = try sc.storeMove(sc.fixture)
                if let d = try sc.drag(sc.span) {
                    row.dragSpanTotalMs = d.total; row.dragSpanSampleMs = d.sample; row.dragSpanMaxMs = d.max
                    row.storeDragAttachedTotalMs = d.storeTotal
                }
                row.dragFocusTotalMs = try sc.drag(sc.focus)?.total
                row.dragDeckTotalMs = try sc.drag(sc.deck)?.total
                row.storeDragTotalMs = try sc.drag(sc.span ?? sc.deck, withRenderer: false)?.total
                row.classEditMs = try sc.classEdit()
                row.materialAddMs = try sc.materialAdd()
                if opts.renderFrames {
                    // Median over `frameSessions` fresh RealityRenderer sessions of each session's median.
                    await renderer.prepareBeamMaterials()
                    var medians: [Double] = [], p90s: [Double] = []
                    for _ in 0..<opts.frameSessions {
                        if let xs = try await frameTimes(renderer.root, frames: opts.frames) {
                            medians.append(median(xs)); p90s.append(percentile(xs, 0.9))
                        }
                    }
                    if !medians.isEmpty { row.frameMs = median(medians); row.frameP90Ms = median(p90s) }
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
        p.arguments = ["--memory-child", profile.rawValue, String(size)] + (instancingFlag ? ["--instancing"] : [])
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
            print("| profile | objects | build ms | entities | models | meshes | parts | beams | MB (render) | move ms | store move ms | span drag total / sample / max ms | focus drag ms | deck drag ms | store drag ms (with renderer) | class edit ms | material add ms | frame ms (p90) | build after prepare ms (prepare) |")
            print("|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|")
        }
        print("| \(r.profile) | \(r.objects) | \(f(r.buildMs, 1)) | \(r.entities) | \(r.modelEntities) | \(r.uniqueMeshes) | \(r.meshParts) | \(r.beams) | \(f(r.footprintMB, 0)) (\(f(r.renderMB, 0))) | \(f(r.moveFixtureMs, 3)) | \(f(r.storeMoveMs, 3)) | \(f(r.dragSpanTotalMs, 1)) / \(f(r.dragSpanSampleMs, 3)) / \(f(r.dragSpanMaxMs, 2)) | \(f(r.dragFocusTotalMs, 1)) | \(f(r.dragDeckTotalMs, 1)) | \(f(r.storeDragTotalMs, 1)) (\(f(r.storeDragAttachedTotalMs, 1))) | \(f(r.classEditMs, 3)) | \(f(r.materialAddMs, 3)) | \(f(r.frameMs)) (\(f(r.frameP90Ms))) | \(f(r.preparedBuildMs, 1)) (\(f(r.prepareMs, 1))) |")
        fflush(stdout)
    }
}

/// Experiments that decide whether instancing repeated parts and a level of detail for distant
/// fixtures are worth building (`--probe`). Each renders the same document three or four ways at
/// the benchmark's fixed camera and reports the median frame time.
enum Probes {
    @MainActor static func run(_ opts: Options) async throws {
        print("VisionStageBench probes — \(Bench.machine()), frames \(opts.frames)")
        print("| profile | objects | variant | draw entities | triangles | frame ms (p90) | pixels differing from current |")
        print("|---|---:|---|---:|---:|---:|---:|")
        for size in opts.sizes {
            for profile in opts.profiles {
                let doc = try StressDocuments.make(profile, objects: size)
                let renderer = DocumentRenderer(options: Bench.renderOptions)
                renderer.load(doc)
                await renderer.prepareBeamMaterials()
                let reference = try await capture(renderer.root)
                func report(_ name: String, _ root: Entity, compare: Bool = false) async throws {
                    let (entities, tris) = drawStats(root)
                    guard let xs = try await frameTimes(root, frames: opts.frames) else { return }
                    var diff = "–"
                    if compare, let a = reference, let b = try await capture(root) { diff = String(format: "%.3f %%", differing(a, b) * 100) }
                    print("| \(profile) | \(size) | \(name) | \(entities) | \(tris) | \(Bench.f(median(xs))) (\(Bench.f(percentile(xs, 0.9)))) | \(diff) |")
                    fflush(stdout)
                }
                let distances = doc.fixtures().compactMap { renderer.modelTransform(of: $0.node.id) }
                    .map { simd_distance($0.columns.3.xyz3, cameraModel) }.sorted()
                let medianDistance = distances.isEmpty ? 0 : distances[distances.count / 2]
                try await report("entities (current)", renderer.root)
                try await report("entities, no collision/input/hover", stripped(renderer.root))
                try await report("flattened entities (no hierarchy)", flattened(renderer))
                try await report("instanced by mesh + materials", instanced(renderer.root, reference: renderer.root), compare: true)
                try await report("fixtures as boxes (LOD bound)", lod(renderer, doc, distance: 0))
                try await report(String(format: "fixtures > %.0f m (median) as boxes", medianDistance), lod(renderer, doc, distance: medianDistance))
                let boxes = lod(renderer, doc, distance: 0)
                try await report("instanced + fixtures as boxes", instanced(boxes, reference: boxes))
                try await report("empty scene", Entity())
            }
        }
    }

    static let cameraModel = SIMD3<Float>(6, -26, 6)   // the frame camera (6, 6, 26) in model space

    static func differing(_ a: [UInt8], _ b: [UInt8]) -> Double {
        var n = 0
        for i in stride(from: 0, to: min(a.count, b.count), by: 4)
        where abs(Int(a[i]) - Int(b[i])) + abs(Int(a[i + 1]) - Int(b[i + 1])) + abs(Int(a[i + 2]) - Int(b[i + 2])) > 24 { n += 1 }
        return Double(n) / Double(a.count / 4)
    }

    /// One frame of `root` at the benchmark camera, as BGRA bytes.
    @MainActor static func capture(_ root: Entity) async throws -> [UInt8]? {
        guard let device = MTLCreateSystemDefaultDevice() else { return nil }
        let (w, h) = (960, 540)
        let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
        td.usage = [.renderTarget, .shaderRead]
        td.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: td) else { return nil }
        let rr = try RealityRenderer()
        rr.cameraSettings.colorBackground = .color(CGColor(red: 0.04, green: 0.05, blue: 0.08, alpha: 1))
        let camera = Entity()
        camera.components.set(PerspectiveCameraComponent(near: 0.05, far: 300, fieldOfViewInDegrees: 60))
        camera.look(at: [0, 5, -4], from: [6, 6, 26], relativeTo: nil)
        let key = Entity()
        key.components.set(DirectionalLightComponent(color: .white, intensity: 4000))
        key.look(at: .zero, from: [6, 12, 10], relativeTo: nil)
        rr.entities.append(contentsOf: [camera, key, root])
        rr.activeCamera = camera
        let output = try RealityRenderer.CameraOutput(.singleProjection(colorTexture: texture))
        for _ in 0..<4 {
            await withCheckedContinuation { (k: CheckedContinuation<Void, Never>) in
                do { try rr.updateAndRender(deltaTime: 1 / 90, cameraOutput: output, onComplete: { _ in k.resume() }) } catch { k.resume() }
            }
        }
        rr.entities.removeAll()
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        texture.getBytes(&bytes, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        return bytes
    }

    /// Model entities and triangles under `root` (enabled ones; instances counted once per instance).
    @MainActor static func drawStats(_ root: Entity) -> (Int, Int) {
        var entities = 0, tris = 0
        func visit(_ e: Entity) {
            guard e.isEnabled else { return }
            if let m = e.components[ModelComponent.self] {
                entities += 1
                let t = m.mesh.contents.models.reduce(0) { $0 + $1.parts.reduce(0) { $0 + ($1.triangleIndices?.count ?? 0) / 3 } }
                let n = e.components[MeshInstancesComponent.self]?[partIndex: 0]?.data.instanceCount ?? 1
                tris += t * n
            }
            for c in e.children { visit(c) }
        }
        visit(root)
        return (entities, tris)
    }

    /// The scene without collision, input-target and hover components (is the cost in those systems?).
    @MainActor static func stripped(_ source: Entity) -> Entity {
        let root = source.clone(recursive: true)
        func visit(_ e: Entity) {
            e.components.remove(CollisionComponent.self)
            e.components.remove(InputTargetComponent.self)
            e.components.remove(HoverEffectComponent.self)
            for c in e.children { visit(c) }
        }
        visit(root)
        return root
    }

    /// One entity per visible model, directly under the root (is the cost in the hierarchy depth?).
    @MainActor static func flattened(_ renderer: DocumentRenderer) -> Entity {
        let out = Entity()
        out.orientation = renderer.root.orientation
        func visit(_ e: Entity) {
            guard e.isEnabled else { return }
            if let m = e.components[ModelComponent.self] {
                let c = Entity()
                c.components.set(m)
                if let i = e.components[MeshInstancesComponent.self] { c.components.set(i) }
                c.transform = Transform(matrix: e.transformMatrix(relativeTo: renderer.root))
                out.addChild(c)
            }
            for c in e.children { visit(c) }
        }
        visit(renderer.root)
        return out
    }

    /// The same scene with every visible model entity that shares a mesh and material list collapsed
    /// into one entity with a `MeshInstancesComponent` (one instance buffer per mesh part, with bounds).
    @MainActor static func instanced(_ source: Entity, reference: Entity) -> Entity {
        let out = Entity()
        out.orientation = reference.orientation
        var groups: [String: (model: ModelComponent, transforms: [simd_float4x4])] = [:]
        var order: [String] = []
        func visit(_ e: Entity) {
            guard e.isEnabled else { return }
            if let m = e.components[ModelComponent.self] {
                if e.components[MeshInstancesComponent.self] != nil {
                    let clone = e.clone(recursive: false)
                    clone.transform = Transform(matrix: e.transformMatrix(relativeTo: reference))
                    out.addChild(clone)
                } else {
                    let key = "\(ObjectIdentifier(m.mesh).hashValue)|" + m.materials.map { "\($0)" }.joined(separator: "|")
                    if groups[key] == nil { groups[key] = (m, []); order.append(key) }
                    groups[key]!.transforms.append(e.transformMatrix(relativeTo: reference))
                }
            }
            for c in e.children { visit(c) }
        }
        visit(source)
        for key in order {
            let (model, transforms) = groups[key]!
            let e = Entity()
            e.components.set(model)
            if transforms.count > 1 {
                let b = model.mesh.bounds
                var lo = SIMD3<Float>(repeating: .greatestFiniteMagnitude), hi = -lo
                for m in transforms {
                    for i in 0..<8 {
                        let corner = SIMD3<Float>(i & 1 == 0 ? b.min.x : b.max.x, i & 2 == 0 ? b.min.y : b.max.y, i & 4 == 0 ? b.min.z : b.max.z)
                        let p = (m * SIMD4(corner, 1)).xyz3
                        lo = simd_min(lo, p); hi = simd_max(hi, p)
                    }
                }
                var c = MeshInstancesComponent()
                let parts = max(1, model.mesh.contents.models.reduce(0) { $0 + $1.parts.count })
                for p in 0..<parts {
                    guard let data = try? LowLevelInstanceData(instanceCount: transforms.count) else { continue }
                    data.replaceMutableTransforms { buf in for (i, m) in transforms.enumerated() { buf[i] = m } }
                    c[partIndex: p] = .init(data: data, bounds: BoundingBox(min: lo, max: hi))
                }
                e.components.set(c)
            } else {
                e.transform = Transform(matrix: transforms[0])
            }
            out.addChild(e)
        }
        return out
    }

    /// The scene with fixture bodies replaced by one grey box each (farther than `distance` metres
    /// from the camera; 0 = all), an upper bound for what a fixture LOD can save.
    @MainActor static func lod(_ renderer: DocumentRenderer, _ doc: StageDocument, distance: Float) -> Entity {
        let root = renderer.root.clone(recursive: true)
        let box = MeshResource.generateBox(size: [0.4, 0.4, 0.6])
        let grey = SimpleMaterial(color: .gray, isMetallic: false)
        let fixtures = Set(doc.fixtures().map { RenderEntityName.node($0.node.id) })
        func visit(_ e: Entity) {
            if fixtures.contains(e.name), let content = e.children.first(where: { $0.name == RenderEntityName.content }),
               content.components[ModelComponent.self] != nil {
                if simd_distance(e.transformMatrix(relativeTo: root).columns.3.xyz3, cameraModel) > distance {
                    content.components.set(ModelComponent(mesh: box, materials: [grey]))
                }
            }
            for c in e.children { visit(c) }
        }
        visit(root)
        return root
    }
}

extension SIMD4 where Scalar == Float {
    var xyz3: SIMD3<Float> { SIMD3(x, y, z) }
}
