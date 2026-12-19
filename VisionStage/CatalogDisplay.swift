//
//  CatalogDisplay.swift
//  VisionStage
//
//  User-facing text and icons for the core product catalog, localized (P3-01). The catalog data is
//  English (CONTENT-01); brand "Generic" and the family names are localized here, specs and model
//  names stay English. The names and icons are the ones the Phase 0 `LibraryCategory` showed.
//

import Foundation
import VisionStageCore

extension CatalogCategory: @retroactive Identifiable {
    public var id: String { rawValue }
}

extension CatalogCategory {
    /// User-facing name, localized (P3-01). `rawValue` is the stable persisted key: never change it.
    var displayName: String {
        switch self {
        case .staging:   return String(localized: "Stages & Decks")
        case .lighting:  return String(localized: "Lighting")
        case .audio:     return String(localized: "Sound")
        case .video:     return String(localized: "Video & LED")
        case .truss:     return String(localized: "Truss & Structures")
        case .rigging:   return String(localized: "Rigging & Hoists")
        case .sfx:       return String(localized: "Special Effects")
        case .control:   return String(localized: "Control & Consoles")
        case .power:     return String(localized: "Power & Distribution")
        case .backline:  return String(localized: "Backline")
        case .venue:     return String(localized: "Furniture & Safety")
        }
    }

    var icon: String {
        switch self {
        case .staging:  return "theatermasks.fill"
        case .lighting: return "lightbulb.fill"
        case .audio:    return "speaker.wave.3.fill"
        case .video:    return "tv.fill"
        case .truss:    return "square.3.layers.3d"
        case .rigging:  return "link"
        case .sfx:      return "flame.fill"
        case .control:  return "slider.horizontal.3"
        case .power:    return "bolt.fill"
        case .backline: return "guitars.fill"
        case .venue:    return "chair.lounge.fill"
        }
    }
}

extension CatalogProduct {
    /// The catalog's brand for generic (unbranded) products. Catalog data: compare, don't show.
    static let genericBrand = "Generic"

    var displayName: String { brand == Self.genericBrand ? model : "\(brand) \(model)" }

    /// The brand as shown: brands are proper nouns, except the catalog's "generic" marker.
    var displayBrand: String { Self.displayBrand(brand) }

    static func displayBrand(_ brand: String) -> String {
        brand == genericBrand ? String(localized: "Generic", comment: "Brand of unbranded products.") : brand
    }

    /// The product family as shown. The bundled catalog names its families in English (CONTENT-01);
    /// known ones are localized here, others (a future catalog's) are shown as they are.
    var displayFamily: String { Self.displayFamily(family) }

