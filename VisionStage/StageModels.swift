//
//  StageModels.swift
//  VisionStage
//

import SwiftUI

// MARK: - Data Models

struct StageElement: Identifiable, Codable, Equatable {
    var id = UUID()
    var name: String
    var type: ElementType
    var position: SIMD3<Float>
    var rotation: Float       // Y-axis rotation in degrees
    var scale: Float
    var color: ElementColor
    var isActive: Bool
    var notes: String
    /// Library product this element was created from (nil = generic element).
    var productID: String? = nil
    /// Number of cabinets for line arrays / subs (hang or stack size).
    var quantity: Int = 1
    /// Locked elements can be selected but not dragged (roofs, decks, tents).
    var isLocked: Bool = false
    /// Hung under the rig or standing on a surface. `.auto` decides from height.
    var mounting: Mounting = .auto

    var product: LibraryProduct? { productID.flatMap { ProductLibrary.product(id: $0) } }

    enum ElementType: String, Codable, CaseIterable {
        case mainStage = "mainStage"
        case screen = "screen"
        case lighting = "lighting"
        case speaker = "speaker"
        case camera = "camera"
        case truss = "truss"
        case rigging = "rigging"
        case sfx = "sfx"
        case control = "control"
        case power = "power"
        case backline = "backline"
        case table = "table"
        case chair = "chair"

        /// User-facing name (French for now). `rawValue` is the stable persisted key: never change it.
        var displayName: String {
            switch self {
            case .mainStage:  return "Scène principale"
            case .screen:     return "Écran LED"
            case .lighting:   return "Éclairage"
            case .speaker:    return "Enceinte"
            case .camera:     return "Caméra"
            case .truss:      return "Structure / Truss"
            case .rigging:    return "Levage / Rigging"
            case .sfx:        return "Effets spéciaux"
            case .control:    return "Régie / Console"
            case .power:      return "Énergie"
            case .backline:   return "Backline"
            case .table:      return "Table technique"
            case .chair:      return "Chaise / Siège"
            }
        }

        var icon: String {
            switch self {
            case .mainStage:  return "theatermasks.fill"
            case .screen:     return "rectangle.fill.on.rectangle.fill"
            case .lighting:   return "lightbulb.fill"
            case .speaker:    return "speaker.wave.3.fill"
            case .camera:     return "camera.fill"
            case .truss:      return "square.3.layers.3d"
            case .rigging:    return "link"
            case .sfx:        return "flame.fill"
            case .control:    return "slider.horizontal.3"
            case .power:      return "bolt.fill"
            case .backline:   return "guitars.fill"
            case .table:      return "rectangle.fill"
            case .chair:      return "chair.lounge.fill"
            }
        }
    }

    enum Mounting: String, Codable, CaseIterable {
        /// Hung if above the hang height and the shape is a hangable fixture.
        case auto = "auto"
        case hung = "hung"
        case standing = "standing"

        /// User-facing name (French for now). `rawValue` is the stable persisted key: never change it.
        var displayName: String {
            switch self {
            case .auto:     return "Automatique"
            case .hung:     return "Suspendu"
            case .standing: return "Posé"
            }
        }
    }

    enum ElementColor: String, Codable, CaseIterable {
        case blue = "blue"
        case red = "red"
        case green = "green"
        case yellow = "yellow"
        case purple = "purple"
        case white = "white"
        case orange = "orange"

        /// User-facing name (French for now). `rawValue` is the stable persisted key: never change it.
        var displayName: String {
            switch self {
            case .blue:    return "Bleu"
            case .red:     return "Rouge"
            case .green:   return "Vert"
            case .yellow:  return "Jaune"
            case .purple:  return "Violet"
            case .white:   return "Blanc"
            case .orange:  return "Orange"
            }
        }

        var uiColor: UIColor {
            switch self {
            case .blue:   return .systemBlue
            case .red:    return .systemRed
            case .green:  return .systemGreen
            case .yellow: return .systemYellow
            case .purple: return .systemPurple
            case .white:  return .white
            case .orange: return .systemOrange
            }
        }

        var swiftUIColor: Color {
            switch self {
            case .blue:   return .blue
            case .red:    return .red
            case .green:  return .green
            case .yellow: return .yellow
            case .purple: return .purple
            case .white:  return .white
            case .orange: return .orange
            }
        }
    }
}

extension StageElement {
    /// Fields added after the first release are optional in the file, so
    /// older documents still decode. Declared in an extension to keep the
    /// memberwise initializer.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        type = try c.decode(ElementType.self, forKey: .type)
        position = try c.decode(SIMD3<Float>.self, forKey: .position)
        rotation = try c.decode(Float.self, forKey: .rotation)
        scale = try c.decode(Float.self, forKey: .scale)
        color = try c.decode(ElementColor.self, forKey: .color)
        isActive = try c.decode(Bool.self, forKey: .isActive)
        notes = try c.decode(String.self, forKey: .notes)
        productID = try c.decodeIfPresent(String.self, forKey: .productID)
        quantity = try c.decodeIfPresent(Int.self, forKey: .quantity) ?? 1
        isLocked = try c.decodeIfPresent(Bool.self, forKey: .isLocked) ?? false
        mounting = try c.decodeIfPresent(Mounting.self, forKey: .mounting) ?? .auto
    }
}

struct EventInfo: Codable {
    var name: String = "Nouvel Événement"
    var date: Date = Date()
    var venue: String = ""
    var capacity: Int = 0
    var notes: String = ""
}
