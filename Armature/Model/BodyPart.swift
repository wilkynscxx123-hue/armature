import Foundation

/// Left and right are the character's own, not the viewer's.
enum BodyPart: String, Codable, CaseIterable, Identifiable {
    case hair, head, face, eyebrows, eyes, mouth, neck, accessories
    case upperTorso, lowerTorso
    case leftUpperArm, leftForearm, leftHand, rightUpperArm, rightForearm, rightHand
    case leftUpperLeg, leftLowerLeg, leftFoot, rightUpperLeg, rightLowerLeg, rightFoot
    case clothing, other

    var id: String { rawValue }
    var title: String {
        rawValue.reduce(into: "") { $0 += $1.isUppercase ? " " + $1.lowercased() : String($1) }.capitalizedFirst
    }

    /// The part this one hangs from in the automatic rig.
    var parent: BodyPart? {
        switch self {
        case .hair, .face, .accessories: return .head
        case .eyebrows, .eyes, .mouth: return .face
        case .head: return .neck
        case .neck, .leftUpperArm, .rightUpperArm: return .upperTorso
        case .upperTorso, .leftUpperLeg, .rightUpperLeg, .clothing: return .lowerTorso
        case .leftForearm: return .leftUpperArm
        case .leftHand: return .leftForearm
        case .rightForearm: return .rightUpperArm
        case .rightHand: return .rightForearm
        case .leftLowerLeg: return .leftUpperLeg
        case .leftFoot: return .leftLowerLeg
        case .rightLowerLeg: return .rightUpperLeg
        case .rightFoot: return .rightLowerLeg
        case .lowerTorso, .other: return nil
        }
    }

    /// The joint a part turns around.
    var joint: Joint? {
        switch self {
        case .head, .hair, .face, .eyebrows, .eyes, .mouth, .accessories: return .head
        case .neck: return .neck
        case .upperTorso, .clothing: return .spine
        case .lowerTorso: return .root
        case .leftUpperArm: return .leftShoulder
        case .leftForearm: return .leftElbow
        case .leftHand: return .leftWrist
        case .rightUpperArm: return .rightShoulder
        case .rightForearm: return .rightElbow
        case .rightHand: return .rightWrist
        case .leftUpperLeg: return .leftHip
        case .leftLowerLeg: return .leftKnee
        case .leftFoot: return .leftAnkle
        case .rightUpperLeg: return .rightHip
        case .rightLowerLeg: return .rightKnee
        case .rightFoot: return .rightAnkle
        case .other: return nil
        }
    }

    /// Front parts first: the order the separated layers are stacked in.
    static let stacking: [BodyPart] = [
        .accessories, .hair, .eyebrows, .eyes, .mouth, .face, .head, .leftHand, .leftForearm, .leftUpperArm,
        .rightHand, .rightForearm, .rightUpperArm, .clothing, .neck, .upperTorso, .lowerTorso,
        .leftFoot, .leftLowerLeg, .leftUpperLeg, .rightFoot, .rightLowerLeg, .rightUpperLeg, .other,
    ]
}

enum Joint: String, Codable, CaseIterable, Identifiable {
    case head, neck, spine, root
    case leftShoulder, leftElbow, leftWrist, rightShoulder, rightElbow, rightWrist
    case leftHip, leftKnee, leftAnkle, rightHip, rightKnee, rightAnkle
    var id: String { rawValue }
}
