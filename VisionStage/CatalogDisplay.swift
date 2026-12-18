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
    /// User-facing name (French for now). `rawValue` is the stable persisted key: never change it.
    var displayName: String {
        switch self {
        case .staging:   return "Scènes & Praticables"
        case .lighting:  return "Lumière"
        case .audio:     return "Son"
        case .video:     return "Vidéo & LED"
        case .truss:     return "Truss & Structures"
        case .rigging:   return "Levage & Rigging"
        case .sfx:       return "Effets spéciaux"
        case .control:   return "Régie & Consoles"
        case .power:     return "Énergie & Distribution"
        case .backline:  return "Backline"
        case .venue:     return "Mobilier & Sécurité"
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
    var displayName: String { brand == "Générique" ? model : "\(brand) \(model)" }

    var dimensionText: String {
        String(format: "%.2f × %.2f × %.2f m", width, height, depth)
    }

    /// Products drawn as a stack or hang of several cabinets (`quantity` parameter).
    var isStackable: Bool { shape == .lineArrayBox || shape == .subwoofer }
}

extension NodeKind.Tag {
    /// User-facing name of a node kind (French for now).
    var displayName: String {
        switch self {
        case .group:          return "Groupe"
        case .symbolInstance: return "Symbole"
        case .parametric:     return "Objet"
        case .geometry:       return "Géométrie"
        case .fixture:        return "Projecteur"
        case .lightSource:    return "Source lumineuse"
        case .camera:         return "Vue caméra"
        case .annotation:     return "Annotation"
        case .focusPoint:     return "Point de focus"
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
