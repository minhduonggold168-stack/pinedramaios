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
        case .bodycamDiagramNavy: return "Sơ đồ Bodycam Navy"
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
            ambientColor = UIColor(white: 0.55, alpha: 1)
            keyColor = UIColor(red: 1.0, green: 0.96, blue: 0.88, alpha: 1)
            floorColor = UIColor(red: 0.34, green: 0.46, blue: 0.30, alpha: 1)
            primaryBlockColor = UIColor(red: 0.65, green: 0.52, blue: 0.38, alpha: 1)
            secondaryBlockColor = UIColor(red: 0.30, green: 0.56, blue: 0.36, alpha: 1)
        case .voxelDramaticDusk:
            bg = UIColor(red: 0.14, green: 0.11, blue: 0.19, alpha: 1)
            ambientColor = UIColor(red: 0.25, green: 0.18, blue: 0.30, alpha: 1)
            keyColor = UIColor(red: 1.0, green: 0.58, blue: 0.30, alpha: 1)
            floorColor = UIColor(red: 0.18, green: 0.17, blue: 0.20, alpha: 1)
            primaryBlockColor = UIColor(red: 0.42, green: 0.36, blue: 0.34, alpha: 1)
            secondaryBlockColor = UIColor(red: 0.72, green: 0.38, blue: 0.24, alpha: 1)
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

        // Diagram blocks / diorama subject
        let mainBox = SCNBox(width: 2.2, height: 1.4, length: 1.4, chamferRadius: clayMode ? 0.02 : 0.06)
        mainBox.firstMaterial = material(color: clayMode ? UIColor(white: 0.74, alpha: 1) : primaryBlockColor, wireframe: wireframe)
        let mainNode = SCNNode(geometry: mainBox)
        mainNode.position = SCNVector3(0, 0.7, 0)
        scene.rootNode.addChildNode(mainNode)

        let propBox = SCNBox(width: 0.8, height: 2.0, length: 0.8, chamferRadius: 0.04)
        propBox.firstMaterial = material(color: clayMode ? UIColor(white: 0.60, alpha: 1) : secondaryBlockColor, wireframe: wireframe)
        let propNode = SCNNode(geometry: propBox)
        propNode.position = SCNVector3(-2.1, 1.0, -0.6)
        scene.rootNode.addChildNode(propNode)

        let markerSphere = SCNSphere(radius: 0.35)
        markerSphere.firstMaterial = material(color: clayMode ? UIColor(white: 0.85, alpha: 1) : secondaryBlockColor, wireframe: wireframe)
        let markerNode = SCNNode(geometry: markerSphere)
        markerNode.position = SCNVector3(1.8, 0.35, 1.0)
        scene.rootNode.addChildNode(markerNode)

        // Subtle turntable rotation when not in wireframe
        let spin = SCNAction.repeatForever(SCNAction.rotateBy(x: 0, y: CGFloat.pi * 2, z: 0, duration: 16))
        mainNode.runAction(spin)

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
        camera.position = SCNVector3(5.2, 4.0, 6.2)
        camera.look(at: SCNVector3(0, 0.8, 0))
        scene.rootNode.addChildNode(camera)

        return scene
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
