import Foundation
import simd

/// A layer table entry to write.
struct DXFLayerOut {
    var name: String
    var handle: String
    var colour: DXFColourOut?
    var isOff: Bool
    var isLocked: Bool
}

/// A block (definition) to write: its table record, BLOCK and ENDBLK handles, and its entities.
struct DXFBlockOut {
    var name: String
    var recordHandle: String
    var blockHandle: String
    var endHandle: String
    var hasAttributes = false
    var entities = DXFTagWriter()
    /// Bounds of the content in block coordinates (output units), for `$EXTMIN/$EXTMAX`.
    var bounds: DXFBounds = DXFBounds()
}

struct DXFBounds {
    var min = SIMD3<Double>(repeating: .infinity)
    var max = SIMD3<Double>(repeating: -.infinity)

    var isEmpty: Bool { min.x > max.x }

    mutating func add(_ p: SIMD3<Double>) {
        guard p.x.isFinite, p.y.isFinite, p.z.isFinite else { return }
        min = simd_min(min, p); max = simd_max(max, p)
    }

    mutating func add(_ other: DXFBounds, transform: simd_double4x4) {
        guard !other.isEmpty else { return }
        for i in 0..<8 {
            let c = SIMD3(i & 1 == 0 ? other.min.x : other.max.x, i & 2 == 0 ? other.min.y : other.max.y,
                          i & 4 == 0 ? other.min.z : other.max.z)
            add((transform * SIMD4(c, 1)).xyz)
        }
    }
}

/// The fixed parts of an AutoCAD 2013 (AC1027) DXF: header, classes, tables and objects, with the
/// links AutoCAD checks (owners, block records ↔ layouts, the plot-style placeholder and the
/// standard materials). Modelled on the minimal drawing ezdxf 1.4 writes for R2013.
struct DXFSkeleton {
    // Table handles.
    let vportTable, ltypeTable, layerTable, styleTable, viewTable, ucsTable, appidTable, dimstyleTable, blockRecordTable: String
    // Table records.
    let vportActive, ltypeByBlock, ltypeByLayer, ltypeContinuous, styleStandard, dimstyleStandard: String
    let appidACAD, appidOwn: String
    // Model and paper space.
    let modelRecord, modelBlock, modelEnd, modelLayout: String
    let paperRecord, paperBlock, paperEnd, paperLayout: String
    // Objects.
    let rootDictionary, groupDictionary, layoutDictionary, materialDictionary, mlineStyleDictionary, plotSettingsDictionary,
        plotStyleDictionary, plotStylePlaceholder, materialByBlock, materialByLayer, materialGlobal, mlineStyleStandard: String

    static let ownAppID = "VISIONSTAGE"

    init(handles h: inout DXFHandleAllocator) {
        vportTable = h.fresh(); ltypeTable = h.fresh(); layerTable = h.fresh(); styleTable = h.fresh(); viewTable = h.fresh()
        ucsTable = h.fresh(); appidTable = h.fresh(); dimstyleTable = h.fresh(); blockRecordTable = h.fresh()
        vportActive = h.fresh(); ltypeByBlock = h.fresh(); ltypeByLayer = h.fresh(); ltypeContinuous = h.fresh()
        styleStandard = h.fresh(); dimstyleStandard = h.fresh(); appidACAD = h.fresh(); appidOwn = h.fresh()
        modelRecord = h.fresh(); modelBlock = h.fresh(); modelEnd = h.fresh(); modelLayout = h.fresh()
        paperRecord = h.fresh(); paperBlock = h.fresh(); paperEnd = h.fresh(); paperLayout = h.fresh()
        rootDictionary = h.fresh(); groupDictionary = h.fresh(); layoutDictionary = h.fresh(); materialDictionary = h.fresh()
        mlineStyleDictionary = h.fresh(); plotSettingsDictionary = h.fresh(); plotStyleDictionary = h.fresh()
        plotStylePlaceholder = h.fresh(); materialByBlock = h.fresh(); materialByLayer = h.fresh(); materialGlobal = h.fresh()
        mlineStyleStandard = h.fresh()
    }

    // MARK: Header

    struct HeaderValues {
        var insUnits: Int
        var metric: Bool
        var extents: DXFBounds
        var handleSeed: String
    }