    static func displayFamily(_ family: String) -> String {
        switch family {
        case "Accessories": String(localized: "Accessories", comment: "Product family in the library.")
        case "Amplification": String(localized: "Amplification", comment: "Product family in the library.")
        case "Amps": String(localized: "Amps", comment: "Product family in the library.")
        case "Corners & Cubes": String(localized: "Corners & Cubes", comment: "Product family in the library.")
        case "Bars & Battens": String(localized: "Bars & Battens", comment: "Product family in the library.")
        case "Barriers": String(localized: "Barriers", comment: "Product family in the library.")
        case "Drum Kits": String(localized: "Drum Kits", comment: "Product family in the library.")
        case "Beam": String(localized: "Beam", comment: "Product family in the library.")
        case "Blinders": String(localized: "Blinders", comment: "Product family in the library.")
        case "Bumpers": String(localized: "Bumpers", comment: "Product family in the library.")
        case "CO2 & Jets": String(localized: "CO2 & Jets", comment: "Product family in the library.")
        case "Cameras": String(localized: "Cameras", comment: "Product family in the library.")
        case "Keyboards": String(localized: "Keyboards", comment: "Product family in the library.")
        case "Column Speakers": String(localized: "Column Speakers", comment: "Product family in the library.")
        case "Confetti": String(localized: "Confetti", comment: "Product family in the library.")
        case "Lighting Consoles": String(localized: "Lighting Consoles", comment: "Product family in the library.")
        case "Sound Consoles": String(localized: "Sound Consoles", comment: "Product family in the library.")
        case "Cabling": String(localized: "Cabling", comment: "Product family in the library.")
        case "DJ": String(localized: "DJ", comment: "Product family in the library.")
        case "Distribution": String(localized: "Distribution", comment: "Product family in the library.")
        case "Effects & Pixels": String(localized: "Effects & Pixels", comment: "Product family in the library.")
        case "Stairs": String(localized: "Stairs", comment: "Product family in the library.")
        case "Flames": String(localized: "Flames", comment: "Product family in the library.")
        case "Flight Cases": String(localized: "Flight Cases", comment: "Product family in the library.")
        case "Ground Support": String(localized: "Ground Support", comment: "Product family in the library.")
        case "Generators": String(localized: "Generators", comment: "Product family in the library.")
        case "Hybrid": String(localized: "Hybrid", comment: "Product family in the library.")
        case "Lasers & Atmospherics": String(localized: "Lasers & Atmospherics", comment: "Product family in the library.")
        case "Line Array": String(localized: "Line Array", comment: "Product family in the library.")
        case "Microphones": String(localized: "Microphones", comment: "Product family in the library.")
        case "Furniture": String(localized: "Furniture", comment: "Product family in the library.")
        case "Hoists": String(localized: "Hoists", comment: "Product family in the library.")
        case "LED Walls": String(localized: "LED Walls", comment: "Product family in the library.")
        case "LED PARs": String(localized: "LED PARs", comment: "Product family in the library.")
        case "Point Source": String(localized: "Point Source", comment: "Product family in the library.")
        case "Assembled Truss Spans": String(localized: "Assembled Truss Spans", comment: "Product family in the library.")
        case "Followspots": String(localized: "Followspots", comment: "Product family in the library.")
        case "Stage Decks": String(localized: "Stage Decks", comment: "Product family in the library.")
        case "Video Projectors": String(localized: "Video Projectors", comment: "Product family in the library.")
        case "Monitors / Wedges": String(localized: "Monitors / Wedges", comment: "Product family in the library.")
        case "Risers": String(localized: "Risers", comment: "Product family in the library.")
        case "Control Positions": String(localized: "Control Positions", comment: "Product family in the library.")
        case "Assembled Stages": String(localized: "Assembled Stages", comment: "Product family in the library.")
        case "Mobile Stages": String(localized: "Mobile Stages", comment: "Product family in the library.")
        case "Media Servers": String(localized: "Media Servers", comment: "Product family in the library.")
        case "Spot / Beam / Profile": String(localized: "Spot / Beam / Profile", comment: "Product family in the library.")
        case "Strobes": String(localized: "Strobes", comment: "Product family in the library.")
        case "Subwoofers": String(localized: "Subwoofers", comment: "Product family in the library.")
        case "Tents & Shelters": String(localized: "Tents & Shelters", comment: "Product family in the library.")
        case "Stage Roofs": String(localized: "Stage Roofs", comment: "Product family in the library.")
        case "Conventional": String(localized: "Conventional", comment: "Product family in the library.")
        case "Box Truss": String(localized: "Box Truss", comment: "Product family in the library.")
        case "Triangle Truss": String(localized: "Triangle Truss", comment: "Product family in the library.")
        case "Ladder Truss": String(localized: "Ladder Truss", comment: "Product family in the library.")
        case "Wash": String(localized: "Wash", comment: "Product family in the library.")
        case "Projection Screens": String(localized: "Projection Screens", comment: "Product family in the library.")
        case "Cold Sparks": String(localized: "Cold Sparks", comment: "Product family in the library.")
        default: family
        }
    }

    var dimensionText: String {
        String(format: "%.2f × %.2f × %.2f m", width, height, depth)
    }

    /// Products drawn as a stack or hang of several cabinets (`quantity` parameter).
    var isStackable: Bool { shape == .lineArrayBox || shape == .subwoofer }
}

extension NodeKind.Tag {
    /// User-facing name of a node kind, localized (P3-01).
    var displayName: String {
        switch self {
        case .group:          return String(localized: "Group")
        case .symbolInstance: return String(localized: "Symbol")
        case .parametric:     return String(localized: "Object")
        case .geometry:       return String(localized: "Geometry")
        case .fixture:        return String(localized: "Fixture")
        case .lightSource:    return String(localized: "Light Source")
        case .camera:         return String(localized: "Camera View")
        case .annotation:     return String(localized: "Annotation")
        case .focusPoint:     return String(localized: "Focus Point")
        }
    }

    var icon: String {
        switch self {
        case .group:          return "folder"
        case .symbolInstance: return "square.on.square"
        case .parametric:     return "cube"
        case .geometry:       return "cube.transparent"
        case .fixture:        return "lightbulb.fill"
        case .lightSource:    return "sun.max"
        case .camera:         return "video"
        case .annotation:     return "textformat"
        case .focusPoint:     return "scope"
        }
    }
}
