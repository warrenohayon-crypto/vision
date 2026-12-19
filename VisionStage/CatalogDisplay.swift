//
//  CatalogDisplay.swift
//  VisionStage
//
//  User-facing text and icons for the core product catalog (French for now; localisation is
//  epic P3). The names and icons are the ones the Phase 0 `LibraryCategory` showed.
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
    static let genericBrand = "Générique"  // l10n-ignore: catalog data

    var displayName: String { brand == Self.genericBrand ? model : "\(brand) \(model)" }

    /// The brand as shown: brands are proper nouns, except the catalog's "generic" marker.
    var displayBrand: String { Self.displayBrand(brand) }

    static func displayBrand(_ brand: String) -> String {
        brand == genericBrand ? String(localized: "Generic", comment: "Brand of unbranded products.") : brand
    }

    /// The product family as shown. The bundled catalog names its families in French; known ones
    /// are localized here, others (a future catalog's) are shown as they are.
    var displayFamily: String { Self.displayFamily(family) }

    static func displayFamily(_ family: String) -> String {
        switch family {
        case "Accessoires": String(localized: "Accessories", comment: "Product family in the library.")
        case "Amplification": String(localized: "Amplification", comment: "Product family in the library.")
        case "Amplis": String(localized: "Amps", comment: "Product family in the library.")
        case "Angles & cubes": String(localized: "Corners & Cubes", comment: "Product family in the library.")
        case "Barres & Battens": String(localized: "Bars & Battens", comment: "Product family in the library.")
        case "Barrières": String(localized: "Barriers", comment: "Product family in the library.")
        case "Batteries": String(localized: "Drum Kits", comment: "Product family in the library.")
        case "Beam": String(localized: "Beam", comment: "Product family in the library.")
        case "Blinders": String(localized: "Blinders", comment: "Product family in the library.")
        case "Bumpers": String(localized: "Bumpers", comment: "Product family in the library.")
        case "CO2 & Jets": String(localized: "CO2 & Jets", comment: "Product family in the library.")
        case "Caméras": String(localized: "Cameras", comment: "Product family in the library.")
        case "Claviers": String(localized: "Keyboards", comment: "Product family in the library.")
        case "Colonnes": String(localized: "Column Speakers", comment: "Product family in the library.")
        case "Confettis": String(localized: "Confetti", comment: "Product family in the library.")
        case "Consoles lumière": String(localized: "Lighting Consoles", comment: "Product family in the library.")
        case "Consoles son": String(localized: "Sound Consoles", comment: "Product family in the library.")
        case "Câblage": String(localized: "Cabling", comment: "Product family in the library.")
        case "DJ": String(localized: "DJ", comment: "Product family in the library.")
        case "Distribution": String(localized: "Distribution", comment: "Product family in the library.")
        case "Effets & Pixels": String(localized: "Effects & Pixels", comment: "Product family in the library.")
        case "Escaliers": String(localized: "Stairs", comment: "Product family in the library.")
        case "Flammes": String(localized: "Flames", comment: "Product family in the library.")
        case "Flight cases": String(localized: "Flight Cases", comment: "Product family in the library.")
        case "Ground support": String(localized: "Ground Support", comment: "Product family in the library.")
        case "Groupes électrogènes": String(localized: "Generators", comment: "Product family in the library.")
        case "Hybride": String(localized: "Hybrid", comment: "Product family in the library.")
        case "Laser & Atmosphère": String(localized: "Lasers & Atmospherics", comment: "Product family in the library.")
        case "Line array": String(localized: "Line Array", comment: "Product family in the library.")
        case "Micros": String(localized: "Microphones", comment: "Product family in the library.")
        case "Mobilier": String(localized: "Furniture", comment: "Product family in the library.")
        case "Moteurs": String(localized: "Hoists", comment: "Product family in the library.")
        case "Murs LED": String(localized: "LED Walls", comment: "Product family in the library.")
        case "PAR LED": String(localized: "LED PARs", comment: "Product family in the library.")
        case "Point source": String(localized: "Point Source", comment: "Product family in the library.")
        case "Ponts assemblés": String(localized: "Assembled Truss Spans", comment: "Product family in the library.")
        case "Poursuites": String(localized: "Followspots", comment: "Product family in the library.")
        case "Praticables": String(localized: "Stage Decks", comment: "Product family in the library.")
        case "Projecteurs vidéo": String(localized: "Video Projectors", comment: "Product family in the library.")
        case "Retours / Wedges": String(localized: "Monitors / Wedges", comment: "Product family in the library.")
        case "Risers": String(localized: "Risers", comment: "Product family in the library.")
        case "Régie": String(localized: "Control Positions", comment: "Product family in the library.")
        case "Scènes assemblées": String(localized: "Assembled Stages", comment: "Product family in the library.")
        case "Scènes mobiles": String(localized: "Mobile Stages", comment: "Product family in the library.")
        case "Serveurs médias": String(localized: "Media Servers", comment: "Product family in the library.")
        case "Spot / Beam / Profile": String(localized: "Spot / Beam / Profile", comment: "Product family in the library.")
        case "Strobes": String(localized: "Strobes", comment: "Product family in the library.")
        case "Subwoofers": String(localized: "Subwoofers", comment: "Product family in the library.")
        case "Tentes & abris": String(localized: "Tents & Shelters", comment: "Product family in the library.")
        case "Toits de scène": String(localized: "Stage Roofs", comment: "Product family in the library.")
        case "Traditionnel": String(localized: "Conventional", comment: "Product family in the library.")
        case "Truss carré": String(localized: "Box Truss", comment: "Product family in the library.")
        case "Truss triangle": String(localized: "Triangle Truss", comment: "Product family in the library.")
        case "Truss échelle": String(localized: "Ladder Truss", comment: "Product family in the library.")
        case "Wash": String(localized: "Wash", comment: "Product family in the library.")
        case "Écrans de projection": String(localized: "Projection Screens", comment: "Product family in the library.")
        case "Étincelles froides": String(localized: "Cold Sparks", comment: "Product family in the library.")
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