    func header(_ v: HeaderValues) -> DXFTagWriter {
        var w = DXFTagWriter()
        func variable(_ name: String) { w.tag(9, name) }
        w.tag(0, "SECTION"); w.tag(2, "HEADER")
        variable("$ACADVER"); w.tag(1, "AC1027")
        variable("$ACADMAINTVER"); w.tag(70, 105)
        variable("$DWGCODEPAGE"); w.tag(3, "ANSI_1252")
        variable("$INSBASE"); w.point(10, SIMD3<Double>.zero)
        let ext = v.extents.isEmpty ? DXFBounds(min: .zero, max: .zero) : v.extents
        variable("$EXTMIN"); w.point(10, ext.min)
        variable("$EXTMAX"); w.point(10, ext.max)
        variable("$LIMMIN"); w.point(10, SIMD2(ext.min.x, ext.min.y))
        variable("$LIMMAX"); w.point(10, SIMD2(ext.max.x, ext.max.y))
        variable("$ORTHOMODE"); w.tag(70, 0)
        variable("$REGENMODE"); w.tag(70, 1)
        variable("$FILLMODE"); w.tag(70, 1)
        variable("$MIRRTEXT"); w.tag(70, 0)
        variable("$LTSCALE"); w.tag(40, 1.0)
        variable("$ATTMODE"); w.tag(70, 1)
        variable("$TEXTSTYLE"); w.tag(7, "Standard")
        variable("$CLAYER"); w.tag(8, "0")
        variable("$CELTYPE"); w.tag(6, "ByLayer")
        variable("$CECOLOR"); w.tag(62, 256)
        variable("$DIMSTYLE"); w.tag(2, "Standard")
        variable("$LUNITS"); w.tag(70, 2)
        variable("$LUPREC"); w.tag(70, 4)
        variable("$AUNITS"); w.tag(70, 0)
        variable("$HANDSEED"); w.tag(5, v.handleSeed)
        variable("$INSUNITS"); w.tag(70, v.insUnits)
        variable("$MEASUREMENT"); w.tag(70, v.metric ? 1 : 0)
        variable("$PSTYLEMODE"); w.tag(290, 1)
        w.tag(0, "ENDSEC")
        return w
    }

    // MARK: Classes

    func classes() -> DXFTagWriter {
        var w = DXFTagWriter()
        w.tag(0, "SECTION"); w.tag(2, "CLASSES")
        for (dxfName, cppName, flags) in [("ACDBDICTIONARYWDFLT", "AcDbDictionaryWithDefault", 0), ("MATERIAL", "AcDbMaterial", 1153),
                                          ("LAYOUT", "AcDbLayout", 0), ("ACDBPLACEHOLDER", "AcDbPlaceHolder", 0)] {
            w.tag(0, "CLASS"); w.tag(1, dxfName); w.tag(2, cppName); w.tag(3, "ObjectDBX Classes")
            w.tag(90, flags); w.tag(91, 0); w.tag(280, 0); w.tag(281, 0)
        }
        w.tag(0, "ENDSEC")
        return w
    }

    // MARK: Tables

