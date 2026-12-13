import SwiftUI
import RealityKit
import Combine

/// Scene input stays out of persisted memorial data.
final class ParkControls: ObservableObject {
    var movement = SIMD2<Float>.zero
    var active = true
    var destination: SIMD3<Float>?
    @Published var selected: Int?
    @Published var nearest: Int?
    @Published var autoWalk = false
    @Published var petSitting = false
    @Published var petMessage: String?
    var petRequest = 0
    @Published var venue: TownPlace?
    @Published var nearbyPlace: TownPlace?
    var ballRequest = 0
    @Published var forest = false
    @Published var forestRequested = false
    @Published var forestDetail: String?
    @Published var forestNearby: String?
    @Published var resting = false
    var forestAction: String?
    var mapPosition = TownPlace.plaza.arrival
    var townPose: ParkPose?
    var forestPose: ParkPose?

}

struct ParkPose {
    var position: SIMD3<Float>
    var orientation: simd_quatf
    var yaw: Float
    var distance: Float
}
enum ForestLayout {
    static let entry = SIMD3<Float>(0,0,11)
    static let tree = SIMD3<Float>(0,0,-11)
    static let bench = SIMD3<Float>(6,0,0)
    static let photos: [SIMD3<Float>] = [[-8,0,-5],[-9,0,1],[-7,0,7]]
    static var trees: [SIMD3<Float>] {
        (0..<24).map { i in
            let angle = Float(i) * .pi * 2 / 24
            let radius: Float = i % 2 == 0 ? 13 : 15
            return [sin(angle)*radius,0,cos(angle)*radius]
        }.filter { !($0.z>10 && abs($0.x)<2) }
    }
    static func isWalkable(_ p: SIMD3<Float>) -> Bool {
        guard abs(p.x)<16.5 && abs(p.z)<16.5 else { return false }
        let onBridge = abs(p.z-2)<0.8 && abs(p.x)<5.4
        if p.x*p.x/20.25 + p.z*p.z/25 < 1 && !onBridge { return false }
        if simd_distance(p,tree)<1.2 { return false }
        if abs(p.x-6)<0.55 && abs(p.z)<1.1 { return false }
        if trees.contains(where:{simd_distance(p,$0)<0.65}) { return false }
        return !photos.contains { abs(p.x-$0.x)<0.8 && abs(p.z-$0.z)<0.45 }
    }
}

enum ParkLayout {
    static let count = 48
    static let fountainCenter = SIMD3<Float>(-4.7, 0, 18)
    static func position(_ index: Int) -> SIMD3<Float> {
        let column = index % 6
        let x = column < 3 ? Float(column) * 2.8 - 9 : Float(column - 3) * 2.8 + 3.4
        return [x, 0, Float(index / 6) * -3.0 + 6]
    }
    static func arrival(_ index:Int)->SIMD3<Float> { position(index)+[0,0,1.2] }
    static func plazaLampX(_ x: Float, at z: Float) -> Float {
        // Keep the view from the board's arrival point clear of the lamppost.
        x > 0 && z == 24.5 ? 7.2 : x
    }

    static func isWalkable(_ p: SIMD3<Float>) -> Bool {
        guard abs(p.x) < (p.z > 11 ? 19 : 12), p.z > -19, p.z < 29 else { return false }
        if TownPlace.allCases.filter({ $0 == .memories || $0 == .post }).contains(where: { abs(p.x - $0.center.x) < 3.4 && abs(p.z - $0.center.z) < 2.7 }) { return false }
        if simd_distance(p, TownPlace.plaza.center) < 1.95 { return false }
        if simd_distance(p, fountainCenter) < 1.95 { return false }
        let board = TownPlace.board.center
        if abs(p.x - board.x) < 1.7 && abs(p.z - board.z) < 0.6 { return false }
        for x:Float in [-4.7,4.7] {
            for z:Float in [13,20,26] { if abs(p.x-x)<0.95 && abs(p.z-z)<0.65 { return false } }
            if abs(p.x-x)<1.1 && abs(p.z-16)<0.6 { return false }
            for z: Float in [14.5, 24.5] {
                if abs(p.x - plazaLampX(x, at: z)) < 0.35 && abs(p.z - z) < 0.35 { return false }
            }
        }
        return !(0..<count).contains { index in
            let d = p - position(index)
            return abs(d.x) < 0.92 && abs(d.z) < 0.8
        }
    }
}

enum ParkAvatarStyle: String, CaseIterable {
    case christmas
    case classic
    case male
    case female

    var title: String {
        switch self {
        case .christmas: L("默认 · 圣诞装")
        case .classic: L("经典 · 绿衣短发")
        case .male: L("男生 · 蓝衣短发")
        case .female: L("女生 · 自然齐肩发")
        }
    }
}

