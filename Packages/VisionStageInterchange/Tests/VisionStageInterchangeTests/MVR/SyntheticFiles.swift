import Foundation
import simd
@testable import VisionStageInterchange

/// Builders for SYNTHETIC GLB, GDTF and MVR files, written from the specs (R-01 §3–4), not
/// exported by a real application. No manufacturer or customer file is committed.
enum Synth {
    static func uuid(_ n: Int) -> String { String(format: "A0000000-0000-4000-8000-%012X", n) }

    // MARK: GLB

    struct GLBPrimitive {
        var positions: [SIMD3<Float>]
        var normals: [SIMD3<Float>] = []
        var uvs: [SIMD2<Float>] = []
        var indices: [UInt16]? = nil
        var mode: Int? = nil
        var material: Int? = nil
    }

    /// A GLB with one mesh (several primitives) on one node with an optional TRS / matrix.
    static func glb(_ primitives: [GLBPrimitive], translation: SIMD3<Double>? = nil, rotation: simd_quatd? = nil,
                    scale: SIMD3<Double>? = nil, matrix: [Double]? = nil, materials: [[String: Any]]? = nil,
                    extensionsRequired: [String]? = nil, externalBuffer: String? = nil, dataURI: Bool = false,
                    childOfParentTranslation: SIMD3<Double>? = nil) -> (glb: Data, bin: Data) {
        var bin = Data()
        var accessors: [[String: Any]] = []
        var views: [[String: Any]] = []
        func add(_ bytes: Data, count: Int, type: String, componentType: Int, minMax: ([Float], [Float])? = nil) -> Int {
            while bin.count % 4 != 0 { bin.append(0) }
            views.append(["buffer": 0, "byteOffset": bin.count, "byteLength": bytes.count])
            bin.append(bytes)
            var a: [String: Any] = ["bufferView": views.count - 1, "componentType": componentType, "count": count, "type": type]
            if let (mn, mx) = minMax { a["min"] = mn; a["max"] = mx }
            accessors.append(a)
            return accessors.count - 1
        }
        var prims: [[String: Any]] = []
        for p in primitives {
            var posBytes = Data()
            for v in p.positions { for c in [v.x, v.y, v.z] { withUnsafeBytes(of: c.bitPattern.littleEndian) { posBytes.append(contentsOf: $0) } } }
            let mn = (0..<3).map { i in p.positions.map { $0[i] }.min() ?? 0 }
            let mx = (0..<3).map { i in p.positions.map { $0[i] }.max() ?? 0 }
            var attributes: [String: Int] = ["POSITION": add(posBytes, count: p.positions.count, type: "VEC3", componentType: 5126, minMax: (mn, mx))]
            if !p.normals.isEmpty {
                var nb = Data()
                for v in p.normals { for c in [v.x, v.y, v.z] { withUnsafeBytes(of: c.bitPattern.littleEndian) { nb.append(contentsOf: $0) } } }
                attributes["NORMAL"] = add(nb, count: p.normals.count, type: "VEC3", componentType: 5126)
            }
            if !p.uvs.isEmpty {
                var ub = Data()
                for v in p.uvs { for c in [v.x, v.y] { withUnsafeBytes(of: c.bitPattern.littleEndian) { ub.append(contentsOf: $0) } } }
                attributes["TEXCOORD_0"] = add(ub, count: p.uvs.count, type: "VEC2", componentType: 5126)
            }
            var prim: [String: Any] = ["attributes": attributes]
            if let idx = p.indices {
                var ib = Data()
                for i in idx { withUnsafeBytes(of: i.littleEndian) { ib.append(contentsOf: $0) } }
                prim["indices"] = add(ib, count: idx.count, type: "SCALAR", componentType: 5123)
            }
            if let m = p.mode { prim["mode"] = m }
            if let m = p.material { prim["material"] = m }
            prims.append(prim)
        }
        while bin.count % 4 != 0 { bin.append(0) }
        var node: [String: Any] = ["mesh": 0]
        if let t = translation { node["translation"] = [t.x, t.y, t.z] }
        if let r = rotation { node["rotation"] = [r.imag.x, r.imag.y, r.imag.z, r.real] }
        if let s = scale { node["scale"] = [s.x, s.y, s.z] }
        if let m = matrix { node["matrix"] = m }
        var nodes: [[String: Any]] = [node]
        var roots = [0]
        if let pt = childOfParentTranslation {
            nodes.append(["children": [0], "translation": [pt.x, pt.y, pt.z]])
            roots = [1]
        }
        var buffer: [String: Any] = ["byteLength": bin.count]
        if let externalBuffer { buffer["uri"] = externalBuffer }
        if dataURI { buffer["uri"] = "data:application/octet-stream;base64," + bin.base64EncodedString() }
        var json: [String: Any] = [
            "asset": ["version": "2.0"], "scene": 0, "scenes": [["nodes": roots]], "nodes": nodes,
            "meshes": [["primitives": prims]], "accessors": accessors, "bufferViews": views, "buffers": [buffer],
        ]
        if let materials { json["materials"] = materials }
        if let extensionsRequired { json["extensionsRequired"] = extensionsRequired; json["extensionsUsed"] = extensionsRequired }
        var js = try! JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])
        while js.count % 4 != 0 { js.append(0x20) }
        let embedBin = externalBuffer == nil && !dataURI
        var body = Data()
        body.appendLE32(UInt32(js.count)); body.appendLE32(0x4E4F_534A); body.append(js)
        if embedBin { body.appendLE32(UInt32(bin.count)); body.appendLE32(0x004E_4942); body.append(bin) }
        var out = Data()
        out.appendLE32(0x4654_6C67); out.appendLE32(2); out.appendLE32(UInt32(12 + body.count)); out.append(body)
        return (out, bin)
    }

    /// A unit right triangle in the glTF XY plane (normal +Z), i.e. vertex (0,1,0) is "up" in glTF.
    static var triangle: Data {
        glb([GLBPrimitive(positions: [SIMD3(0, 0, 0), SIMD3(1, 0, 0), SIMD3(0, 1, 0)],
                          normals: Array(repeating: SIMD3(0, 0, 1), count: 3), indices: [0, 1, 2])]).glb
    }

    // MARK: GDTF

    static let spotTypeGUID = "B0000000-0000-4000-8000-00000000AAAA"

    /// A small GDTF for a moving head: Base → Yoke (Axis) → Head (Axis) → Beam, two modes
    /// (one 16-bit, one with a GeometryReference-based second break), physical data and a glTF model.
    static func gdtf(name: String = "Robin MegaPointe", manufacturer: String = "Robe Lighting", dataVersion: String = "1.1",
                     guid: String = spotTypeGUID, extraXML: String = "", includeModelFile: Bool = true) -> Data {
        let xml = """
        <?xml version="1.0" encoding="UTF-8" standalone="no" ?>
        <GDTF DataVersion="\(dataVersion)">
          <FixtureType Name="\(name)" ShortName="MegaP" LongName="\(name) LED" Manufacturer="\(manufacturer)" Description="Spot" FixtureTypeID="\(guid)" Thumbnail="" RefFT="">
            <AttributeDefinitions/>
            <Wheels>
              <Wheel Name="Gobo1"><Slot Name="Open"/><Slot Name="Gobo 1" MediaFileName="gobo1"/></Wheel>
              <Wheel Name="Color1"><Slot Name="Open"/></Wheel>
            </Wheels>
            <PhysicalDescriptions>
              <Properties>
                <OperatingTemperature High="45" Low="0"/>
                <Weight Value="22.5"/>
                <PowerConsumption Value="470" PowerFactor="1"/>
                <LegHeight Value="0.1"/>
              </Properties>
            </PhysicalDescriptions>
            <Models>
              <Model Name="Base" File="base" Length="0.4" Width="0.3" Height="0.2" PrimitiveType="Base"/>
              <Model Name="Yoke" File="yoke(1)" Length="0.3" Width="0.1" Height="0.4" PrimitiveType="Yoke"/>
              <Model Name="Head" File="" Length="0.2" Width="0.2" Height="0.3" PrimitiveType="Head"/>
              <Model Name="Pixel" File="" Length="0.05" Width="0.05" Height="0.05" PrimitiveType="Cube"/>
            </Models>
            <Geometries>
              <Geometry Name="Base" Model="Base" Position="{1,0,0,0}{0,1,0,0}{0,0,1,0}{0,0,0,1}">
                <Axis Name="Yoke" Model="Yoke" Position="{1,0,0,0}{0,1,0,0}{0,0,1,-0.2}{0,0,0,1}">
                  <Axis Name="Head" Model="Head" Position="{1,0,0,0}{0,1,0,0}{0,0,1,-0.3}{0,0,0,1}">
                    <Beam Name="Beam" Model="Head" Position="{1,0,0,0}{0,1,0,0}{0,0,1,-0.1}{0,0,0,1}" BeamType="Spot" BeamAngle="42" FieldAngle="45" BeamRadius="0.06" LuminousFlux="12000" PowerConsumption="470" ColorTemperature="7500" LampType="Discharge" ThrowRatio="1" RectangleRatio="1.7777"/>
                    <FutureGeometry Name="Something from GDTF 2.0" NewAttribute="x"/>
                  </Axis>
                </Axis>
                <GeometryReference Name="Pixel 1" Geometry="Pixel" Position="{1,0,0,0.1}{0,1,0,0}{0,0,1,0}{0,0,0,1}">
                  <Break DMXOffset="1" DMXBreak="2"/>
                </GeometryReference>
                <GeometryReference Name="Pixel 2" Geometry="Pixel" Position="{1,0,0,0.2}{0,1,0,0}{0,0,1,0}{0,0,0,1}">
                  <Break DMXOffset="4" DMXBreak="2"/>
                </GeometryReference>
              </Geometry>
              <Geometry Name="Pixel" Model="Pixel" Position="{1,0,0,0}{0,1,0,0}{0,0,1,0}{0,0,0,1}">
                <Beam Name="PixelBeam" BeamType="Wash" Position="{1,0,0,0}{0,1,0,0}{0,0,1,0}{0,0,0,1}"/>
              </Geometry>
            </Geometries>
            <DMXModes>
              <DMXMode Name="Mode 1 - Standard 16 - bit" Geometry="Base">
                <DMXChannels>
                  <DMXChannel DMXBreak="1" Offset="1,2" Geometry="Yoke"/>
                  <DMXChannel DMXBreak="1" Offset="3,4" Geometry="Head"/>
                  <DMXChannel DMXBreak="1" Offset="39" Geometry="Beam"/>
                  <DMXChannel DMXBreak="1" Offset="None" Geometry="Beam"/>
                </DMXChannels>
              </DMXMode>
              <DMXMode Name="Pixel mode" Geometry="Base">
                <DMXChannels>
                  <DMXChannel DMXBreak="1" Offset="1" Geometry="Beam"/>
                  <DMXChannel DMXBreak="Overwrite" Offset="1,2,3" Geometry="PixelBeam"/>
                </DMXChannels>
              </DMXMode>
            </DMXModes>
            <Revisions><Revision Date="2024-01-01T00:00:00" Text="Rev 7"/></Revisions>
            \(extraXML)
          </FixtureType>
        </GDTF>
        """
        var z = ZipWriter()
        try! z.add("description.xml", Data(xml.utf8))
        if includeModelFile {
            // A 2 × 2 × 2 glTF box corner set (Y-up): fitted to Base's 0.4 × 0.3 × 0.2 (L × W × H).
            let base = glb([GLBPrimitive(positions: [SIMD3(-1, -1, -1), SIMD3(1, -1, -1), SIMD3(1, 1, 1), SIMD3(-1, 1, 1)],
                                         indices: [0, 1, 2, 0, 2, 3])]).glb
            try! z.add("models/gltf/base.glb", base, method: .store)
            try! z.add("models/3ds/yoke(1).3ds", Data("3DS-PLACEHOLDER".utf8))
        }
        return try! z.finish()
    }

    // MARK: MVR

    static func mvr(xml: String, files: [String: Data] = [:]) -> Data {
        var z = ZipWriter()
        try! z.add("GeneralSceneDescription.xml", Data(xml.utf8))
        for (name, data) in files.sorted(by: { $0.key < $1.key }) { try! z.add(name, data) }
        return try! z.finish()
    }

    static func matrix(u: SIMD3<Double> = SIMD3(1, 0, 0), v: SIMD3<Double> = SIMD3(0, 1, 0), w: SIMD3<Double> = SIMD3(0, 0, 1),
                       o: SIMD3<Double> = .zero) -> String {
        func f(_ x: SIMD3<Double>) -> String { String(format: "{%.6f,%.6f,%.6f}", x.x, x.y, x.z) }
        return "<Matrix>\(f(u))\(f(v))\(f(w))\(f(o))</Matrix>"
    }

    static let rot90 = (u: SIMD3<Double>(0, 1, 0), v: SIMD3<Double>(-1, 0, 0))

    /// A port of R-01's `make_synthetic_mvr.py` scene (MVR 1.6), with known positions:
    /// - Group "Stage left bay" at (1000, 0, 0) mm rotated 90° about Z; its deck at local (2000, 0, 0)
    ///   lands at world (1, 2, 0) m.
    /// - Truss at 6 m with two fixtures at +6 m local (world 12 m); fixture A patched "1.1",
    ///   fixture B a multipatch of A.
    /// - Layer "Video" elevated 2.5 m.
    static func rigXML(fixtureAX: Double = 500, extraFixtures: String = "", extraLayerContent: String = "") -> String {
        """
        <?xml version="1.0" encoding="UTF-8" standalone="no" ?>
        <GeneralSceneDescription verMajor="1" verMinor="6" provider="Synthetic" providerVersion="0">
        <UserData><Data provider="Synthetic" ver="1"/></UserData>
        <Scene>
        <AUXData>
         <Class uuid="\(uuid(70))" name="Lighting-Spots"/><Class uuid="\(uuid(71))" name="Staging-Truss"/>
         <Position uuid="\(uuid(60))" name="FOH"/>
         <Symdef uuid="\(uuid(10))" name="Box truss 2m"><ChildList><Geometry3D fileName="truss.glb">\(matrix())</Geometry3D></ChildList></Symdef>
         <Symdef uuid="\(uuid(11))" name="Nested symbol"><ChildList><Symbol uuid="\(uuid(12))" symdef="\(uuid(10))">\(matrix(o: SIMD3(0, 0, 100)))</Symbol></ChildList></Symdef>
         <Symdef uuid="\(uuid(13))" name="Old 3ds no extension"><ChildList><Geometry3D fileName="legacy"/></ChildList></Symdef>
         <Symdef uuid="\(uuid(14))" name="Hoist (empty)"><ChildList/></Symdef>
         <MappingDefinition uuid="\(uuid(80))" name="Wall feed"><SizeX>1920</SizeX><SizeY>1080</SizeY><Source linkedGeometry="Display" type="NDI">Feed1</Source></MappingDefinition>
        </AUXData>
        <Layers>
         <Layer uuid="\(uuid(1))" name="Stage">\(matrix())<ChildList>
          <GroupObject name="Stage left bay" uuid="\(uuid(20))">\(matrix(u: rot90.u, v: rot90.v, o: SIMD3(1000, 0, 0)))<ChildList>
            <SceneObject name="Deck 2x1" uuid="\(uuid(21))">\(matrix(o: SIMD3(2000, 0, 0)))<Classing>\(uuid(71))</Classing><Geometries><Geometry3D fileName="truss.glb"/></Geometries></SceneObject>
          </ChildList></GroupObject>
          <Truss name="Box truss 3m" uuid="\(uuid(22))">\(matrix(o: SIMD3(0, 0, 6000)))<Classing>\(uuid(71))</Classing><Position>\(uuid(60))</Position><Geometries><Symbol uuid="\(uuid(23))" symdef="\(uuid(11))"/></Geometries><Function>FOH bar</Function>
            <ChildList>
              <Fixture name="Spot A" uuid="\(uuid(100))">\(matrix(o: SIMD3(fixtureAX, 0, 6000)))<GDTFSpec>Robin MegaPointe.gdtf</GDTFSpec><GDTFMode>Mode 1 - Standard 16 - bit</GDTFMode><Focus>\(uuid(50))</Focus><Position>\(uuid(60))</Position><Classing>\(uuid(70))</Classing><Addresses><Address break="0">1.1</Address><Address break="1">0</Address></Addresses><FixtureID>101</FixtureID><FixtureIDNumeric>101</FixtureIDNumeric><UnitNumber>1</UnitNumber><CustomId>7</CustomId><CustomIdType>1</CustomIdType><Color>0.312712,0.329008,100.0</Color><Gobo rotation="0">gobo1</Gobo><DMXInvertPan>true</DMXInvertPan><CastShadow>true</CastShadow><Connections><Connection own="Input" other="Output" toObject="\(uuid(101))"/></Connections></Fixture>
              <Fixture name="Spot B (multipatch of A)" uuid="\(uuid(101))" multipatch="\(uuid(100))">\(matrix(o: SIMD3(-500, 0, 6000)))<GDTFSpec>Robin MegaPointe.gdtf</GDTFSpec><GDTFMode>Mode 1 - Standard 16 - bit</GDTFMode><Addresses><Address break="0">40</Address></Addresses></Fixture>
              \(extraFixtures)
            </ChildList></Truss>
          <Support name="Chain hoist" uuid="\(uuid(24))">\(matrix(o: SIMD3(0, 0, 8000)))<Geometries><Symbol uuid="\(uuid(25))" symdef="\(uuid(13))"/></Geometries><ChainLength>2000</ChainLength></Support>
          <FocusPoint name="Centre stage" uuid="\(uuid(50))">\(matrix())<Geometries><Geometry3D fileName="truss.glb"/></Geometries></FocusPoint>
          <SceneObject name="Hoist marker" uuid="\(uuid(26))"><Geometries><Symbol uuid="\(uuid(27))" symdef="\(uuid(14))"/></Geometries></SceneObject>
         </ChildList></Layer>
         <Layer uuid="\(uuid(2))" name="Video">\(matrix(o: SIMD3(0, 0, 2500)))<ChildList>
          <VideoScreen name="LED wall" uuid="\(uuid(30))">\(matrix(o: SIMD3(0, -4000, 0)))<Geometries><Geometry3D fileName="truss.glb"/></Geometries><Sources><Source linkedGeometry="Display" type="NDI">Feed1</Source></Sources></VideoScreen>
          <Projector name="Projector 1" uuid="\(uuid(31))">\(matrix(o: SIMD3(0, 8000, 1000)))<Geometries><Geometry3D fileName="truss.glb"/></Geometries><Projections><Projection><Source linkedGeometry="Beam" type="File">movie.mov</Source><ScaleHandeling>ScaleKeepRatio</ScaleHandeling></Projection></Projections></Projector>
          <SceneObject name="Unknown future node" uuid="\(uuid(32))"><FutureThing a="1"/></SceneObject>
          \(extraLayerContent)
         </ChildList></Layer>
        </Layers></Scene></GeneralSceneDescription>
        """
    }

    static func rig(fixtureAX: Double = 500, extraFixtures: String = "", extraLayerContent: String = "", gdtf: Data? = Synth.gdtf()) -> Data {
        var files: [String: Data] = ["truss.glb": triangle, "legacy.3ds": Data("3DS-PLACEHOLDER".utf8)]
        if let gdtf { files["Robin MegaPointe.gdtf"] = gdtf }
        return mvr(xml: rigXML(fixtureAX: fixtureAX, extraFixtures: extraFixtures, extraLayerContent: extraLayerContent), files: files)
    }
}

extension Data {
    mutating func appendLE32(_ v: UInt32) { Swift.withUnsafeBytes(of: v.littleEndian) { append(contentsOf: $0) } }
}