    func tables(layers: [DXFLayerOut], blocks: [DXFBlockOut]) -> DXFTagWriter {
        var w = DXFTagWriter()
        w.tag(0, "SECTION"); w.tag(2, "TABLES")

        func table(_ name: String, _ handle: String, count: Int, extraSubclass: String? = nil, _ body: (inout DXFTagWriter) -> Void) {
            w.tag(0, "TABLE"); w.tag(2, name); w.tag(5, handle); w.tag(330, "0"); w.tag(100, "AcDbSymbolTable"); w.tag(70, count)
            if let extraSubclass { w.tag(100, extraSubclass) }
            body(&w)
            w.tag(0, "ENDTAB")
        }
        func record(_ w: inout DXFTagWriter, _ type: String, _ handle: String, owner: String, subclass: String, handleCode: Int = 5) {
            w.tag(0, type); w.tag(handleCode, handle); w.tag(330, owner)
            w.tag(100, "AcDbSymbolTableRecord"); w.tag(100, subclass)
        }

        table("VPORT", vportTable, count: 1) { w in
            record(&w, "VPORT", vportActive, owner: vportTable, subclass: "AcDbViewportTableRecord")
            w.tag(2, "*Active"); w.tag(70, 0)
            w.point(10, SIMD2(0.0, 0.0)); w.point(11, SIMD2(1.0, 1.0)); w.point(12, SIMD2(0.0, 0.0)); w.point(13, SIMD2(0.0, 0.0))
            w.point(14, SIMD2(0.5, 0.5)); w.point(15, SIMD2(0.5, 0.5)); w.point(16, SIMD3(0.0, 0.0, 1.0)); w.point(17, SIMD3<Double>.zero)
            w.tag(40, 1000.0); w.tag(41, 1.34); w.tag(42, 50.0); w.tag(43, 0.0); w.tag(44, 0.0); w.tag(50, 0.0); w.tag(51, 0.0)
            w.tag(71, 0); w.tag(72, 1000); w.tag(73, 1); w.tag(74, 3); w.tag(75, 0); w.tag(76, 0); w.tag(77, 0); w.tag(78, 0)
            w.tag(281, 0); w.tag(65, 0); w.tag(146, 0.0)
        }
        table("LTYPE", ltypeTable, count: 3) { w in
            for (handle, name) in [(ltypeByBlock, "ByBlock"), (ltypeByLayer, "ByLayer"), (ltypeContinuous, "Continuous")] {
                record(&w, "LTYPE", handle, owner: ltypeTable, subclass: "AcDbLinetypeTableRecord")
                w.tag(2, name); w.tag(70, 0); w.tag(3, name == "Continuous" ? "Solid line" : ""); w.tag(72, 65); w.tag(73, 0); w.tag(40, 0.0)
            }
        }
        table("LAYER", layerTable, count: layers.count) { w in
            for layer in layers {
                record(&w, "LAYER", layer.handle, owner: layerTable, subclass: "AcDbLayerTableRecord")
                w.tag(2, layer.name)
                w.tag(70, layer.isLocked ? 4 : 0)
                let aci = layer.colour?.aci ?? 7
                w.tag(62, layer.isOff ? -aci : aci)
                if let rgb = layer.colour?.rgb { w.tag(420, rgb) }
                w.tag(6, "Continuous")
                w.tag(370, -3)
                w.tag(390, plotStylePlaceholder)
                w.tag(347, materialGlobal)
            }
        }
        table("STYLE", styleTable, count: 1) { w in
            record(&w, "STYLE", styleStandard, owner: styleTable, subclass: "AcDbTextStyleTableRecord")
            w.tag(2, "Standard"); w.tag(70, 0); w.tag(40, 0.0); w.tag(41, 1.0); w.tag(50, 0.0); w.tag(71, 0); w.tag(42, 2.5)
            w.tag(3, "arial.ttf"); w.tag(4, "")
        }
        table("VIEW", viewTable, count: 0) { _ in }
        table("UCS", ucsTable, count: 0) { _ in }
        table("APPID", appidTable, count: 2) { w in
            for (handle, name) in [(appidACAD, "ACAD"), (appidOwn, Self.ownAppID)] {
                record(&w, "APPID", handle, owner: appidTable, subclass: "AcDbRegAppTableRecord")
                w.tag(2, name); w.tag(70, 0)
            }
        }
        table("DIMSTYLE", dimstyleTable, count: 1, extraSubclass: "AcDbDimStyleTable") { w in
            record(&w, "DIMSTYLE", dimstyleStandard, owner: dimstyleTable, subclass: "AcDbDimStyleTableRecord", handleCode: 105)
            w.tag(2, "Standard"); w.tag(70, 0)
            w.tag(340, styleStandard)
        }
        table("BLOCK_RECORD", blockRecordTable, count: 2 + blocks.count) { w in
            for (handle, name, layout) in [(modelRecord, "*Model_Space", modelLayout), (paperRecord, "*Paper_Space", paperLayout)] {
                record(&w, "BLOCK_RECORD", handle, owner: blockRecordTable, subclass: "AcDbBlockTableRecord")
                w.tag(2, name); w.tag(340, layout); w.tag(70, 0); w.tag(280, 1); w.tag(281, 0)
            }
            for block in blocks {
                record(&w, "BLOCK_RECORD", block.recordHandle, owner: blockRecordTable, subclass: "AcDbBlockTableRecord")
                w.tag(2, block.name); w.tag(340, "0"); w.tag(70, 0); w.tag(280, 1); w.tag(281, 0)
            }
        }
        w.tag(0, "ENDSEC")
        return w
    }

