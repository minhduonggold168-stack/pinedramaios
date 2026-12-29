import Foundation

/// Preset metadata sent to PineDesk PC for real 3D rendering (Blender headless / Sculta / PineVoxel).
/// Anti-Stub Law: local hardcoded placeholder SCNBox/SCNSphere generation has been permanently removed.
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
