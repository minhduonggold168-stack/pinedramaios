import SceneKit
import UIKit

enum Studio3DPreset: String, CaseIterable, Identifiable {
    case voxelDay = "voxel_day"
    case voxelDramaticDusk = "voxel_dramatic_dusk"
    case bodycamDiagramNavy = "bodycam_diagram_navy"
    case noirClay = "noir_clay"
    case studioClean = "studio_clean"

    var id: String { rawValue }

    var titleVI: String {
        switch self {
        case .voxelDay: return "Voxel Ban ngày"
        case .voxelDramaticDusk: return "Voxel Hoàng hôn"
        case .bodycamDiagramNavy: return "Bodycam Navy"
        case .noirClay: return "Noir Clay"
        case .studioClean: return "Studio Sạch"
        }
    }

    var mandatoryBanner: String? {
        self == .bodycamDiagramNavy ? "ILLUSTRATION — NOT ACTUAL FOOTAGE" : nil
    }
}

/// Builds lightweight SceneKit/Metal scenes for all 5 presets plus Clay/Wireframe mode
/// tuned to stay comfortably within the iPhone 11 RAM/GPU budget.
enum Studio3DSceneBuilder {
    static func buildScene(preset: Studio3DPreset, clayMode: Bool, wireframe: Bool) -> SCNScene {
        let scene = SCNScene()

        let bg: UIColor
        let ambientColor: UIColor
        let keyColor: UIColor
        let floorColor: UIColor
        let primaryBlockColor: UIColor
        let secondaryBlockColor: UIColor

        switch preset {
        case .voxelDay:
            bg = UIColor(red: 0.45, green: 0.62, blue: 0.80, alpha: 1)
            ambientColor = UIColor(white: 0.58, alpha: 1)
            keyColor = UIColor(red: 1.0, green: 0.96, blue: 0.88, alpha: 1)
            floorColor = UIColor(red: 0.34, green: 0.48, blue: 0.30, alpha: 1)
            primaryBlockColor = UIColor(red: 0.65, green: 0.52, blue: 0.38, alpha: 1)
            secondaryBlockColor = UIColor(red: 0.95, green: 0.78, blue: 0.22, alpha: 1)
        case .voxelDramaticDusk:
            bg = UIColor(red: 0.14, green: 0.11, blue: 0.19, alpha: 1)
            ambientColor = UIColor(red: 0.28, green: 0.20, blue: 0.34, alpha: 1)
            keyColor = UIColor(red: 1.0, green: 0.58, blue: 0.30, alpha: 1)
            floorColor = UIColor(red: 0.20, green: 0.18, blue: 0.22, alpha: 1)
            primaryBlockColor = UIColor(red: 0.42, green: 0.36, blue: 0.34, alpha: 1)
            secondaryBlockColor = UIColor(red: 0.92, green: 0.68, blue: 0.24, alpha: 1)
        case .bodycamDiagramNavy:
            bg = UIColor(red: 0.05, green: 0.10, blue: 0.20, alpha: 1)
            ambientColor = UIColor(red: 0.24, green: 0.34, blue: 0.50, alpha: 1)
            keyColor = UIColor(red: 0.80, green: 0.90, blue: 1.0, alpha: 1)
            floorColor = UIColor(red: 0.09, green: 0.16, blue: 0.28, alpha: 1)
            primaryBlockColor = UIColor(red: 0.22, green: 0.42, blue: 0.68, alpha: 1)
            secondaryBlockColor = UIColor(red: 0.90, green: 0.68, blue: 0.22, alpha: 1)
        case .noirClay:
            bg = UIColor(white: 0.08, alpha: 1)
            ambientColor = UIColor(white: 0.22, alpha: 1)
            keyColor = UIColor(white: 0.95, alpha: 1)
            floorColor = UIColor(white: 0.16, alpha: 1)
            primaryBlockColor = UIColor(white: 0.62, alpha: 1)
            secondaryBlockColor = UIColor(white: 0.44, alpha: 1)
        case .studioClean:
            bg = UIColor(red: 0.13, green: 0.14, blue: 0.16, alpha: 1)
            ambientColor = UIColor(white: 0.48, alpha: 1)
            keyColor = UIColor(white: 1.0, alpha: 1)
            floorColor = UIColor(red: 0.20, green: 0.21, blue: 0.23, alpha: 1)
            primaryBlockColor = UIColor(red: 0.72, green: 0.74, blue: 0.78, alpha: 1)
            secondaryBlockColor = UIColor(red: 0.30, green: 0.52, blue: 0.76, alpha: 1)
        }

        scene.background.contents = bg

        let floor = SCNFloor()
        floor.reflectivity = 0.0
        floor.firstMaterial = material(color: clayMode ? UIColor(white: 0.52, alpha: 1) : floorColor, wireframe: wireframe)
        scene.rootNode.addChildNode(SCNNode(geometry: floor))

        let rigNode = SCNNode()
        scene.rootNode.addChildNode(rigNode)

        if preset == .voxelDay || preset == .voxelDramaticDusk {
            // Lightweight voxel miner figure + diamond pickaxe + gold ore block (<14 SCNBox nodes, zero textures).
            let skinColor = clayMode ? UIColor(white: 0.78, alpha: 1) : UIColor(red: 0.76, green: 0.56, blue: 0.42, alpha: 1)
            let shirtColor = clayMode ? UIColor(white: 0.62, alpha: 1) : UIColor(red: 0.12, green: 0.58, blue: 0.68, alpha: 1)
            let pantsColor = clayMode ? UIColor(white: 0.46, alpha: 1) : UIColor(red: 0.22, green: 0.28, blue: 0.58, alpha: 1)
            let woodColor = clayMode ? UIColor(white: 0.55, alpha: 1) : UIColor(red: 0.48, green: 0.32, blue: 0.18, alpha: 1)
            let diamondColor = clayMode ? UIColor(white: 0.88, alpha: 1) : UIColor(red: 0.25, green: 0.90, blue: 0.88, alpha: 1)
            let goldColor = clayMode ? UIColor(white: 0.80, alpha: 1) : secondaryBlockColor

            let miner = SCNNode()
            miner.position = SCNVector3(-0.7, 0, 0)
            rigNode.addChildNode(miner)

            miner.addChildNode(boxNode(w: 0.34, h: 0.75, l: 0.34, pos: SCNVector3(-0.18, 0.375, 0), color: pantsColor, wireframe: wireframe))
            miner.addChildNode(boxNode(w: 0.34, h: 0.75, l: 0.34, pos: SCNVector3(0.18, 0.375, 0), color: pantsColor, wireframe: wireframe))
            miner.addChildNode(boxNode(w: 0.72, h: 0.78, l: 0.38, pos: SCNVector3(0, 1.14, 0), color: shirtColor, wireframe: wireframe))
            miner.addChildNode(boxNode(w: 0.64, h: 0.64, l: 0.64, pos: SCNVector3(0, 1.86, 0), color: skinColor, wireframe: wireframe))
            miner.addChildNode(boxNode(w: 0.28, h: 0.72, l: 0.28, pos: SCNVector3(-0.52, 1.12, 0), color: skinColor, wireframe: wireframe))

            let pickArm = SCNNode()
            pickArm.position = SCNVector3(0.52, 1.42, 0.0)
            pickArm.eulerAngles = SCNVector3(-Float.pi / 3.4, 0, 0)
            miner.addChildNode(pickArm)
            pickArm.addChildNode(boxNode(w: 0.28, h: 0.72, l: 0.28, pos: SCNVector3(0, -0.32, 0), color: skinColor, wireframe: wireframe))
            pickArm.addChildNode(boxNode(w: 0.12, h: 0.92, l: 0.12, pos: SCNVector3(0, -0.62, 0.36), color: woodColor, wireframe: wireframe, euler: SCNVector3(Float.pi / 2.2, 0, 0)))
            pickArm.addChildNode(boxNode(w: 0.14, h: 0.18, l: 0.66, pos: SCNVector3(0, -0.66, 0.78), color: diamondColor, wireframe: wireframe))

            // Gold ore block + small stone block on voxel floor
            rigNode.addChildNode(boxNode(w: 1.05, h: 1.05, l: 1.05, pos: SCNVector3(1.15, 0.525, 0.2), color: goldColor, wireframe: wireframe, chamfer: 0.03))
            rigNode.addChildNode(boxNode(w: 0.95, h: 0.75, l: 0.95, pos: SCNVector3(1.85, 0.375, -0.95), color: clayMode ? UIColor(white: 0.58, alpha: 1) : primaryBlockColor, wireframe: wireframe, chamfer: 0.02))
            rigNode.addChildNode(boxNode(w: 0.65, h: 0.65, l: 0.65, pos: SCNVector3(-1.95, 0.325, -0.8), color: clayMode ? UIColor(white: 0.50, alpha: 1) : floorColor, wireframe: wireframe, chamfer: 0.02))

            let swing = SCNAction.sequence([
                SCNAction.rotateTo(x: -CGFloat.pi / 1.85, y: 0, z: 0, duration: 0.55),
                SCNAction.rotateTo(x: -CGFloat.pi / 4.2, y: 0, z: 0, duration: 0.45),
            ])
            pickArm.runAction(SCNAction.repeatForever(swing))
        } else {
            let mainBox = SCNBox(width: 2.2, height: 1.4, length: 1.4, chamferRadius: clayMode ? 0.02 : 0.06)
            mainBox.firstMaterial = material(color: clayMode ? UIColor(white: 0.74, alpha: 1) : primaryBlockColor, wireframe: wireframe)
            let mainNode = SCNNode(geometry: mainBox)
            mainNode.position = SCNVector3(0, 0.7, 0)
            rigNode.addChildNode(mainNode)

            let propBox = SCNBox(width: 0.8, height: 2.0, length: 0.8, chamferRadius: 0.04)
            propBox.firstMaterial = material(color: clayMode ? UIColor(white: 0.60, alpha: 1) : secondaryBlockColor, wireframe: wireframe)
            let propNode = SCNNode(geometry: propBox)
            propNode.position = SCNVector3(-2.1, 1.0, -0.6)
            rigNode.addChildNode(propNode)

            let markerSphere = SCNSphere(radius: 0.35)
            markerSphere.firstMaterial = material(color: clayMode ? UIColor(white: 0.85, alpha: 1) : secondaryBlockColor, wireframe: wireframe)
            let markerNode = SCNNode(geometry: markerSphere)
            markerNode.position = SCNVector3(1.8, 0.35, 1.0)
            rigNode.addChildNode(markerNode)

            let spin = SCNAction.repeatForever(SCNAction.rotateBy(x: 0, y: CGFloat.pi * 2, z: 0, duration: 16))
            mainNode.runAction(spin)
        }

        // Lighting rig
        let ambient = SCNNode()
        ambient.light = SCNLight()
        ambient.light?.type = .ambient
        ambient.light?.color = ambientColor
        scene.rootNode.addChildNode(ambient)

        let key = SCNNode()
        key.light = SCNLight()
        key.light?.type = .directional
        key.light?.color = keyColor
        key.light?.intensity = 900
        key.eulerAngles = SCNVector3(-Float.pi / 3, Float.pi / 4, 0)
        scene.rootNode.addChildNode(key)

        // Camera
        let camera = SCNNode()
        camera.camera = SCNCamera()
        camera.camera?.fieldOfView = 44
        camera.position = SCNVector3(4.8, 3.6, 5.8)
        camera.look(at: SCNVector3(0.2, 0.9, 0))
        scene.rootNode.addChildNode(camera)

        return scene
    }

    private static func boxNode(
        w: CGFloat,
        h: CGFloat,
        l: CGFloat,
        pos: SCNVector3,
        color: UIColor,
        wireframe: Bool,
        chamfer: CGFloat = 0.015,
        euler: SCNVector3 = SCNVector3(0, 0, 0)
    ) -> SCNNode {
        let geom = SCNBox(width: w, height: h, length: l, chamferRadius: chamfer)
        geom.firstMaterial = material(color: color, wireframe: wireframe)
        let node = SCNNode(geometry: geom)
        node.position = pos
        node.eulerAngles = euler
        return node
    }

    private static func material(color: UIColor, wireframe: Bool) -> SCNMaterial {
        let mat = SCNMaterial()
        mat.diffuse.contents = color
        mat.roughness.contents = 0.78
        mat.metalness.contents = 0.05
        mat.fillMode = wireframe ? .lines : .fill
        return mat
    }
}