    // MARK: Blocks

    static func blockBegin(_ w: inout DXFTagWriter, name: String, handle: String, owner: String, flags: Int) {
        w.tag(0, "BLOCK"); w.tag(5, handle); w.tag(330, owner); w.tag(100, "AcDbEntity"); w.tag(8, "0")
        w.tag(100, "AcDbBlockBegin"); w.tag(2, name); w.tag(70, flags); w.point(10, SIMD3<Double>.zero); w.tag(3, name); w.tag(1, "")
    }

    static func blockEnd(_ w: inout DXFTagWriter, handle: String, owner: String) {
        w.tag(0, "ENDBLK"); w.tag(5, handle); w.tag(330, owner); w.tag(100, "AcDbEntity"); w.tag(8, "0"); w.tag(100, "AcDbBlockEnd")
    }

    func blocks(_ blocks: [DXFBlockOut]) -> DXFTagWriter {
        var w = DXFTagWriter()
        w.tag(0, "SECTION"); w.tag(2, "BLOCKS")
        Self.blockBegin(&w, name: "*Model_Space", handle: modelBlock, owner: modelRecord, flags: 0)
        Self.blockEnd(&w, handle: modelEnd, owner: modelRecord)
        Self.blockBegin(&w, name: "*Paper_Space", handle: paperBlock, owner: paperRecord, flags: 0)
        Self.blockEnd(&w, handle: paperEnd, owner: paperRecord)
        for block in blocks {
            Self.blockBegin(&w, name: block.name, handle: block.blockHandle, owner: block.recordHandle, flags: block.hasAttributes ? 2 : 0)
            w.append(block.entities)
            Self.blockEnd(&w, handle: block.endHandle, owner: block.recordHandle)
        }
        w.tag(0, "ENDSEC")
        return w
    }

    // MARK: Objects

