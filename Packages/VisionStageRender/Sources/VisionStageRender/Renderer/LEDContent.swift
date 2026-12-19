//  Content on parametric LED walls (card D1-02): an image or a looping video from the document's
//  resources, mapped across the wall's face (u along the columns, v up). The face is its own
//  entity with texture coordinates, so the wall's shared mesh does not change with its content.

import AVFoundation
import Foundation
import RealityKit
import VisionStageCore

/// A wall's looping, muted video.
@MainActor
final class LEDVideoPlayback {
    let player: AVQueuePlayer
    let looper: AVPlayerLooper

    init(url: URL) {
        let item = AVPlayerItem(url: url)
        player = AVQueuePlayer()
        player.isMuted = true
        looper = AVPlayerLooper(player: player, templateItem: item)
        player.play()
    }

    func stop() {
        looper.disableLooping()
        player.pause()
        player.removeAllItems()
    }
}

extension DocumentRenderer {
    /// Entity name of an LED wall's content face.
    public static let ledContentEntityName = "LEDContent"

    /// Sets where LED wall content comes from: the file URL of a document resource (by the name a
    /// wall stores, see ``LEDWallParameters/content``), nil when it is not available. Walls that
    /// show content are rebuilt.
    public func setResourceProvider(_ provider: ((String) -> URL?)?) {
        resourceURL = provider
        contentTextures = [:]
        reloadLEDContent()
    }

    /// Rebuilds the walls that show content (after a resource was added or replaced).
    public func reloadLEDContent() {
        guard let doc = document else { return }
        for r in records.values {
            guard let p = r.node.kind.parametric, let wall = LEDWallParameters(p, catalog: catalog), wall.content != nil else { continue }
            if let name = wall.content { contentTextures[name] = nil }
            buildContent(r, in: doc)
        }
    }

    /// The face entity of a wall's content, or nil when the wall has none or the file is not
    /// available. Videos play only for scene nodes (`nodeID`), not inside symbols.
    func ledContentEntity(_ wall: LEDWallParameters, nodeID: NodeID?) -> Entity? {
        guard let name = wall.content, let url = resourceURL?(name),
              let mesh = ParametricShapes.contentMesh(LEDWallLayout(wall).model.contentFaces) else { return nil }
        let material: any RealityKit.Material
        switch wall.contentKind ?? .image {
        case .image:
            let texture: TextureResource
            if let cached = contentTextures[name] {
                texture = cached
            } else {
                guard let loaded = try? TextureResource.load(contentsOf: url, withName: name) else { return nil }
                contentTextures[name] = loaded
                texture = loaded
            }
            var m = UnlitMaterial()
            m.color = .init(tint: .white, texture: .init(texture))
            material = m
        case .video:
            guard let nodeID else { return nil }
            contentVideos.removeValue(forKey: nodeID)?.stop()
            let playback = LEDVideoPlayback(url: url)
            contentVideos[nodeID] = playback
            material = VideoMaterial(avPlayer: playback.player)
        }
        let entity = ModelEntity(mesh: mesh, materials: [material])
        entity.name = Self.ledContentEntityName
        return entity
    }
}