struct MemorialParkScene: UIViewRepresentable {
    @AppStorage("parkAvatarStyle") private var avatarStyle: ParkAvatarStyle = .christmas
    @ObservedObject var controls: ParkControls
    let garden: MemorialGarden?
    let plots: [PublicMonument]
    var boardAvatars: [Data] = []
    var viewportSize: CGSize = .zero
    func makeCoordinator() -> Coordinator { Coordinator(controls, avatarStyle: avatarStyle) }
    func makeUIView(context: Context) -> ARView {
        let view = ARView(frame: .zero, cameraMode: .nonAR, automaticallyConfigureSession: false)
        view.renderOptions = [.disableMotionBlur, .disableDepthOfField, .disableCameraGrain]
        context.coordinator.updateViewport(viewportSize)
        context.coordinator.attach(view)
        context.coordinator.refresh(garden, plots: plots)
        context.coordinator.updateBoardAvatars(boardAvatars)
        return view
    }
    func updateUIView(_ view: ARView, context: Context) {
        context.coordinator.updateViewport(viewportSize)
        context.coordinator.updateAvatar(avatarStyle)
        context.coordinator.refresh(garden, plots: plots)
        context.coordinator.updateBoardAvatars(boardAvatars)
    }
    static func dismantleUIView(_ view: ARView, coordinator: Coordinator) {
        coordinator.savePose(); coordinator.subscription?.cancel(); coordinator.subscription = nil; coordinator.controls.movement = .zero
        view.scene.anchors.removeAll()
    }
    final class Coordinator: NSObject {
        let controls: ParkControls
        let forest: Bool
        var forestRoute = 0
        var forestCanopies:[Entity] = []
        weak var view: ARView?
        let root = AnchorEntity(world: .zero)
        let camera = PerspectiveCamera()
        let player = Entity()
        let monuments = Entity()
        let pet = Entity()
        let petTail = Entity()
        let affection = Entity()
        var petLegs:[Entity] = []
        var petSpecies = ""
        var lastPetRequest = 0
        let ball = Entity()
        var lastBallRequest = 0
        var fetchTime: Float = 0
        var fetchStart = SIMD3<Float>.zero
        var fetchTarget = SIMD3<Float>.zero
        var affectionTime:Float = 0
        var breadcrumbs:[SIMD3<Float>] = []
        var strollNorth = true
        let sunlight = DirectionalLight()
        var limbs: [Entity] = []
        var avatarStyle: ParkAvatarStyle
        var subscription: Cancellable?
        var yaw: Float = 0
        var distance: Float = 10.5
        private var viewportSize: CGSize = .zero
        var phase: Float = 0
        var signature = ""
        var nearestTick: Float = 0
        var waterDrops:[Entity] = []
        var fountainTime:Float = 0
        var fountainAccumulator:Float = 0
        let sharedSphere = MeshResource.generateSphere(radius:1)
        var boxMeshes:[SIMD3<Float>:MeshResource] = [:]
        var plazaLights:[PointLight] = []
        var lampGlow:[ModelEntity] = []
        private var boardAvatarSlots: [ModelEntity] = []
        private var renderedBoardAvatars: [Data]?
        init(_ controls: ParkControls, avatarStyle: ParkAvatarStyle) {
            self.controls = controls
            self.forest = controls.forest
            self.avatarStyle = avatarStyle
        }
        func attach(_ view: ARView) {
            self.view = view; view.scene.addAnchor(root)
            root.addChild(camera); root.addChild(monuments); root.addChild(player);root.addChild(pet);root.addChild(affection)
            view.environment.background = .color(UIColor(red: 0.85, green: 0.91, blue: 0.86, alpha: 1))
            view.environment.lighting.intensityExponent = 1
            let light = sunlight; light.light.intensity = 2800
            light.shadow = .init(maximumDistance: 40, depthBias: 2)
            light.look(at: .zero, from: [8,18,8], relativeTo: nil); root.addChild(light)
            if forest {
                buildForest()
                finishAttach(view)
                return
            }
            box(root, [0,-0.15,-3.5], [26,0.3,34], UIColor(red: 0.66, green: 0.75, blue: 0.52, alpha: 1))
            let path = UIColor(red: 0.91, green: 0.86, blue: 0.73, alpha: 1)
            box(root, [0,0.015,-3.5], [3.4,0.03,33], path)
            for row in 0..<9 { box(root, [0,0.02,7.5-Float(row)*3], [24,0.04,1.15], path) }
            // Repeated low-poly trees frame the park without remote asset loads.
            for side: Float in [-1,1] {
                for n in 0..<8 {
                    let x = side*12.3, z = 9-Float(n)*4
                    box(root, [x,0.8,z], [0.24,1.6,0.24], .brown)
                    sphere(root, [x,2.0,z], [0.85,1.2,0.85], UIColor(red: 0.39, green: 0.57, blue: 0.40, alpha: 1))
                }
            }
            // Rainbow arch at the park entrance.
            let colors: [UIColor] = [.systemPink,.systemOrange,.systemYellow,.systemGreen,.systemTeal]
            for (band, color) in colors.enumerated() {
                let radius = Float(2.0) + Float(band)*0.13
                for step in 0...30 {
                    let a = Float(step)/30 * .pi
                    sphere(root, [cos(a)*radius,1+sin(a)*radius,10], [0.09,0.11,0.09], color)
                }
                for side: Float in [-1,1] { box(root,[side*radius,0.5,10],[0.15,1,0.15],color) }
            }
            makeTown()
            buildForestPortal()
            finishAttach(view)
        }
        func finishAttach(_ view: ARView) {
            makePlayer(); player.position = forest ? ForestLayout.entry : TownPlace.plaza.arrival
            if !forest { faceCamera() }
            if let pose = forest ? controls.forestPose : controls.townPose {
                player.position=pose.position;player.orientation=pose.orientation;yaw=pose.yaw;distance=pose.distance
            }
            view.addGestureRecognizer(UIPanGestureRecognizer(target:self,action:#selector(pan(_:))))
            view.addGestureRecognizer(UIPinchGestureRecognizer(target:self,action:#selector(pinch(_:))))
            view.addGestureRecognizer(UITapGestureRecognizer(target:self,action:#selector(tap(_:))))
            view.accessibilityLabel = forest ? L("可以行走的回忆森林") : L("可以行走的三维纪念园")
            view.accessibilityIdentifier = forest ? "forestScene" : "parkScene"
            view.isAccessibilityElement = true
            subscription = view.scene.subscribe(to: SceneEvents.Update.self) { [weak self] event in self?.step(Float(event.deltaTime)) }
            updateCamera()
        }
        func refresh(_ garden: MemorialGarden?, plots: [PublicMonument]) {
            if forest {
                let species=garden?.species ?? ""
                if species != petSpecies { petSpecies=species;makePet(species);pet.position=player.position+[0.6,0,0.6] }
                pet.isEnabled = garden != nil
                let key = "\(garden?.name ?? "")|\(garden?.photos.map { $0.id + $0.caption }.joined() ?? "")"
                if key != signature { signature=key; refreshForestMemories(garden) }
                return
            }
            let key = plots.map { "\($0.index)|\($0.name)|\($0.photo.hashValue)|\($0.flowers ?? 0)|\($0.candles ?? 0)" }.joined(separator:",") + "|\(garden?.theme ?? "sage")|\(garden?.name ?? "")|\(garden?.photos.first?.id ?? "")|\(garden?.flowerCount ?? 0)|\(garden?.candleCount ?? 0)"
            let species=garden?.species ?? ""
            if species != petSpecies { petSpecies=species;makePet(species);pet.position=player.position+[0.6,0,0.6] }
            pet.isEnabled = garden != nil
            guard key != signature else { return }; signature = key
            let night = garden?.theme == "moon", sunset = garden?.theme == "sunset"
            view?.environment.background = .color(night ? UIColor(red:0.15,green:0.22,blue:0.3,alpha:1) : sunset ? UIColor(red:0.95,green:0.81,blue:0.71,alpha:1) : UIColor(red:0.85,green:0.91,blue:0.86,alpha:1))
            sunlight.light.intensity = night ? 1000 : 2800
            for light in plazaLights { light.light.intensity = night ? 450 : sunset ? 200 : 0 }
            for glow in lampGlow { glow.model?.materials = [UnlitMaterial(color: night || sunset ? UIColor(red:1,green:0.79,blue:0.42,alpha:1) : UIColor(red:1,green:0.95,blue:0.78,alpha:1))] }
            sunlight.light.color = sunset ? UIColor(red:1,green:0.78,blue:0.60,alpha:1) : .white
            for child in Array(monuments.children) { child.removeFromParent() }
            for index in 0..<ParkLayout.count {
                let stone = Entity(); stone.name = "plot-\(index)"; stone.position = ParkLayout.position(index); monuments.addChild(stone)
                box(stone,[0,0.07,0],[1.65,0.14,1.35],UIColor(red:0.89,green:0.85,blue:0.72,alpha:1))
                sphere(stone,[0,0.2,-0.1],[0.72,0.26,0.55],UIColor(red:0.53,green:0.66,blue:0.43,alpha:1))
                let cream = UIColor(red:0.95,green:0.92,blue:0.82,alpha:1)
                box(stone,[0,0.65,0],[0.86,0.95,0.36],cream)
                sphere(stone,[0,1.1,0],[0.43,0.4,0.18],cream)
                let monument = plots.first { $0.index == index }
                let own = monument?.isMine == true
                plaque(stone, title: monument?.name ?? String(format:L("%02d · 空位"),index+1), photo: monument?.memoryPhoto)
                if monument != nil {
                    for n in 0..<min((monument?.flowers ?? 0) + (own ? garden?.flowerCount ?? 0 : 0),6) {
                        let x = Float(n)*0.18-0.45
                        box(stone,[x,0.26,0.43],[0.025,0.26,0.025],.systemGreen)
                        sphere(stone,[x,0.41,0.43],[0.09,0.05,0.09],.white)
                    }
                    if (monument?.candles ?? 0) + (own ? garden?.candleCount ?? 0 : 0) > 0 {
                        box(stone,[0.6,0.25,0.4],[0.15,0.3,0.15],.white)
                        sphere(stone,[0.6,0.45,0.4],[0.05,0.1,0.05],.systemOrange)
                    }
                }
                stone.generateCollisionShapes(recursive:true)
            }
        }
        func plaque(_ parent: Entity, title: String, photo: MemoryPhoto?, contentMode: ContentMode = .fit) {
            let format = UIGraphicsImageRendererFormat(); format.scale = 1
            let image = UIGraphicsImageRenderer(size:CGSize(width:256,height:320),format:format).image { context in
                UIColor(red:0.96,green:0.94,blue:0.88,alpha:1).setFill(); context.fill(CGRect(x:0,y:0,width:256,height:320))
                if let data = photo?.imageData, let source = UIImage(data:data) {
                    let window = CGRect(x: 18, y: 20, width: 220, height: 220)
                    let widthScale = window.width / source.size.width
                    let heightScale = window.height / source.size.height
                    let scale = contentMode == .fill ? max(widthScale, heightScale) : min(widthScale, heightScale)
                    let size = CGSize(width: source.size.width * scale, height: source.size.height * scale)
                    context.cgContext.saveGState()
                    context.cgContext.clip(to: window)
                    source.draw(in: CGRect(x: window.midX - size.width / 2, y: window.midY - size.height / 2,
                                           width: size.width, height: size.height))
                    context.cgContext.restoreGState()
                } else {
                    let symbol = UIImage(systemName:"pawprint.fill")?.withTintColor(.init(red:0.50,green:0.59,blue:0.44,alpha:1),renderingMode:.alwaysOriginal)
                    symbol?.draw(in:CGRect(x:78,y:65,width:100,height:100))
                }
                let paragraph = NSMutableParagraphStyle(); paragraph.alignment = .center; paragraph.lineBreakMode = .byTruncatingTail
                (title as NSString).draw(in:CGRect(x:8,y:265,width:240,height:45),withAttributes:[.font:UIFont.systemFont(ofSize:24,weight:.medium),.foregroundColor:UIColor.darkGray,.paragraphStyle:paragraph])
            }
            let surface = ModelEntity(mesh:.generatePlane(width:0.65,height:0.81),materials:[UnlitMaterial(color:.white)])
            surface.position = [0,0.8,0.19]
            if let cg = image.cgImage, let texture = try? TextureResource.generate(from:cg,options:.init(semantic:.color)) {
                var material = UnlitMaterial(); material.color = .init(texture:.init(texture)); surface.model?.materials = [material]
            }
            parent.addChild(surface)
        }
        func updateAvatar(_ style: ParkAvatarStyle) {
            guard style != avatarStyle else { return }
            avatarStyle = style
            for child in Array(player.children) { child.removeFromParent() }
            limbs.removeAll()
            makePlayer()
        }
        func makePlayer() {
            if avatarStyle == .christmas {
                makeChristmasPlayer()
                return
            }
            let girl = avatarStyle == .female
            let skin = UIColor(red:0.92,green:0.75,blue:0.59,alpha:1)
            let hair = girl ? UIColor(red:0.35,green:0.22,blue:0.16,alpha:1) : UIColor(red:0.25,green:0.18,blue:0.14,alpha:1)
            let shirt = girl ? UIColor(red:0.96,green:0.58,blue:0.48,alpha:1) : avatarStyle == .male ? UIColor(red:0.40,green:0.53,blue:0.67,alpha:1) : UIColor(red:0.40,green:0.59,blue:0.51,alpha:1)
            sphere(player,[0,1.23,0],[0.34,0.35,0.32],skin)
            sphere(player,[0,1.40,0.02],[0.36,0.24,0.34],hair)
            box(player,[0,0.72,0],[0.48,0.55,0.32],shirt)
            if girl {
                // A continuous shoulder-length bob, with no braid, bun or ribbon.
                sphere(player,[0,1.23,0.13],[0.35,0.35,0.245],hair)
                sphere(player,[-0.10,1.44,-0.22],[0.23,0.10,0.115],hair)
                for side:Float in [-1,1] {
                    sphere(player,[side*0.29,1.20,0.015],[0.085,0.26,0.20],hair)
                    sphere(player,[side*0.20,1.15,-0.268],[0.055,0.025,0.018],.init(red:0.94,green:0.55,blue:0.48,alpha:1))
                }
            }
            for side: Float in [-1,1] {
                let leg = Entity(); leg.position = [side*0.14,0.48,0]; player.addChild(leg)
                if girl {
                    box(leg,[0,-0.07,0],[0.19,0.19,0.20],.init(red:0.43,green:0.59,blue:0.66,alpha:1))
                    sphere(leg,[0,-0.22,0],[0.07,0.13,0.075],skin)
                    box(leg,[0,-0.32,0],[0.15,0.10,0.16],.white)
                } else { box(leg,[0,-0.18,0],[0.18,0.35,0.19],.init(white:0.35,alpha:1)) }
                sphere(leg,[0,-0.39,-0.06],[0.12,0.10,0.19],.init(white:0.95,alpha:1))
                limbs.append(leg)
                let arm = Entity(); arm.position = [side*(girl ? 0.28 : 0.32),0.9,0]; player.addChild(arm)
                if girl {
                    // Slim short sleeves, a separate forearm and small rounded hand.
                    box(arm,[0,-0.055,0],[0.14,0.17,0.17],shirt)
                    sphere(arm,[0,-0.22,0],[0.055,0.13,0.06],skin)
                    sphere(arm,[0,-0.35,-0.005],[0.063,0.075,0.065],skin)
                } else { sphere(arm,[0,-0.2,0],[0.10,0.27,0.10],skin) }
                limbs.append(arm)
                sphere(player,[side*0.12,1.25,-0.29],[0.025,0.035,0.025],.black)
            }
        }
        private func makeChristmasPlayer() {
            let red = UIColor(red: 0.77, green: 0.16, blue: 0.23, alpha: 1)
            let fur = UIColor(red: 1, green: 0.96, blue: 0.86, alpha: 1)
            let leather = UIColor(red: 0.20, green: 0.15, blue: 0.15, alpha: 1)
            let gold = UIColor(red: 1, green: 0.73, blue: 0.32, alpha: 1)
            let skin = UIColor(red: 0.93, green: 0.75, blue: 0.60, alpha: 1)
            let hair = UIColor(red: 0.25, green: 0.18, blue: 0.14, alpha: 1)
            let blush = UIColor(red: 0.94, green: 0.56, blue: 0.53, alpha: 1)

            sphere(player, [0, 1.23, 0], [0.34, 0.35, 0.32], skin)
            sphere(player, [0, 1.40, 0.035], [0.355, 0.22, 0.335], hair)
            sphere(player, [-0.09, 1.43, -0.17], [0.23, 0.105, 0.16], hair)

            sphere(player, [0, 1.56, 0.025], [0.37, 0.083, 0.35], fur)
            let hat = Entity()
            hat.position = [0, 1.58, 0.025]
            hat.orientation = simd_quatf(angle: -0.23, axis: [0, 0, 1])
            player.addChild(hat)
            let cap = ModelEntity(mesh: cone(height: 0.48, radius: 0.305),
                                  materials: [SimpleMaterial(color: red, roughness: 0.85, isMetallic: false)])
            cap.position.y = 0.185
            cap.scale.z = 0.93
            hat.addChild(cap)
            sphere(hat, [0, 0.43, 0], [0.09, 0.085, 0.087], fur)

            box(player, [0, 0.73, 0], [0.48, 0.50, 0.33], red)
            sphere(player, [0, 0.983, 0], [0.235, 0.065, 0.163], fur)
            box(player, [0, 0.505, 0], [0.49, 0.083, 0.34], fur)
            box(player, [0, 0.76, -0.163], [0.063, 0.36, 0.036], fur)
            box(player, [0, 0.633, 0], [0.50, 0.093, 0.349], leather)
            box(player, [0, 0.633, -0.187], [0.139, 0.111, 0.041], gold)
            box(player, [0, 0.633, -0.211], [0.079, 0.051, 0.015], leather)
            for y: Float in [0.77, 0.88] {
                sphere(player, [0, y, -0.192], [0.024, 0.024, 0.015], gold)
            }

            for side: Float in [-1, 1] {
                let leg = Entity()
                leg.position = [side * 0.135, 0.46, 0]
                player.addChild(leg)
                box(leg, [0, -0.125, 0], [0.18, 0.25, 0.19], red)
                box(leg, [0, -0.24, 0], [0.19, 0.065, 0.20], fur)
                box(leg, [0, -0.33, 0], [0.19, 0.16, 0.19], leather)
                sphere(leg, [0, -0.39, -0.046], [0.112, 0.068, 0.158], leather)
                limbs.append(leg)

                let arm = Entity()
                arm.position = [side * 0.30, 0.92, 0]
                player.addChild(arm)
                box(arm, [0, -0.105, 0], [0.161, 0.30, 0.168], red)
                box(arm, [0, -0.248, 0], [0.166, 0.077, 0.171], fur)
                sphere(arm, [0, -0.315, -0.014], [0.077, 0.084, 0.075], leather)
                limbs.append(arm)

                sphere(player, [side * 0.116, 1.25, -0.295], [0.025, 0.034, 0.024], leather)
                sphere(player, [side * 0.197, 1.165, -0.25], [0.051, 0.021, 0.024], blush)
            }
        }

        func cone(height:Float,radius:Float)->MeshResource {
            var positions:[SIMD3<Float>]=[[0,height/2,0],[0,-height/2,0]]
            for i in 0..<12 { let a=Float(i)/12 * .pi*2;positions.append([cos(a)*radius,-height/2,sin(a)*radius]) }
            var indices:[UInt32]=[]
            for i in 0..<12 { let a=UInt32(i+2),b=UInt32((i+1)%12+2);indices += [0,b,a,1,a,b] }
            var descriptor=MeshDescriptor();descriptor.positions=MeshBuffers.Positions(positions);descriptor.primitives = .triangles(indices)
            return (try? MeshResource.generate(from:[descriptor])) ?? .generateSphere(radius:radius)
        }
        func makePet(_ species:String) {
            for child in Array(pet.children) { child.removeFromParent() };petLegs=[]
            for child in Array(petTail.children) { child.removeFromParent() }
            for child in Array(affection.children) { child.removeFromParent() }
            pet.name="companion"
            let dog=species=="dog"
            let fur=dog ? UIColor(red:0.77,green:0.57,blue:0.36,alpha:1):UIColor(red:0.9,green:0.82,blue:0.68,alpha:1)
            sphere(pet,[0,0.38,0.05],dog ? [0.27,0.24,0.40] : [0.21,0.22,0.32],fur)
            sphere(pet,[0,0.62,-0.25],dog ? [0.25,0.24,0.25] : [0.26,0.23,0.20],fur)
            sphere(pet,[0,0.53,-0.44],dog ? [0.15,0.11,0.16] : [0.13,0.08,0.07],.init(white:0.97,alpha:1))
            sphere(pet,[0,0.58,dog ? -0.59 : -0.51],[0.04,0.03,0.025],dog ? .darkGray : .systemPink)
            if !dog {
                for side:Float in [-1,1] {
                    for y:Float in [0.52,0.57] { box(pet,[side*0.20,y,-0.45],[0.18,0.009,0.009],.init(white:0.42,alpha:1)) }
                }
            }
            for side:Float in [-1,1] {
                sphere(pet,[side*0.105,0.66,-0.45],[0.032,0.044,0.022],.init(white:0.17,alpha:1))
                sphere(pet,[side*0.115,0.68,-0.469],[0.009,0.011,0.008],.white)
                if dog { sphere(pet,[side*0.25,0.66,-0.20],[0.09,0.23,0.13],fur.withAlphaComponent(1)) }
                else {
                    let ear=ModelEntity(mesh:cone(height:0.25,radius:0.115),materials:[SimpleMaterial(color:fur,roughness:0.9,isMetallic:false)])
                    ear.position=[side*0.17,0.88,-0.23];pet.addChild(ear)
                    sphere(pet,[side*0.17,0.85,-0.30],[0.045,0.065,0.015],.systemPink.withAlphaComponent(0.7))
                }
                for z:Float in [-0.17,0.26] {
                    let leg=Entity();leg.position=[side*0.15,0.3,z];pet.addChild(leg)
                    sphere(leg,[0,-0.14,0],[0.065,0.16,0.08],fur);petLegs.append(leg)
                }
            }
            // Pivot is inside the rump; overlapping segments stay attached while swaying.
            petTail.orientation = simd_quatf(angle:0,axis:[0,0,1])
            petTail.position = dog ? [0,0.45,0.35] : [0,0.42,0.27]
            pet.addChild(petTail)
            if dog {
                sphere(petTail,[0,0.17,0.1],[0.09,0.20,0.09],fur)
            } else {
                sphere(petTail,[0,0.045,0.025],[0.065,0.11,0.065],fur)
                sphere(petTail,[0,0.23,0.065],[0.05,0.22,0.05],fur)
                sphere(petTail,[0,0.43,0.04],[0.055,0.075,0.075],fur)
            }
            box(pet,[0,0.48,-0.22],[0.38,0.06,0.20],UIColor(red:0.37,green:0.57,blue:0.46,alpha:1))
            pet.generateCollisionShapes(recursive:true)
            // A small floating heart cluster appears only while being petted.
            for n in 0..<3 {
                let heart=Entity();heart.position=[Float(n-1)*0.22,Float(n%2)*0.18,0];affection.addChild(heart)
                let pink=UIColor(red:0.91,green:0.55,blue:0.57,alpha:1)
                sphere(heart,[-0.035,0.035,0],[0.055,0.06,0.025],pink);sphere(heart,[0.035,0.035,0],[0.055,0.06,0.025],pink)
                let tip=ModelEntity(mesh:cone(height:0.12,radius:0.08),materials:[UnlitMaterial(color:pink)])
                tip.orientation=simd_quatf(angle:.pi,axis:[0,0,1]);tip.position=[0,-0.015,0];heart.addChild(tip)
            }
            affection.isEnabled=false
        }
        func updatePet(_ dt:Float) {
            guard pet.isEnabled else { return }
            if lastBallRequest != controls.ballRequest {
                lastBallRequest = controls.ballRequest; controls.petSitting = false
                fetchStart = player.position; fetchTarget = TownPlace.meadow.arrival + [0,0,-3]
                fetchTime = 4; ball.position = fetchTarget + [0,0.2,0]; ball.isEnabled = true
                controls.petMessage = L("去追小球吧，我们在这里等你。")
            }
            if fetchTime > 0 {
                fetchTime = max(0, fetchTime-dt)
                let target = fetchTime > 2 ? fetchTarget : fetchStart + [0.6,0,0]
                let delta = target-pet.position
                if simd_length(delta)>0.08 {
                    pet.position += simd_normalize(delta)*min(simd_length(delta),dt*4)
                    pet.orientation = simd_quatf(angle:atan2(-delta.x,-delta.z),axis:[0,1,0])
                }
                for (i,leg) in petLegs.enumerated() { leg.orientation=simd_quatf(angle:sin(Float(CACurrentMediaTime())*12)*0.4*(i%2==0 ? 1:-1),axis:[1,0,0]) }
                if fetchTime < 2 { ball.position=pet.position+[0,0.3,-0.3] }
                if fetchTime == 0 { ball.isEnabled=false;breadcrumbs=[];controls.petMessage=L("它把小球带回来了，再陪它玩一次吧。") }
                return
            }
            if lastPetRequest != controls.petRequest {
                lastPetRequest=controls.petRequest
                if simd_distance(pet.position,player.position)<2.2 {
                    affectionTime=3;controls.petMessage=L("轻轻摸摸你，就像从前一样。")
                    UIImpactFeedbackGenerator(style:.soft).impactOccurred()
                } else { controls.petSitting=false;controls.petMessage=L("它正向你走来，再等等它。") }
            }
            let last=breadcrumbs.last ?? pet.position
            if simd_distance(last,player.position)>0.18 { breadcrumbs.append(player.position) }
            if breadcrumbs.count>400 { breadcrumbs.removeFirst(breadcrumbs.count-400) }
            var moving=false
            if !controls.petSitting && affectionTime<=0 && simd_distance(pet.position,player.position)>0.85, let target=breadcrumbs.first {
                let delta=target-pet.position
                if simd_length(delta)<0.15 { breadcrumbs.removeFirst() }
                else {
                    let velocity=simd_normalize(delta)*min(simd_length(delta),dt*3.1)
                    let next=pet.position+velocity
                    if walkable(next) { pet.position=next;moving=true }
                    else { breadcrumbs.removeFirst() }
                    pet.orientation=simd_quatf(angle:atan2(-delta.x,-delta.z),axis:[0,1,0])
                }
            }
            pet.scale=controls.petSitting ? [1,0.78,1]:[1,1,1]
            for (i,leg) in petLegs.enumerated() { leg.orientation=simd_quatf(angle:moving ? sin(Float(CACurrentMediaTime())*12)*0.4*(i==0 || i==3 ? 1:-1):0,axis:[1,0,0]) }
            petTail.orientation=simd_quatf(angle:sin(Float(CACurrentMediaTime())*7)*(affectionTime>0 ? 0.65:0.18),axis:[0,0,1])
            affectionTime=max(0,affectionTime-dt);affection.isEnabled=affectionTime>0
            affection.position=pet.position+[0,1.15+(3-affectionTime)*0.12,0]
            affection.orientation=camera.orientation
            if affectionTime==0 && controls.petMessage != nil && simd_distance(pet.position,player.position)<1.1 { controls.petMessage=nil }
        }
        func step(_ elapsed: Float) {
            guard controls.active else { return }
            let dt = min(elapsed,0.05)
            if forest { stepForest(dt); return }
            fountainTime += dt
            fountainAccumulator += dt
            let nearFountain=simd_distance(player.position, ParkLayout.fountainCenter) < 16
            let waterInterval:Float = ProcessInfo.processInfo.isLowPowerModeEnabled ? 1.0/20 : 1.0/30
            if nearFountain && !UIAccessibility.isReduceMotionEnabled && fountainAccumulator >= waterInterval {
                fountainAccumulator = 0
                for (i,drop) in waterDrops.enumerated() {
                    let t=(fountainTime*0.48+Float(i%4)/4).truncatingRemainder(dividingBy:1)
                    let a=Float(i/4)*Float.pi/4
                    let r:Float=0.12+1.35*t
                    drop.position=[cos(a)*r,1.85+2.5*t-3.9*t*t,sin(a)*r]
                }
            }
            if let destination = controls.destination {
                player.position = destination; controls.destination = nil;controls.autoWalk=false
                if simd_distance(destination,TownPlace.plaza.arrival)<0.1 { faceCamera() }
                pet.position=destination+[0.55,0,0.25];breadcrumbs=[];fetchTime=0;ball.isEnabled=false
            }
            let input = controls.movement
            let forward = SIMD3<Float>(-sin(yaw),0,-cos(yaw))
            let right = SIMD3<Float>(cos(yaw),0,-sin(yaw))
            var movement = right*input.x + forward * -input.y
            if simd_length(movement)>0.02 { controls.autoWalk=false }
            if controls.autoWalk && player.position.z > 11 {
                let target:SIMD3<Float> = strollNorth ? [11,0,14] : [11,0,24]
                let delta=target-player.position
                if simd_length(delta)<0.4 { strollNorth.toggle() }
                movement=simd_length(delta)>0.05 ? simd_normalize(delta)*0.55:.zero
            } else if controls.autoWalk {
                // First return along a clear aisle, then stroll along the central path.
                let rowZ = (round((player.position.z-7.5)/3)*3+7.5)
                let target:SIMD3<Float>
                if abs(player.position.x)>0.3 {
                    target=abs(player.position.z-rowZ)>0.08 ? [player.position.x,0,rowZ] : [0,0,rowZ]
                } else {
                    if player.position.z < -15 { strollNorth=false };if player.position.z > 7 { strollNorth=true }
                    target=[0,0,strollNorth ? -16:8]
                }
                let delta=target-player.position
                movement=simd_length(delta)>0.05 ? simd_normalize(delta)*0.55:.zero
            }
            if simd_length(movement) > 0.02 {
                let delta = movement*dt*2.6
                let px = player.position + [delta.x,0,0]
                if ParkLayout.isWalkable(px) { player.position = px }
                let pz = player.position + [0,0,delta.z]
                if ParkLayout.isWalkable(pz) { player.position = pz }
                player.orientation = simd_quatf(angle:atan2(-movement.x,-movement.z),axis:[0,1,0])
                phase += dt*9
            }
            for (index, limb) in limbs.enumerated() {
                let amplitude: Float = simd_length(movement) > 0.02 ? sin(phase)*0.45 : 0
                limb.orientation = simd_quatf(angle:amplitude * (index == 0 || index == 3 ? 1 : -1),axis:[1,0,0])
            }
            updatePet(dt)
            updateCamera()
            nearestTick += dt
            if nearestTick > 0.2 {
                nearestTick = 0
                let place = TownPlace.allCases.first { simd_distance(player.position,$0.arrival)<3 }
                if controls.nearbyPlace != place { controls.nearbyPlace=place }
                view?.accessibilityValue = String(format:L("位置 %.2f, %.2f"),player.position.x,player.position.z)
                let near = (0..<ParkLayout.count).min { simd_distance(player.position,ParkLayout.position($0)) < simd_distance(player.position,ParkLayout.position($1)) }
                let value = near.flatMap { simd_distance(player.position,ParkLayout.position($0)) < 2.5 ? $0 : nil }
                if controls.nearest != value { controls.nearest = value }
            }
        }
        // The model faces local -Z; the orbit camera sits on +Z at yaw zero.
        func faceCamera() {
            player.orientation = simd_quatf(angle:yaw + .pi,axis:[0,1,0])
        }
        func updateViewport(_ size: CGSize) {
            guard size != viewportSize else { return }
            viewportSize = size
            let aspect = size.height > 0 ? Float(size.width / size.height) : 0
            camera.camera.fieldOfViewInDegrees = 58 + min(13, max(0, (aspect - 0.9) * 14))
        }

        func updateCamera() {
            controls.mapPosition = player.position
            // Raise the entrance framing so the plaza centerpiece clears the top controls.
            let fromEntrance = simd_distance(player.position, TownPlace.plaza.arrival)
            let entranceWeight: Float = forest ? 0 : max(0, 1 - fromEntrance / 5) * max(0, cos(yaw))
            let target = player.position + [0, 0.9 + 1.6 * entranceWeight, 0]
            let eye=target+[sin(yaw)*distance,4.6,cos(yaw)*distance]
            camera.look(at:target,from:eye,relativeTo:nil)
            if forest {
                let ray=eye-target
                for tree in forestCanopies {
                    let center=tree.position+[0,2.7,0]
                    let t=max(0,min(1,simd_dot(center-target,ray)/simd_length_squared(ray)))
                    let visible=simd_distance(center,target+ray*t)>2.1
                    if tree.isEnabled != visible { tree.isEnabled=visible }
                }
            }
        }
        @objc func pan(_ gesture: UIPanGestureRecognizer) { let d=gesture.translation(in:view); yaw -= Float(d.x)*0.006; gesture.setTranslation(.zero,in:view); updateCamera() }
        @objc func pinch(_ gesture: UIPinchGestureRecognizer) { distance=max(4,min(11,distance/Float(gesture.scale))); gesture.scale=1; updateCamera() }
        @objc func tap(_ gesture: UITapGestureRecognizer) {
            var entity = view?.entity(at:gesture.location(in:view))
            while let current = entity {
                if current.name == "forest-portal" { controls.forestRequested=true; return }
                if current.name.hasPrefix("forest-") {
                    controls.movement = .zero; controls.autoWalk=false
                    activateForest(String(current.name.dropFirst(7))); return
                }
                if current.name.hasPrefix("town-"), let place=TownPlace(rawValue:String(current.name.dropFirst(5))) {
                    controls.movement = .zero; controls.autoWalk=false
                    controls.destination=place.arrival; controls.venue=place; return
                }
                if current.name == "companion" { controls.petRequest += 1;controls.autoWalk=false;controls.movement = .zero;return }
                if current.name.hasPrefix("plot-"), let index=Int(current.name.dropFirst(5)) { controls.movement = .zero; controls.selected=index; return }
                entity = current.parent
            }
        }
        func makeTown() {
            let cream=UIColor(red:0.94,green:0.90,blue:0.79,alpha:1)
            let green=UIColor(red:0.30,green:0.47,blue:0.39,alpha:1)
            box(root,[0,-0.16,19],[40,0.3,20],UIColor(red:0.67,green:0.77,blue:0.56,alpha:1))
            box(root,[0,0.02,19],[8,0.05,19],cream)
            box(root,[0,0.03,22],[32,0.06,3],cream)
            for place in TownPlace.allCases {
                let building=Entity(); building.name="town-"+place.rawValue; building.position=place.center;root.addChild(building)
                if place == .memories || place == .post {
                    let roof=place == .post ? UIColor(red:0.65,green:0.39,blue:0.32,alpha:1):green
                    box(building,[0,1.6,0],[6,3.2,4.6],cream)
                    box(building,[0,3.35,0],[6.6,0.35,5.2],roof)
                    let top=ModelEntity(mesh:cone(height:1.6,radius:4.3),materials:[SimpleMaterial(color:roof,roughness:0.9,isMetallic:false)])
                    top.position=[0,4.1,0];top.scale=[1,1,0.8];building.addChild(top)
                    box(building,[0,1.1,2.34],[1.3,2.2,0.1],green)
                    for x:Float in [-2,2] {
                        box(building,[x,1.75,2.34],[1.1,1.3,0.12],.white)
                        box(building,[x,1.75,2.42],[0.9,1.1,0.08],UIColor(red:0.61,green:0.78,blue:0.78,alpha:1))
                    }
                    box(building,[0,0.12,3],[3,0.24,1.2],.white)
                } else if place == .plaza {
                    makeChristmasTree(building)
                    let fountain = Entity()
                    fountain.name = building.name
                    fountain.position = ParkLayout.fountainCenter
                    fountain.components.set(CollisionComponent(shapes: [
                        ShapeResource.generateBox(size: [3.6, 2.5, 3.6]).offsetBy(translation: [0, 1.25, 0])
                    ]))
                    root.addChild(fountain)
                    makeFountain(fountain)
                } else if place == .board {
                    let wood = UIColor(red: 0.40, green: 0.27, blue: 0.19, alpha: 1)
                    for x: Float in [-1.48, 1.48] {
                        box(building, [x, 1.28, 0], [0.16, 2.56, 0.22], wood)
                    }
                    box(building, [0, 1.62, 0], [3.12, 1.8, 0.24], wood)
                    box(building, [0, 1.62, 0.14], [2.78, 1.45, 0.08], cream)
                    box(building, [0, 2.62, 0.03], [3.35, 0.2, 0.72], green)
                    for x: Float in [-0.83, 0, 0.83] {
                        let avatar = ModelEntity(mesh: .generatePlane(width: 0.72, height: 0.72))
                        avatar.position = [x, 1.39, 0.23]
                        avatar.isEnabled = false
                        building.addChild(avatar)
                        boardAvatarSlots.append(avatar)
                        sphere(building, [x, 1.84, 0.28], [0.075, 0.075, 0.075], green)
                    }
                } else {
                    for side:Float in [-1,1] {
                        box(building,[side*3,1.2,0],[0.25,2.4,0.25],.brown)
                        sphere(building,[side*3,3,0],[1.4,1.7,1.4],green)
                    }
                }
                let sign=ModelEntity(mesh:.generateText(place.title,extrusionDepth:0.015,font:.systemFont(ofSize:0.35,weight:.semibold)),materials:[SimpleMaterial(color:green,roughness:1,isMetallic:false)])
                let bounds=sign.visualBounds(relativeTo:nil)
                let fit=min(1,3.8/max(bounds.extents.x,0.01))
                sign.scale = SIMD3<Float>(repeating:fit)
                sign.position=[-bounds.center.x*fit,place == .memories || place == .post ? 2.7:0.8,place == .memories || place == .post ? 2.5:2]
                if place == .board {
                    let boardFit = min(fit, 2.5 / max(bounds.extents.x,0.01))
                    sign.scale = SIMD3<Float>(repeating: boardFit)
                    sign.position = [-bounds.center.x * boardFit, 1.94, 0.20]
                }
                if place != .plaza { building.addChild(sign) }
                // One simple hit target per destination; decorative water has no collision work.
                let size:SIMD3<Float> = place == .board ? [3.35,2.75,0.75] : (place == .memories || place == .post ? [6,3.5,5] : [3.6,2.5,3.6])
                building.components.set(CollisionComponent(shapes:[ShapeResource.generateBox(size:size).offsetBy(translation:[0,size.y/2,0])]))
            }
            decoratePlaza()
            for x:Float in [-4.7,4.7] {
                box(root,[x,0.55,16],[1.8,0.15,0.6],.brown)
                box(root,[x,0.9,15.75],[1.8,0.6,0.1],.brown)
                for dx:Float in [-0.65,0.65] { box(root,[x+dx,0.25,16],[0.12,0.5,0.5],green) }
            }
            sphere(ball,.zero,[0.22,0.22,0.22],.systemOrange);root.addChild(ball);ball.isEnabled=false
        }
        func updateBoardAvatars(_ avatars: [Data]) {
            guard !boardAvatarSlots.isEmpty, renderedBoardAvatars != avatars else { return }
            renderedBoardAvatars = avatars
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = false
            let renderer = UIGraphicsImageRenderer(size: CGSize(width: 160, height: 160), format: format)
            for (index, slot) in boardAvatarSlots.enumerated() {
                let photo = avatars.indices.contains(index) ? UIImage(data: avatars[index]) : nil
                let artwork = renderer.image { context in
                    let circle = CGRect(x: 2, y: 2, width: 156, height: 156)
                    UIBezierPath(ovalIn: circle).addClip()
                    if let photo {
                        let scale = max(circle.width / photo.size.width, circle.height / photo.size.height)
                        let size = CGSize(width: photo.size.width * scale, height: photo.size.height * scale)
                        photo.draw(in: CGRect(x: circle.midX - size.width / 2, y: circle.midY - size.height / 2,
                                              width: size.width, height: size.height))
                    } else {
                        UIColor(red: 0.89, green: 0.91, blue: 0.82, alpha: 1).setFill()
                        context.fill(circle)
                        let paw = UIImage(systemName: "pawprint.fill")?.withTintColor(
                            UIColor(red: 0.30, green: 0.47, blue: 0.39, alpha: 1), renderingMode: .alwaysOriginal)
                        paw?.draw(in: circle.insetBy(dx: 35, dy: 35))
                    }
                }
                if let image = artwork.cgImage,
                   let texture = try? TextureResource.generate(from: image, options: .init(semantic: .color)) {
                    var material = UnlitMaterial()
                    material.color = .init(texture: .init(texture))
                    material.blending = .transparent(opacity: .init(floatLiteral: 1))
                    material.opacityThreshold = 0.5
                    slot.model?.materials = [material]
                    slot.isEnabled = true
                } else {
                    slot.isEnabled = false
                }
            }
        }
        func ring(_ parent:Entity, radius:Float, y:Float, thickness:Float, height:Float, color:UIColor) {
            // A single indexed mesh replaces forty separate rounded-box entities.
            var positions:[SIMD3<Float>]=[]
            var indices:[UInt32]=[]
            let segments=48
            for i in 0...segments {
                let a=Float(i)*Float.pi*2/Float(segments)
                for (r,h) in [(radius-thickness/2,y-height/2),(radius+thickness/2,y-height/2),(radius+thickness/2,y+height/2),(radius-thickness/2,y+height/2)] {
                    positions.append([sin(a)*r,h,cos(a)*r])
                }
            }
            for i in 0..<segments { for side in 0..<4 {
                let a=UInt32(i*4+side),b=UInt32(i*4+(side+1)%4),c=b+4,d=a+4
                indices += [a,c,b,a,d,c]
            } }
            var descriptor=MeshDescriptor();descriptor.positions=MeshBuffers.Positions(positions);descriptor.primitives = .triangles(indices)
            guard let mesh=try? MeshResource.generate(from:[descriptor]) else { return }
            parent.addChild(ModelEntity(mesh:mesh,materials:[SimpleMaterial(color:color,roughness:0.65,isMetallic:false)]))
        }
        private func makeChristmasTree(_ parent: Entity) {
            let pine = [
                UIColor(red: 0.16, green: 0.37, blue: 0.27, alpha: 1),
                UIColor(red: 0.22, green: 0.46, blue: 0.33, alpha: 1),
                UIColor(red: 0.28, green: 0.51, blue: 0.37, alpha: 1)
            ]
            let gold = UIColor(red: 1, green: 0.75, blue: 0.34, alpha: 1)
            let cream = UIColor(red: 1, green: 0.88, blue: 0.61, alpha: 1)
            let rose = UIColor(red: 0.73, green: 0.30, blue: 0.35, alpha: 1)
            let blush = UIColor(red: 0.93, green: 0.57, blue: 0.59, alpha: 1)
            let teal = UIColor(red: 0.34, green: 0.66, blue: 0.60, alpha: 1)
            let ornamentColors = [rose, gold, blush, teal]
            let planter = UIColor(red: 0.52, green: 0.32, blue: 0.23, alpha: 1)

            func addMesh(_ vertices: [SIMD3<Float>], _ indices: [UInt32], material: any RealityKit.Material) {
                var descriptor = MeshDescriptor()
                descriptor.positions = MeshBuffers.Positions(vertices)
                descriptor.primitives = .triangles(indices)
                if let mesh = try? MeshResource.generate(from: [descriptor]) {
                    parent.addChild(ModelEntity(mesh: mesh, materials: [material]))
                }
            }

            sphere(parent, [0, 0.13, 0], [0.69, 0.16, 0.69], planter)
            ring(parent, radius: 0.58, y: 0.26, thickness: 0.20, height: 0.25, color: planter)
            ring(parent, radius: 0.60, y: 0.39, thickness: 0.20, height: 0.09, color: gold)
            box(parent, [0, 0.61, 0], [0.38, 0.62, 0.38], planter)

            let segments = 32
            let fullTurn = Float.pi * 2
            var ribbonVertices: [SIMD3<Float>] = []
            var ribbonIndices: [UInt32] = []
            var bulbVertices: [SIMD3<Float>] = []
            var bulbIndices: [UInt32] = []
            for tier in 0..<6 {
                let base = 0.74 + Float(tier) * 0.57
                let radius = 1.58 - Float(tier) * 0.238
                let height = 1.23 - Float(tier) * 0.042
                let offset = Float(tier) * 0.36
                let profile: [(radius: Float, height: Float)] = [
                    (0.55, 0), (1, 0.07), (0.92, 0.24), (0.61, 0.55), (0.28, 0.81), (0.015, 1)
                ]
                var vertices: [SIMD3<Float>] = []
                var indices: [UInt32] = []
                for point in profile {
                    for step in 0..<segments {
                        let angle = Float(step) * fullTurn / Float(segments)
                        let scallop = cos(angle * 8 + offset * 8)
                        let r = radius * point.radius * (1 + 0.065 * scallop)
                        let y = base + point.height * height - 0.068 * scallop * point.radius
                        vertices.append([sin(angle) * r, y, cos(angle) * r])
                    }
                }
                for ringIndex in 0..<(profile.count - 1) {
                    for step in 0..<segments {
                        let a = UInt32(ringIndex * segments + step)
                        let b = UInt32(ringIndex * segments + (step + 1) % segments)
                        let c = b + UInt32(segments)
                        let d = a + UInt32(segments)
                        indices += [a, b, c, a, c, d]
                    }
                }
                // Close the underside so the layered silhouette holds at eye level.
                let bottom = UInt32(vertices.count)
                vertices.append([0, base, 0])
                for step in 0..<segments {
                    indices += [bottom, UInt32((step + 1) % segments), UInt32(step)]
                }
                addMesh(vertices, indices, material: SimpleMaterial(color: pine[tier % pine.count], roughness: 0.9, isMetallic: false))

                let start = UInt32(ribbonVertices.count)
                for step in 0...segments {
                    let angle = Float(step) * fullTurn / Float(segments)
                    let sway = cos(angle * 3 + offset)
                    let y = base + 0.23 + 0.105 * sway
                    let scallop = 1 + 0.065 * cos(angle * 8 + offset * 8)
                    let r = radius * (0.98 - 0.075 * sway) * scallop + 0.055
                    let halfWidth: Float = tier == 5 ? 0.036 : 0.065
                    ribbonVertices.append([sin(angle) * (r + 0.025), y - halfWidth, cos(angle) * (r + 0.025)])
                    ribbonVertices.append([sin(angle) * (r - 0.025), y + halfWidth, cos(angle) * (r - 0.025)])
                    if step < segments {
                        let a = start + UInt32(step * 2)
                        ribbonIndices += [a, a + 2, a + 3, a, a + 3, a + 1]
                    }
                }

                let decorationCount = max(4, 10 - tier)
                for index in 0..<decorationCount {
                    let angle = Float(index) * fullTurn / Float(decorationCount) + offset
                    let radial = SIMD3<Float>(sin(angle), 0, cos(angle))
                    let bulb = radial * (radius * 0.82 + 0.09) + [0, base + 0.42, 0]
                    let size: Float = tier > 3 ? 0.039 : 0.054
                    let first = UInt32(bulbVertices.count)
                    for axis: SIMD3<Float> in [[0, 1, 0], [0, -1, 0], [0, 0, 1], [1, 0, 0], [0, 0, -1], [-1, 0, 0]] {
                        bulbVertices.append(bulb + axis * size)
                    }
                    for side in 0..<4 {
                        let a = first + UInt32(side + 2)
                        let b = first + UInt32((side + 1) % 4 + 2)
                        bulbIndices += [first, a, b, first + 1, b, a]
                    }

                    if index.isMultiple(of: 2) {
                        let ballAngle = angle + 0.22
                        let position = SIMD3<Float>(sin(ballAngle), 0, cos(ballAngle)) * (radius * 0.99 + 0.06) + [0, base + 0.12, 0]
                        let size = 0.123 - Float(tier) * 0.009
                        sphere(parent, position, [size, size, size], ornamentColors[(index / 2 + tier) % ornamentColors.count])
                        box(parent, position + [0, size, 0], [size * 0.57, size * 0.42, size * 0.57], gold)
                    }
                }
            }
            addMesh(ribbonVertices, ribbonIndices, material: SimpleMaterial(color: cream, roughness: 0.55, isMetallic: false))
            addMesh(bulbVertices, bulbIndices, material: UnlitMaterial(color: UIColor(red: 1, green: 0.90, blue: 0.64, alpha: 1)))

            // Beveled star with a bright central ridge on each face.
            let starY: Float = 5.02
            var starVertices: [SIMD3<Float>] = [[0, starY, 0.14], [0, starY, -0.14]]
            var starIndices: [UInt32] = []
            for point in 0..<10 {
                let angle = Float(point) * fullTurn / 10
                let radius: Float = point.isMultiple(of: 2) ? 0.47 : 0.21
                starVertices.append([-sin(angle) * radius, starY + cos(angle) * radius, 0])
                let a = UInt32(point + 2)
                let b = UInt32((point + 1) % 10 + 2)
                starIndices += [0, a, b, 1, b, a]
            }
            box(parent, [0, 4.67, 0], [0.07, 0.40, 0.07], gold)
            addMesh(starVertices, starIndices, material: SimpleMaterial(color: gold, roughness: 0.42, isMetallic: true))

            for (index, angle) in [Float(0.3), 0.79, 1.65, 2.6, 3.52, 4.85, 5.68].enumerated() {
                let gift = Entity()
                let distance: Float = index.isMultiple(of: 2) ? 1.12 : 1.47
                gift.position = [sin(angle) * distance, 0.06, cos(angle) * distance]
                gift.orientation = simd_quatf(angle: angle + 0.32, axis: [0, 1, 0])
                parent.addChild(gift)
                let w: Float = index.isMultiple(of: 2) ? 0.49 : 0.36
                let h: Float = index.isMultiple(of: 2) ? 0.34 : 0.26
                box(gift, [0, h / 2, 0], [w, h, w * 0.86], ornamentColors[index % ornamentColors.count])
                box(gift, [0, h, 0], [w * 1.07, 0.075, w * 0.93], ornamentColors[index % ornamentColors.count])
                box(gift, [0, h + 0.042, 0], [w * 1.07, 0.013, 0.07], cream)
                box(gift, [0, h + 0.044, 0], [0.07, 0.013, w * 0.93], cream)
                for side: Float in [-1, 1] {
                    sphere(gift, [side * 0.058, h + 0.073, 0], [0.061, 0.031, 0.038], gold)
                }
            }
        }

        func makeFountain(_ parent:Entity) {
            let stone=UIColor(red:0.84,green:0.81,blue:0.70,alpha:1)
            let trim=UIColor(red:0.96,green:0.92,blue:0.81,alpha:1)
            sphere(parent,[0,0.09,0],[1.78,0.12,1.78],stone)
            ring(parent,radius:1.63,y:0.3,thickness:0.22,height:0.42,color:trim)
            let water=ModelEntity(mesh:.generateSphere(radius:1),materials:[SimpleMaterial(color:UIColor(red:0.32,green:0.65,blue:0.65,alpha:1),roughness:0.25,isMetallic:false)])
            water.scale=[1.51,0.025,1.51];water.position=[0,0.30,0];parent.addChild(water)
            sphere(parent,[0,0.55,0],[0.42,0.35,0.42],stone)
            box(parent,[0,1,0],[0.23,1.1,0.23],trim)
            sphere(parent,[0,1.42,0],[0.72,0.10,0.72],stone)
            ring(parent,radius:0.65,y:1.48,thickness:0.10,height:0.15,color:trim)
            sphere(parent,[0,1.55,0],[0.58,0.025,0.58],UIColor(red:0.43,green:0.76,blue:0.75,alpha:1))
            sphere(parent,[0,1.75,0],[0.12,0.23,0.12],trim)
            // Reuse mesh/material for 32 droplets, updated at 30 Hz only near the fountain.
            let mesh=sharedSphere
            let material=SimpleMaterial(color:UIColor(red:0.65,green:0.88,blue:0.89,alpha:1),roughness:0.25,isMetallic:false)
            for i in 0..<32 {
                let drop=ModelEntity(mesh:mesh,materials:[material]);drop.position=[0,1.85,0];drop.scale=[0.035,0.07,0.035]
                parent.addChild(drop);waterDrops.append(drop)
                if UIAccessibility.isReduceMotionEnabled { let a=Float(i/4)*Float.pi/4,t=Float(i%4)/4;drop.position=[cos(a)*(0.12+1.35*t),1.85+2.5*t-3.9*t*t,sin(a)*(0.12+1.35*t)] }
            }
            ring(parent,radius:1.05,y:0.335,thickness:0.018,height:0.012,color:UIColor(red:0.70,green:0.86,blue:0.81,alpha:1))
            ring(parent,radius:0.8,y:0.335,thickness:0.012,height:0.012,color:UIColor(red:0.70,green:0.86,blue:0.81,alpha:1))
        }
        func decoratePlaza() {
            let stone=UIColor(red:0.79,green:0.76,blue:0.66,alpha:1)
            let green=UIColor(red:0.30,green:0.46,blue:0.34,alpha:1)
            let paving=Entity();paving.position=[0,0,18];root.addChild(paving)
            ring(paving,radius:2.5,y:0.055,thickness:0.12,height:0.025,color:stone)
            ring(paving,radius:3.6,y:0.055,thickness:0.14,height:0.025,color:stone)
            for x in -3...3 {
                box(root,[Float(x),0.055,19.5],[0.012,0.008,16],stone)
            }
            for x:Float in [-4.7,4.7] {
                for z:Float in [13,20,26] {
                    box(root,[x,0.18,z],[1.55,0.36,0.95],stone)
                    box(root,[x,0.38,z],[1.35,0.08,0.76],green)
                    for n in 0..<7 {
                        let px=x-0.53+Float(n%4)*0.34,pz=z-0.21+Float(n/4)*0.4
                        box(root,[px,0.56,pz],[0.035,0.36,0.035],green)
                        sphere(root,[px,0.76,pz],[0.14,0.08,0.14],n%2==0 ? UIColor(red:0.89,green:0.66,blue:0.62,alpha:1):UIColor(red:0.97,green:0.88,blue:0.65,alpha:1))
                        sphere(root,[px,0.81,pz],[0.05,0.025,0.05],.white)
                    }
                }
                for z:Float in [14.5,24.5] {
                    let lampX = ParkLayout.plazaLampX(x, at: z)
                    box(root,[lampX,1.35,z],[0.09,2.7,0.09],green)
                    box(root,[lampX,0.1,z],[0.42,0.2,0.42],stone)
                    let glow=ModelEntity(mesh:.generateBox(size:[0.32,0.48,0.32],cornerRadius:0.08),materials:[UnlitMaterial(color:.white)])
                    glow.position=[lampX,2.75,z];root.addChild(glow);lampGlow.append(glow)
                    box(root,[lampX,3.03,z],[0.48,0.09,0.48],green)
                    box(root,[lampX,2.49,z],[0.44,0.07,0.44],green)
                    if z == 24.5 {
                        let light=PointLight();light.position=[lampX,2.6,z];light.light.color=UIColor(red:1,green:0.79,blue:0.48,alpha:1);light.light.attenuationRadius=8;light.light.intensity=0
                        root.addChild(light);plazaLights.append(light)
                    }
                }
            }
        }
        func savePose() {
            let pose=ParkPose(position:controls.resting && forest ? [7.3,0,0] : player.position,orientation:player.orientation,yaw:yaw,distance:distance)
            if forest { controls.forestPose=pose } else { controls.townPose=pose }
        }
        func walkable(_ p:SIMD3<Float>) -> Bool { forest ? ForestLayout.isWalkable(p) : ParkLayout.isWalkable(p) }
        func forestSign(_ parent:Entity,_ title:String,_ position:SIMD3<Float>,size:Float=0.24) {
            let mesh=MeshResource.generateText(title,extrusionDepth:0.002,font:.systemFont(ofSize:CGFloat(size),weight:.medium))
            let sign=ModelEntity(mesh:mesh,materials:[SimpleMaterial(color:UIColor(red:0.28,green:0.38,blue:0.28,alpha:1),roughness:1,isMetallic:false)])
            let bounds=sign.visualBounds(relativeTo:nil)
            let fit=min(1,2.8/max(bounds.extents.x,0.01))
            sign.scale = SIMD3<Float>(repeating:fit)
            sign.position=position+[-bounds.center.x*fit,0,0];parent.addChild(sign)
        }
        func forestHit(_ entity:Entity,_ size:SIMD3<Float>) {
            entity.components.set(CollisionComponent(shapes:[.generateBox(size:size).offsetBy(translation:[0,size.y/2,0])]))
        }
        func buildForestPortal() {
            let portal=Entity();portal.name="forest-portal";portal.position=[15,0,25];root.addChild(portal)
            let timber=UIColor(red:0.39,green:0.27,blue:0.18,alpha:1)
            let cream=UIColor(red:0.96,green:0.88,blue:0.67,alpha:1)
            let gold=UIColor(red:0.88,green:0.63,blue:0.25,alpha:1)
            let rust=UIColor(red:0.74,green:0.40,blue:0.22,alpha:1)
            // A static woodland gateway, distinct from the open green companion meadow.
            box(portal,[0,0.04,0],[6.2,0.06,4.7],UIColor(red:0.63,green:0.53,blue:0.36,alpha:1))
            box(portal,[0,0.08,0.7],[2.6,0.04,4.8],cream)
            for x:Float in [-1.55,1.55] {
                box(portal,[x,1.25,0],[0.28,2.5,0.32],timber)
                box(portal,[x,0.16,0],[0.52,0.32,0.56],UIColor(red:0.59,green:0.57,blue:0.49,alpha:1))
            }
            // Nine joined wooden segments form the arch without particles or lights.
            for i in 0..<9 {
                let angle=(Float(i)+0.5) * .pi/9
                let beam=ModelEntity(mesh:.generateBox(size:[0.62,0.24,0.36]),materials:[SimpleMaterial(color:timber,roughness:1,isMetallic:false)])
                beam.position=[cos(angle)*1.55,2.5+sin(angle)*1.55,0]
                beam.orientation=simd_quatf(angle:angle + .pi/2,axis:[0,0,1])
                portal.addChild(beam)
            }
            box(portal,[0,3.02,0.12],[2.8,0.67,0.19],timber)
            box(portal,[0,3.02,0.23],[2.63,0.51,0.04],cream)
            forestSign(portal,L("回忆森林"),[0,2.90,0.27],size:0.37)
            for side:Float in [-1,1] {
                let x=side*2.45
                box(portal,[x,1.15,-0.8],[0.25,2.3,0.25],timber)
                sphere(portal,[x,2.85,-0.8],[0.85,1.15,0.85],side<0 ? gold:rust)
                sphere(portal,[x-side*0.3,2.5,-0.45],[0.6,0.65,0.6],gold)
                // Short rustic fences frame the path, leaving the doorway open.
                for z:Float in [0.4,1.6] { box(portal,[side*2.15,0.45,z],[0.13,0.9,0.13],timber) }
                box(portal,[side*2.15,0.65,1],[0.10,0.13,1.4],timber)
                for i in 0..<4 {
                    sphere(portal,[side*(1.55+Float(i%2)*0.3),0.10,Float(i)*0.65-0.5],[0.22,0.025,0.12],i%2==0 ? gold:rust)
                }
            }
            box(portal,[0,0.11,1.9],[2.35,0.035,0.65],UIColor(red:0.83,green:0.73,blue:0.54,alpha:1))
            // The whole landmark remains tappable, including its sign and trees.
            forestHit(portal,[6.2,4.2,4.7])
        }
        func buildForest() {
            view?.environment.background = .color(UIColor(red:0.89,green:0.83,blue:0.72,alpha:1))
            sunlight.light.intensity=2200;sunlight.light.color=UIColor(red:1,green:0.94,blue:0.79,alpha:1)
            sunlight.shadow = .init(maximumDistance:25,depthBias:2)
            let grass=UIColor(red:0.59,green:0.51,blue:0.36,alpha:1)
            let sand=UIColor(red:0.85,green:0.75,blue:0.57,alpha:1)
            let wood=UIColor(red:0.56,green:0.39,blue:0.25,alpha:1)
            box(root,[0,-0.18,0],[36,0.35,36],grass)
            ring(root,radius:8,y:0.025,thickness:3,height:0.035,color:sand)
            box(root,[0,0.03,-10],[2.6,0.04,4],sand)
            box(root,[0,0.03,11],[3,0.04,6],sand)
            let lake=ModelEntity(mesh:.generateSphere(radius:1),materials:[SimpleMaterial(color:UIColor(red:0.28,green:0.46,blue:0.46,alpha:1),roughness:0.32,isMetallic:false)])
            lake.position=[0,0.025,0];lake.scale=[4.5,0.04,5];root.addChild(lake)
            for radius:Float in [1.5,2.3,3.2] { ring(root,radius:radius,y:0.07,thickness:0.025,height:0.008,color:UIColor(red:0.65,green:0.81,blue:0.73,alpha:1)) }
            // A single deck across the shallow lake; no particle or reflection pass.
            box(root,[0,0.10,2],[10.8,0.18,1.8],wood)
            for x in -5...5 { box(root,[Float(x),0.20,2],[0.025,0.01,1.8],sand) }
            for z:Float in [1.05,2.95] {
                box(root,[0,0.85,z],[10.4,0.09,0.09],wood)
                for x:Float in [-5,-2.5,0,2.5,5] { box(root,[x,0.48,z],[0.09,0.85,0.09],wood) }
            }
            for (i,p) in ForestLayout.trees.enumerated() {
                let tree=Entity();tree.position=p;root.addChild(tree);forestCanopies.append(tree)
                box(tree,[0,1.15,0],[0.38,2.3,0.38],wood)
                let autumn:[UIColor] = [.init(red:0.80,green:0.49,blue:0.23,alpha:1), .init(red:0.89,green:0.68,blue:0.28,alpha:1), .init(red:0.64,green:0.38,blue:0.26,alpha:1)]
                let leaf=autumn[i % autumn.count]
                sphere(tree,[0,3.25,0],[1.6,1.25,1.35],leaf)
                sphere(tree,[0.75,2.8,0.25],[1.0,0.85,1.0],leaf)
            }
            // Static leaf clusters and shoreline stones replace the meadow's flowers.
            for i in 0..<36 {
                let a=Float(i)*2 * .pi/36
                let r:Float = i % 3 == 0 ? 9.8 : (i % 3 == 1 ? 6.8 : 11)
                sphere(root,[sin(a)*r,0.065,cos(a)*r],[0.32,0.035,0.17],
                       i % 2 == 0 ? UIColor(red:0.77,green:0.45,blue:0.19,alpha:1) : UIColor(red:0.93,green:0.70,blue:0.30,alpha:1))
            }
            for i in 0..<12 {
                let a=Float(i)*2 * .pi/12
                let p=SIMD3<Float>(sin(a)*4.65,0.12,cos(a)*5.15)
                if abs(p.z-2)>1.1 {
                    sphere(root,p,[0.38,0.22,0.30],UIColor(red:0.57,green:0.56,blue:0.50,alpha:1))
                }
            }
            let bench=Entity();bench.name="forest-bench";bench.position=ForestLayout.bench;bench.orientation=simd_quatf(angle:-.pi/2,axis:[0,1,0]);root.addChild(bench)
            box(bench,[0,0.55,0],[2,0.15,0.65],wood)
            box(bench,[0,1,-0.28],[2,0.7,0.12],wood)
            for x:Float in [-0.75,0.75] { box(bench,[x,0.25,0],[0.12,0.5,0.5],wood) }
            forestHit(bench,[2.2,1.5,0.9])
            let exit=Entity();exit.name="forest-exit";exit.position=[1.8,0,11.5];root.addChild(exit)
            // Seat the post behind the board so their overlapping faces never share a plane.
            box(exit,[0,0.65,-0.07],[0.12,1.3,0.12],wood)
            box(exit,[0,1.35,0],[2.2,0.65,0.12],sand)
            forestSign(exit,L("返回广场"),[0,1.25,0.09]);forestHit(exit,[2.3,1.8,0.4])
        }
        func refreshForestMemories(_ garden:MemorialGarden?) {
            for child in Array(monuments.children) { child.removeFromParent() }
            let tree=Entity();tree.name="forest-tree";tree.position=ForestLayout.tree;monuments.addChild(tree)
            let wood=UIColor(red:0.55,green:0.39,blue:0.26,alpha:1)
            box(tree,[0,1.2,0],[0.7,2.4,0.7],wood)
            sphere(tree,[0,3.1,0],[2.4,1.7,2.0],UIColor(red:0.93,green:0.70,blue:0.26,alpha:1))
            for x:Float in [-1.1,1.1] { sphere(tree,[x,2.8,0.1],[1.1,1.2,1.0],UIColor(red:0.86,green:0.54,blue:0.22,alpha:1)) }
            ring(tree,radius:1.05,y:0.10,thickness:0.22,height:0.16,color:UIColor(red:0.63,green:0.59,blue:0.49,alpha:1))
            // Small wooden memory tags hang still beneath the golden canopy.
            for x:Float in [-1.25,1.25] {
                box(tree,[x,2.0,0.65],[0.018,0.65,0.018],wood)
                box(tree,[x,1.6,0.65],[0.25,0.34,0.045],UIColor(red:0.96,green:0.87,blue:0.65,alpha:1))
            }
            box(tree,[0,0.65,0.55],[1.6,1.1,0.2],.init(red:0.94,green:0.90,blue:0.78,alpha:1))
            forestSign(tree,garden.map { L("{0}的纪念树", String($0.name.prefix(12))) } ?? L("回忆在这里生长"),[0,0.85,0.68],size:0.16)
            forestSign(tree,L("轻触看看我们的故事"),[0,0.52,0.68],size:0.12)
            forestHit(tree,[3,4,2])
            for (i,p) in ForestLayout.photos.enumerated() {
                let frame=Entity();frame.position=p;frame.name="forest-photo-\(i)";monuments.addChild(frame)
                frame.orientation=simd_quatf(angle:.pi/3,axis:[0,1,0])
                let photos=garden?.photos ?? []
                let photo=i<photos.count ? photos[i]:nil
                box(frame,[0,0.7,0],[0.12,1.4,0.12],wood)
                box(frame,[0,1.4,0],[1.3,1.5,0.15],wood)
                let picture=Entity();picture.position=[0,0.1,0.02];picture.scale=[1.7,1.7,1];frame.addChild(picture)
                plaque(picture,title:photo?.caption.isEmpty == false ? photo!.caption : L("回忆 {0}", i+1),photo:photo,contentMode:.fill)
                forestHit(frame,[1.5,2.3,0.5])
            }
        }
        func activateForest(_ target:String) {
            if target == "exit" { controls.forestRequested=false; return }
            if target == "bench" {
                controls.resting.toggle();controls.petSitting=controls.resting
                player.position=controls.resting ? ForestLayout.bench+[0,0.18,0] : [7.3,0,0]
                player.orientation=simd_quatf(angle:.pi/2,axis:[0,1,0])
                pet.position=[6,0,1.2];breadcrumbs=[];controls.autoWalk=false;controls.movement = .zero
                return
            }
            controls.forestDetail=target
        }
        func stepForest(_ dt:Float) {
            if let action=controls.forestAction { controls.forestAction=nil;activateForest(action) }
            if let destination=controls.destination {
                controls.destination=nil;controls.resting=false;controls.petSitting=false
                if simd_distance(destination,ForestLayout.entry)<0.1 { forestRoute=0 }
                if ForestLayout.isWalkable(destination) { player.position=destination;pet.position=destination+[0.6,0,0.4];breadcrumbs=[] }
            }
            var movement=SIMD3<Float>(cos(yaw),0,-sin(yaw))*controls.movement.x + SIMD3<Float>(-sin(yaw),0,-cos(yaw)) * -controls.movement.y
            if simd_length(movement)>0.02 {
                controls.autoWalk=false
                if controls.resting { controls.resting=false;controls.petSitting=false;player.position=[7.3,0,0] }
            }
            if controls.autoWalk && !controls.resting {
                let route:[SIMD3<Float>] = [[0,0,9],[6,0,6],[8,0,0],[6,0,-6],[0,0,-8],[-6,0,-6],[-8,0,0],[-6,0,6]]
                let target=route[forestRoute];let delta=target-player.position
                if simd_length(delta)<0.4 { forestRoute=(forestRoute+1)%route.count }
                movement=simd_length(delta)>0.05 ? simd_normalize(delta)*0.55:.zero
            }
            if !controls.resting && simd_length(movement)>0.02 {
                let d=movement*dt*2.6
                let x=player.position+[d.x,0,0];if walkable(x) { player.position=x }
                let z=player.position+[0,0,d.z];if walkable(z) { player.position=z }
                player.orientation=simd_quatf(angle:atan2(-movement.x,-movement.z),axis:[0,1,0]);phase += dt*9
            }
            for (i,limb) in limbs.enumerated() {
                let angle:Float=controls.resting ? (i%2==0 ? .pi/2 : 0) : simd_length(movement)>0.02 ? sin(phase)*0.4*(i==0 || i==3 ? 1:-1):0
                limb.orientation=simd_quatf(angle:angle,axis:[1,0,0])
            }
            updatePet(dt);updateCamera();nearestTick += dt
            if nearestTick>0.2 {
                nearestTick=0
                var near:String?
                if simd_distance(player.position,ForestLayout.tree)<3.5 { near="tree" }
                else if simd_distance(player.position,ForestLayout.bench)<3 { near="bench" }
                else if simd_distance(player.position,ForestLayout.entry)<2.2 { near="exit" }
                else if let i=ForestLayout.photos.firstIndex(where:{simd_distance(player.position,$0)<2.8}) { near="photo-\(i)" }
                if controls.forestNearby != near { controls.forestNearby=near }
                view?.accessibilityValue=String(format:L("森林位置 %.2f, %.2f"),player.position.x,player.position.z)
            }
        }
        func box(_ parent:Entity,_ p:SIMD3<Float>,_ size:SIMD3<Float>,_ color:UIColor) {
            let mesh:MeshResource
            if let cached=boxMeshes[size] { mesh=cached } else {
                mesh = .generateBox(size:size,cornerRadius:min(size.x,size.y,size.z)*0.2);boxMeshes[size]=mesh
            }
            let e=ModelEntity(mesh:mesh,materials:[SimpleMaterial(color:color,roughness:0.9,isMetallic:false)]); e.position=p; parent.addChild(e)
        }
        func sphere(_ parent:Entity,_ p:SIMD3<Float>,_ size:SIMD3<Float>,_ color:UIColor) {
            let e=ModelEntity(mesh:sharedSphere,materials:[SimpleMaterial(color:color,roughness:0.9,isMetallic:false)]); e.position=p; e.scale=size; parent.addChild(e)
        }
    }
}

struct ParkJoystick: View {
    let controls: ParkControls
    var diameter: CGFloat = 116
    var viewportSize: CGSize = .zero
    @State private var offset = CGSize.zero
    @GestureState private var dragging = false
    var body: some View {
        let travel = diameter * 0.31
        Circle().fill(.regularMaterial).frame(width: diameter, height: diameter)
            .overlay(Circle().stroke(.white.opacity(0.6),lineWidth:2))
            .overlay(Circle().fill(Palette.green.opacity(0.8)).frame(width: diameter * 0.41, height: diameter * 0.41).offset(offset))
            .gesture(DragGesture(minimumDistance:0).updating($dragging) { _, active, _ in active = true }.onChanged { value in
                controls.autoWalk = false
                controls.active = true
                let x=value.translation.width, y=value.translation.height
                let length = max(1, hypot(x, y) / travel)
                offset=CGSize(width:x/length,height:y/length)
                controls.movement = [Float(offset.width / travel), Float(offset.height / travel)]
            }.onEnded { _ in offset = .zero; controls.movement = .zero })
            .accessibilityElement(children: .ignore).accessibilityIdentifier("parkJoystick").accessibilityLabel(L("行走摇杆")).accessibilityHint(L("拖动摇杆在纪念园中行走"))
            .onChange(of: dragging) { active in if !active { reset() } }
            .onChange(of: viewportSize) { _ in reset() }
            .onDisappear { reset() }
    }
    private func reset() {
        offset = .zero
        controls.movement = .zero
    }
}

/// Town destinations are separate from the shared, stable monument indices.
enum TownPlace: String, CaseIterable, Identifiable {
    case plaza, memories, post, meadow, board
    var id:String { rawValue }
    var title:String { switch self { case .plaza:L("入口广场"); case .memories:L("记忆小屋"); case .post:L("时光邮局"); case .meadow:L("陪伴草地"); case .board:L("广场公告栏") } }
    var icon:String { switch self { case .plaza:"map";case .memories:"photo.on.rectangle.angled";case .post:"envelope";case .meadow:"pawprint";case .board:"pin.fill" } }
    var detail:String { switch self { case .plaza:L("从这里出发，去看看想念的伙伴");case .memories:L("翻开照片，重温一起生活的日子");case .post:L("把没说完的话，写进私密信箱");case .meadow:L("散步、抚摸、追球，陪它待一会儿");case .board:L("读一读写给伙伴的精选来信") } }
    var center:SIMD3<Float> { switch self { case .plaza:[0,0,18];case .memories:[-10,0,17];case .post:[-10,0,25];case .meadow:[11,0,18];case .board:[4.8,0,21.5] } }
    var arrival:SIMD3<Float> { switch self { case .plaza:[0,0,24];case .memories:[-10,0,21];case .post:[-10,0,28];case .meadow:[11,0,22];case .board:[4.8,0,24.8] } }
}