    func objects() -> DXFTagWriter {
        var w = DXFTagWriter()
        w.tag(0, "SECTION"); w.tag(2, "OBJECTS")
        func dictionary(_ handle: String, owner: String, _ entries: [(String, String)], type: String = "DICTIONARY") {
            w.tag(0, type); w.tag(5, handle); w.tag(330, owner); w.tag(100, "AcDbDictionary"); w.tag(281, 1)
            for (name, value) in entries { w.tag(3, name); w.tag(350, value) }
        }
        dictionary(rootDictionary, owner: "0", [
            ("ACAD_GROUP", groupDictionary), ("ACAD_LAYOUT", layoutDictionary), ("ACAD_MATERIAL", materialDictionary),
            ("ACAD_MLINESTYLE", mlineStyleDictionary), ("ACAD_PLOTSETTINGS", plotSettingsDictionary),
            ("ACAD_PLOTSTYLENAME", plotStyleDictionary),
        ])
        dictionary(groupDictionary, owner: rootDictionary, [])
        dictionary(layoutDictionary, owner: rootDictionary, [("Model", modelLayout), ("Layout1", paperLayout)])
        dictionary(materialDictionary, owner: rootDictionary, [("ByBlock", materialByBlock), ("ByLayer", materialByLayer), ("Global", materialGlobal)])
        dictionary(mlineStyleDictionary, owner: rootDictionary, [("Standard", mlineStyleStandard)])
        dictionary(plotSettingsDictionary, owner: rootDictionary, [])
        dictionary(plotStyleDictionary, owner: rootDictionary, [("Normal", plotStylePlaceholder)], type: "ACDBDICTIONARYWDFLT")
        w.tag(100, "AcDbDictionaryWithDefault"); w.tag(340, plotStylePlaceholder)
        w.tag(0, "ACDBPLACEHOLDER"); w.tag(5, plotStylePlaceholder); w.tag(330, plotStyleDictionary)

        for (handle, name, record, isModel) in [(modelLayout, "Model", modelRecord, true), (paperLayout, "Layout1", paperRecord, false)] {
            w.tag(0, "LAYOUT"); w.tag(5, handle); w.tag(330, layoutDictionary)
            w.tag(100, "AcDbPlotSettings"); w.tag(1, ""); w.tag(4, "A3"); w.tag(6, "")
            w.tag(40, 7.5); w.tag(41, 20.0); w.tag(42, 7.5); w.tag(43, 20.0); w.tag(44, 420.0); w.tag(45, 297.0)
            w.tag(46, 0.0); w.tag(47, 0.0); w.tag(48, 0.0); w.tag(49, 0.0); w.tag(140, 0.0); w.tag(141, 0.0)
            w.tag(142, 1.0); w.tag(143, 1.0); w.tag(70, isModel ? 1024 : 0); w.tag(72, 1); w.tag(73, 0); w.tag(74, 5)
            w.tag(7, ""); w.tag(75, 16); w.tag(76, 0); w.tag(77, 2); w.tag(78, 300); w.tag(147, 1.0); w.tag(148, 0.0); w.tag(149, 0.0)
            w.tag(100, "AcDbLayout"); w.tag(1, name); w.tag(70, 1); w.tag(71, isModel ? 0 : 1)
            w.point(10, SIMD2(0.0, 0.0)); w.point(11, SIMD2(420.0, 297.0)); w.point(12, SIMD3<Double>.zero)
            w.point(14, SIMD3(1e20, 1e20, 1e20)); w.point(15, SIMD3(-1e20, -1e20, -1e20)); w.tag(146, 0.0)
            w.point(13, SIMD3<Double>.zero); w.point(16, SIMD3(1.0, 0.0, 0.0)); w.point(17, SIMD3(0.0, 1.0, 0.0))
            w.tag(76, 1); w.tag(330, record)
        }
        for (handle, name) in [(materialByBlock, "ByBlock"), (materialByLayer, "ByLayer"), (materialGlobal, "Global")] {
            w.tag(0, "MATERIAL"); w.tag(5, handle)
            w.tag(102, "{ACAD_REACTORS"); w.tag(330, materialDictionary); w.tag(102, "}")
            w.tag(330, materialDictionary); w.tag(100, "AcDbMaterial"); w.tag(1, name); w.tag(2, "")
            // Defaults as AutoCAD writes them for the three standard materials (via ezdxf).
            w.tag(70, 0); w.tag(40, 1.0); w.tag(71, 1); w.tag(41, 1.0); w.tag(91, -1023410177); w.tag(42, 1.0); w.tag(72, 1)
            w.tag(3, ""); w.tag(73, 1); w.tag(74, 1); w.tag(75, 1); w.tag(44, 0.5); w.tag(73, 0); w.tag(45, 1.0); w.tag(46, 1.0)
            w.tag(77, 1); w.tag(4, ""); w.tag(78, 1); w.tag(79, 1); w.tag(170, 1); w.tag(48, 1.0); w.tag(171, 1); w.tag(6, "")
            w.tag(172, 1); w.tag(173, 1); w.tag(174, 1); w.tag(140, 1.0); w.tag(141, 1.0); w.tag(175, 1); w.tag(7, "")
            w.tag(176, 1); w.tag(177, 1); w.tag(178, 1); w.tag(143, 1.0); w.tag(179, 1); w.tag(8, ""); w.tag(270, 1); w.tag(271, 1)
            w.tag(272, 1); w.tag(145, 1.0); w.tag(146, 1.0); w.tag(273, 1); w.tag(9, ""); w.tag(274, 1); w.tag(275, 1); w.tag(276, 1)
            w.tag(42, 1.0); w.tag(72, 1); w.tag(3, ""); w.tag(73, 1); w.tag(74, 1); w.tag(75, 1); w.tag(94, 63)
        }
        w.tag(0, "MLINESTYLE"); w.tag(5, mlineStyleStandard)
        w.tag(102, "{ACAD_REACTORS"); w.tag(330, mlineStyleDictionary); w.tag(102, "}")
        w.tag(330, mlineStyleDictionary); w.tag(100, "AcDbMlineStyle"); w.tag(2, "Standard"); w.tag(70, 0); w.tag(3, "")
        w.tag(62, 256); w.tag(51, 90.0); w.tag(52, 90.0); w.tag(71, 2)
        w.tag(49, 0.5); w.tag(62, 256); w.tag(6, "BYLAYER"); w.tag(49, -0.5); w.tag(62, 256); w.tag(6, "BYLAYER")
        w.tag(0, "ENDSEC")
        return w
    }
}
