import SwiftUI
import RealityKit
import UIKit

final class GardenPreviewState: ObservableObject {
    struct Identity: Hashable {
        let accountID: String?
        let gardenID: String?
    }

    var azimuth: Float = 0.16
    var elevation: Float = 0.55
    var distance: Float = 7.8
    private var identity: Identity?
    private var image: UIImage?

    func previousImage(for identity: Identity?) -> UIImage? {
        if self.identity != identity {
            self.identity = identity
            image = nil
        }
        return image
    }

    func keep(_ image: UIImage, for identity: Identity?) {
        guard self.identity == identity else { return }
        self.image = image
    }

    static func isRendered(_ image: UIImage) -> Bool {
        guard let source = image.cgImage, source.width > 0, source.height > 0 else { return false }
        // Checking a small thumbnail keeps verification independent of screen size.
        let edge = 24
        var pixels = [UInt8](repeating: 0, count: edge * edge * 4)
        return pixels.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(data: bytes.baseAddress, width: edge, height: edge,
                                          bitsPerComponent: 8, bytesPerRow: edge * 4,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue |
                                              CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
            context.draw(source, in: CGRect(x: 0, y: 0, width: edge, height: edge))
            var minimum = [Int](repeating: 255, count: 3)
            var maximum = [Int](repeating: 0, count: 3)
            var opaquePixels = 0
            for offset in stride(from: 0, to: bytes.count, by: 4) where bytes[offset + 3] >= 240 {
                opaquePixels += 1
                for channel in 0..<3 {
                    let value = Int(bytes[offset + channel])
                    minimum[channel] = min(minimum[channel], value)
                    maximum[channel] = max(maximum[channel], value)
                }
            }
            return opaquePixels >= edge * edge / 2 && (0..<3).contains { maximum[$0] - minimum[$0] >= 16 }
        }
    }
}

/// Original procedural assets: no third-party models, textures or runtime downloads.
struct GardenSceneView: UIViewRepresentable {
    @Environment(\.scenePhase) private var scenePhase
    var previewState: GardenPreviewState? = nil
    var previewIdentity: GardenPreviewState.Identity? = nil
    var isVisible = true
    let garden: MemorialGarden?
    var onTap: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onTap: onTap, previewState: previewState, previewIdentity: previewIdentity)
    }

    func makeUIView(context: Context) -> GardenCanvas {
        let canvas = GardenCanvas()
        context.coordinator.attach(canvas)
        context.coordinator.refresh(garden)
        context.coordinator.setVisible(isVisible && scenePhase == .active)
        return canvas
    }

    func updateUIView(_ canvas: GardenCanvas, context: Context) {
        let coordinator = context.coordinator
        coordinator.onTap = onTap
        let shouldRender = isVisible && scenePhase == .active
        if !shouldRender { coordinator.setVisible(false) }
        coordinator.refresh(garden)
        if shouldRender { coordinator.setVisible(true) }
    }

    static func dismantleUIView(_ canvas: GardenCanvas, coordinator: Coordinator) {
        coordinator.setVisible(false)
        canvas.didChangeGeometry = nil
    }

    final class Coordinator: NSObject {
        private weak var canvas: GardenCanvas?
        private var view: ARView?
        private var isVisible = false
        private var lastSize: CGSize = .zero
        private var idleTask: Task<Void, Never>?
        private var renderGeneration = 0
        private var snapshotIsCurrent = false
        private var attemptedSnapshot = false
        private var backgroundColor = UIColor(red: 0.89, green: 0.92, blue: 0.86, alpha: 1)
        private var lightingIntensity: Float = 1.1
        var onTap: (String) -> Void
        private let sceneContent = Entity()
        private var camera: PerspectiveCamera?
        private var signature = ""
        private var azimuth: Float = 0.16
        private var elevation: Float = 0.55
        private var distance: Float = 7.8
        private var jumping = false
        private weak var previewState: GardenPreviewState?
        private let previewIdentity: GardenPreviewState.Identity?

        init(onTap: @escaping (String) -> Void, previewState: GardenPreviewState?,
             previewIdentity: GardenPreviewState.Identity?) {
            self.onTap = onTap
            self.previewState = previewState
            self.previewIdentity = previewIdentity
            if let previewState {
                azimuth = previewState.azimuth
                elevation = previewState.elevation
                distance = previewState.distance
            }
        }
        func attach(_ canvas: GardenCanvas) {
            self.canvas = canvas
            canvas.preview.image = previewState?.previousImage(for: previewIdentity)
            canvas.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(pan(_:))))
            canvas.addGestureRecognizer(UIPinchGestureRecognizer(target: self, action: #selector(pinch(_:))))
            canvas.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tap(_:))))
            canvas.isAccessibilityElement = true
            canvas.accessibilityIdentifier = "gardenScene"
            canvas.accessibilityLabel = L("可旋转缩放的三维纪念花园")
            canvas.accessibilityHint = L("单指拖动旋转，双指缩放，轻触宠物互动")
            canvas.didChangeGeometry = { [weak self] in self?.updateGeometry() }
        }

        func setVisible(_ visible: Bool) {
            guard isVisible != visible else { return }
            isVisible = visible
            if visible && !snapshotIsCurrent { attemptedSnapshot = false }
            updateGeometry()
        }

        private func updateGeometry() {
            guard let canvas, canvas.window != nil, isVisible else {
                if view != nil { attemptedSnapshot = false }
                stopRendering()
                return
            }
            let size = canvas.bounds.size
            guard size.width > 0, size.height > 0 else { return }
            if size != lastSize {
                lastSize = size
                snapshotIsCurrent = false
                attemptedSnapshot = false
                positionCamera()
                view?.frame = canvas.bounds
            }
            if !snapshotIsCurrent && !attemptedSnapshot {
                renderBriefly()
            }
        }

        private func renderBriefly(remainingAttempts: Int = 2, showLiveView: Bool = false) {
            guard let canvas, canvas.window != nil, isVisible,
                  canvas.bounds.width > 0, canvas.bounds.height > 0 else { return }
            idleTask?.cancel()
            renderGeneration += 1
            let generation = renderGeneration
            snapshotIsCurrent = false
            attemptedSnapshot = true

            if view == nil {
                // Keep the last good image over a new renderer until that renderer has a valid frame.
                let renderer = ARView(frame: canvas.bounds, cameraMode: .nonAR, automaticallyConfigureSession: false)
                renderer.isUserInteractionEnabled = false
                renderer.renderOptions.formUnion([.disableMotionBlur, .disableDepthOfField, .disableCameraGrain])
                renderer.environment.background = .color(backgroundColor)
                renderer.environment.lighting.intensityExponent = lightingIntensity
                // Each renderer gets a new camera and scene graph. Reattaching
                // entities from a released renderer can return a background-only frame.
                let anchor = AnchorEntity(world: .zero)
                let camera = PerspectiveCamera()
                camera.camera.fieldOfViewInDegrees = 42
                anchor.addChild(camera)
                anchor.addChild(sceneContent.clone(recursive: true))
                self.camera = camera
                positionCamera()
                renderer.scene.addAnchor(anchor)
                view = renderer
                canvas.insertSubview(renderer, belowSubview: canvas.preview)
            }
            if showLiveView, let view { canvas.bringSubviewToFront(view) }

            idleTask = Task { @MainActor [weak self, weak canvas] in
                do { try await Task.sleep(for: .milliseconds(1400)) } catch { return }
                guard let self, let canvas, renderGeneration == generation, let view else { return }
                let gestureIsActive = canvas.gestureRecognizers?.contains {
                    $0.state == .began || $0.state == .changed
                } ?? false
                guard !gestureIsActive else { idleTask = nil; return }

                view.snapshot(saveToHDR: false) { [weak self] image in
                    DispatchQueue.main.async {
                        self?.finishSnapshot(image, generation: generation, remainingAttempts: remainingAttempts)
                    }
                }

                // Also release the renderer if RealityKit does not call back.
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                finishSnapshot(nil, generation: generation, remainingAttempts: remainingAttempts)
            }
        }

        private func finishSnapshot(_ image: UIImage?, generation: Int, remainingAttempts: Int) {
            guard renderGeneration == generation else { return }
            if let image, GardenPreviewState.isRendered(image) {
                canvas?.preview.image = image
                previewState?.keep(image, for: previewIdentity)
                snapshotIsCurrent = true
                stopRendering()
            } else {
                stopRendering()
                if remainingAttempts > 1 { renderBriefly(remainingAttempts: remainingAttempts - 1) }
            }
        }

        private func stopRendering() {
            idleTask?.cancel()
            idleTask = nil
            renderGeneration += 1
            if let view {
                view.scene.anchors.removeAll()
                view.removeFromSuperview()
                self.view = nil
            }
            camera = nil
            jumping = false
        }

        func refresh(_ garden: MemorialGarden?) {
            let photo = garden?.photos.first
            let photoSignature = photo.map { "\($0.id)|\($0.localImageID?.uuidString ?? String($0.imageBase64.hashValue))" } ?? ""
            let newSignature = "\(garden?.species ?? "cat")|\(garden?.theme ?? "sage")|\(photoSignature)|\(min(garden?.flowerCount ?? 0, 12))|\(min(garden?.candleCount ?? 0, 5))"
            guard signature != newSignature else { return }
            signature = newSignature
            stopRendering()
            for child in Array(sceneContent.children) { child.removeFromParent() }
            snapshotIsCurrent = false
            attemptedSnapshot = false
            let night = garden?.theme == "moon"
            let sunset = garden?.theme == "sunset"
            backgroundColor = night ? UIColor(red: 0.17, green: 0.23, blue: 0.28, alpha: 1) : sunset ? UIColor(red: 0.94, green: 0.85, blue: 0.77, alpha: 1) : UIColor(red: 0.89, green: 0.92, blue: 0.86, alpha: 1)
            lightingIntensity = night ? 0.2 : 1.1
            canvas?.backgroundColor = backgroundColor
            let light = DirectionalLight()
            light.light.intensity = night ? 1300 : 3500
            light.light.color = sunset ? UIColor(red: 1, green: 0.85, blue: 0.65, alpha: 1) : .white
            light.shadow = DirectionalLightComponent.Shadow(maximumDistance: 15, depthBias: 2)
            light.look(at: [0,0,0], from: [3,7,4], relativeTo: nil)
            sceneContent.addChild(light)
            let grass = UIColor(red: 0.59, green: 0.70, blue: 0.51, alpha: 1)
            sphere(sceneContent, at: [0,-0.26,0], scale: [3.1,0.28,2.55], color: UIColor(red: 0.65, green: 0.56, blue: 0.42, alpha: 1))
            sphere(sceneContent, at: [0,-0.08,0], scale: [3.1,0.14,2.55], color: grass)
            // Stepping stones lead from the entrance to the keepsake frame.
            for i in 0..<7 {
                let z = Float(i) * 0.42 - 0.8
                sphere(sceneContent, at: [sin(Float(i)*0.7)*0.24,0.055,z], scale: [0.33,0.045,0.22], color: UIColor(red: 0.88, green: 0.84, blue: 0.72, alpha: 1))
            }
            tree(at: [-1.9,0,-1.2], size: 1.0)
            tree(at: [1.9,0,-1.35], size: 0.85)
            tree(at: [-2.3,0,0.25], size: 0.60)
            // Low wooden fence at the back, with rounded posts.
            for i in -3...3 {
                box(sceneContent, at: [Float(i)*0.52,0.32,-2], size: [0.08,0.65,0.08], color: wood)
            }
            box(sceneContent, at: [0,0.25,-2], size: [3.3,0.065,0.06], color: wood)
            box(sceneContent, at: [0,0.53,-2], size: [3.3,0.065,0.06], color: wood)
            // Bench, sized for a quiet visit.
            let bench = Entity(); bench.position = [1.75,0,0.7]; bench.orientation = simd_quatf(angle: -0.35, axis: [0,1,0]); sceneContent.addChild(bench)
            box(bench, at: [0,0.42,0], size: [1.05,0.1,0.4], color: wood)
            box(bench, at: [0,0.72,-0.2], size: [1.05,0.35,0.07], color: wood)
            for x: Float in [-0.4,0.4] { box(bench, at: [x,0.2,0], size: [0.08,0.4,0.29], color: wood) }
            frame(photo: photo)
            buildPet(dog: garden?.species == "dog")
            // Wildflowers are decorative; offerings grow in their own bed.
            for i in 0..<14 {
                let angle = Float(i) * 2.399
                let x = cos(angle)*2.5, z = sin(angle)*1.9
                flower(at: [x,0.08,z], color: i % 2 == 0 ? UIColor(red: 0.98, green: 0.85, blue: 0.60, alpha: 1) : UIColor(red: 0.90, green: 0.68, blue: 0.66, alpha: 1))
            }
            for i in 0..<min(garden?.flowerCount ?? 0, 12) {
                flower(at: [-0.75 + Float(i%4)*0.16,0.08,-0.8 + Float(i/4)*0.16], color: .white)
            }
            for i in 0..<min(garden?.candleCount ?? 0, 5) {
                let x = 0.55 + Float(i)*0.18
                box(sceneContent, at: [x,0.18,-0.6], size: [0.1,0.24,0.1], color: UIColor(red: 1, green: 0.94, blue: 0.78, alpha: 1))
                var glow = UnlitMaterial(); glow.color = .init(tint: UIColor(red: 1, green: 0.68, blue: 0.19, alpha: 1))
                let flame = ModelEntity(mesh: .generateSphere(radius: 0.045), materials: [glow]); flame.scale = [0.7,1.7,0.7]; flame.position = [x,0.34,-0.6]; sceneContent.addChild(flame)
            }
            renderBriefly()
        }
        private var wood: UIColor { UIColor(red: 0.61, green: 0.43, blue: 0.29, alpha: 1) }
        @discardableResult private func sphere(_ parent: Entity, at position: SIMD3<Float>, scale: SIMD3<Float>, color: UIColor) -> ModelEntity {
            let entity = ModelEntity(mesh: .generateSphere(radius: 1), materials: [SimpleMaterial(color: color, roughness: 0.9, isMetallic: false)])
            entity.scale = scale; entity.position = position; parent.addChild(entity); return entity
        }
        @discardableResult private func box(_ parent: Entity, at position: SIMD3<Float>, size: SIMD3<Float>, color: UIColor) -> ModelEntity {
            let entity = ModelEntity(mesh: .generateBox(size: size, cornerRadius: min(size.x, size.y, size.z)*0.18), materials: [SimpleMaterial(color: color, roughness: 0.85, isMetallic: false)])
            entity.position = position; parent.addChild(entity); return entity
        }
        private func tree(at p: SIMD3<Float>, size: Float) {
            let tree = Entity(); tree.position = p; tree.scale = .init(repeating: size); sceneContent.addChild(tree)
            box(tree, at: [0,0.7,0], size: [0.19,1.4,0.19], color: wood)
            sphere(tree, at: [0,1.5,0], scale: [0.62,0.75,0.61], color: UIColor(red: 0.35, green: 0.52, blue: 0.38, alpha: 1))
            sphere(tree, at: [0.3,1.3,0.18], scale: [0.45,0.5,0.45], color: UIColor(red: 0.46, green: 0.61, blue: 0.43, alpha: 1))
        }
        private func flower(at p: SIMD3<Float>, color: UIColor) {
            box(sceneContent, at: p + [0,0.10,0], size: [0.025,0.2,0.025], color: UIColor(red: 0.33, green: 0.46, blue: 0.27, alpha: 1))
            for i in 0..<5 {
                let a = Float(i)*Float.pi*2/5
                sphere(sceneContent, at: p + [cos(a)*0.065,0.21,sin(a)*0.065], scale: [0.065,0.025,0.065], color: color)
            }
            sphere(sceneContent, at: p + [0,0.23,0], scale: [0.032,0.025,0.032], color: .systemYellow)
        }
        private func frame(photo: MemoryPhoto?) {
            let frame = Entity(); frame.name = "photo"; frame.position = [0,0.05,-1.15]; sceneContent.addChild(frame)
            box(frame, at: [0,0.45,0], size: [0.12,0.9,0.12], color: wood)
            box(frame, at: [0,1.1,0], size: [1.04,0.86,0.12], color: wood)
            let surface = box(frame, at: [0,1.1,0.07], size: [0.89,0.71,0.015], color: UIColor(red: 0.98, green: 0.95, blue: 0.85, alpha: 1))
            if let data = photo?.imageData, let image = UIImage(data: data) {
                let format = UIGraphicsImageRendererFormat(); format.scale = 1
                let cropped = UIGraphicsImageRenderer(size: CGSize(width: 500, height: 400), format: format).image { _ in
                    let ratio = max(500/image.size.width,400/image.size.height)
                    let size = CGSize(width: image.size.width*ratio, height: image.size.height*ratio)
                    image.draw(in: CGRect(x: (500-size.width)/2, y: (400-size.height)/2, width: size.width, height: size.height))
                }
                if let cg = cropped.cgImage, let texture = try? TextureResource.generate(from: cg, options: .init(semantic: .color)) {
                    var material = UnlitMaterial(); material.color = .init(texture: .init(texture))
                    surface.model?.materials = [material]
                }
            } else {
                // Paw motif in the empty picture frame.
                sphere(frame, at: [0,1.04,0.11], scale: [0.15,0.12,0.02], color: wood)
                for x: Float in [-0.18,-0.06,0.06,0.18] { sphere(frame, at: [x,1.22 + (abs(x)<0.1 ? 0.06 : 0),0.11], scale: [0.055,0.07,0.02], color: wood) }
            }
            frame.generateCollisionShapes(recursive: true)
        }
        private func buildPet(dog: Bool) {
            let pet = Entity(); pet.name = "pet"; pet.position = [-0.9,0.08,0.55]; pet.orientation = simd_quatf(angle: 0.15, axis: [0,1,0]); sceneContent.addChild(pet)
            let fur = dog ? UIColor(red: 0.80, green: 0.61, blue: 0.40, alpha: 1) : UIColor(red: 0.93, green: 0.82, blue: 0.64, alpha: 1)
            sphere(pet, at: [0,0.29,0], scale: dog ? [0.31,0.36,0.35] : [0.25,0.36,0.29], color: fur)
            sphere(pet, at: [0,0.67,0.12], scale: [0.32,0.29,0.28], color: fur)
            sphere(pet, at: [0,0.56,0.34], scale: dog ? [0.20,0.12,0.16] : [0.16,0.09,0.10], color: .init(white: 0.97, alpha: 1))
            for x: Float in [-0.15,0.15] {
                sphere(pet, at: [x,0.08,0.2], scale: [0.12,0.08,0.18], color: fur)
                let ear = sphere(pet, at: [x*1.5, dog ? 0.69 : 0.93,0.07], scale: dog ? [0.105,0.23,0.14] : [0.12,0.19,0.08], color: fur)
                ear.orientation = simd_quatf(angle: x*2, axis: [0,0,1])
                sphere(pet, at: [x*0.85,0.70,0.365], scale: [0.035,0.044,0.025], color: UIColor(white: 0.16, alpha: 1))
                sphere(pet, at: [x*0.85-0.009,0.715,0.386], scale: [0.009,0.012,0.008], color: .white)
            }
            sphere(pet, at: [0,0.60,0.455], scale: [0.038,0.026,0.02], color: dog ? .darkGray : .systemPink)
            if dog {
                let tail = sphere(pet, at: [0.28,0.26,-0.3], scale: [0.10,0.10,0.26], color: fur)
                tail.orientation = simd_quatf(angle: -0.6, axis: [1,0,0])
            } else {
                // Start within the body instead of floating outside its narrower silhouette.
                sphere(pet, at: [0.10,0.28,-0.20], scale: [0.07,0.08,0.14], color: fur)
                let tail = sphere(pet, at: [0.13,0.40,-0.37], scale: [0.05,0.06,0.26], color: fur)
                tail.orientation = simd_quatf(angle:0.6,axis:[1,0,0])
                sphere(pet, at: [0.13,0.55,-0.56], scale: [0.06,0.07,0.07], color: fur)
            }
            sphere(pet, at: [0,0.40,0.01], scale: [0.27,0.04,0.30], color: UIColor(red: 0.37, green: 0.53, blue: 0.44, alpha: 1))
            sphere(pet, at: [0,0.37,0.30], scale: [0.045,0.05,0.018], color: .systemYellow)
            if !dog {
                for side:Float in [-1,1] {
                    for y:Float in [0.55,0.60] { box(pet,at:[side*0.23,y,0.36],size:[0.18,0.009,0.009],color:.gray) }
                }
            }
            pet.generateCollisionShapes(recursive: true)
        }
        func positionCamera() {
            previewState?.azimuth = azimuth
            previewState?.elevation = elevation
            previewState?.distance = distance
            let size = canvas?.bounds.size ?? .zero
            let aspect = size.height > 0 ? Float(size.width / size.height) : 0.9
            let fittedDistance = distance * max(1, 0.9 / max(0.35, aspect))
            camera?.look(at: [0,0.55,0], from: [sin(azimuth)*fittedDistance*cos(elevation), sin(elevation)*fittedDistance, cos(azimuth)*fittedDistance*cos(elevation)], relativeTo: nil)
        }
        @objc private func pan(_ gesture: UIPanGestureRecognizer) {
            if gesture.state != .changed { renderBriefly(showLiveView: true) }
            let delta = gesture.translation(in: canvas)
            azimuth -= Float(delta.x)*0.007
            elevation = max(0.18, min(1.12, elevation + Float(delta.y)*0.004))
            gesture.setTranslation(.zero, in: canvas); positionCamera()
        }
        @objc private func pinch(_ gesture: UIPinchGestureRecognizer) {
            if gesture.state != .changed { renderBriefly(showLiveView: true) }
            distance = max(4.2,min(11,distance/Float(gesture.scale))); gesture.scale = 1; positionCamera()
        }
        @objc private func tap(_ gesture: UITapGestureRecognizer) {
            let wasRendering = view != nil
            let point = gesture.location(in: canvas)
            renderBriefly(showLiveView: true)
            guard let renderer = view else { return }
            if wasRendering {
                interact(at: point, in: renderer)
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self, weak renderer] in
                    guard let self, let renderer, view === renderer else { return }
                    interact(at: point, in: renderer)
                }
            }
        }

        private func interact(at point: CGPoint, in view: ARView) {
            var target = view.entity(at: point)
            while let entity = target {
                if entity.name == "photo" { onTap("photo"); return }
                if entity.name == "pet" {
                    onTap("pet")
                    guard !jumping, let parent = entity.parent else { return }
                    jumping = true
                    let resting = entity.transform
                    var raised = resting; raised.translation.y += 0.2; raised.scale = [1.05,1.05,1.05]
                    entity.move(to: raised, relativeTo: parent, duration: 0.25, timingFunction: .easeOut)
                    DispatchQueue.main.asyncAfter(deadline: .now()+0.3) { [weak self, weak entity, weak view] in
                        guard let self, let view, self.view === view,
                              let entity, let parent = entity.parent else { return }
                        entity.move(to: resting, relativeTo: parent, duration: 0.3, timingFunction: .easeInOut)
                        self.jumping = false
                    }
                    return
                }
                target = entity.parent
            }
        }
    }
}

final class GardenCanvas: UIView {
    let preview = UIImageView()
    var didChangeGeometry: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        preview.contentMode = .scaleAspectFill
        preview.clipsToBounds = true
        preview.isUserInteractionEnabled = false
        addSubview(preview)
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        preview.frame = bounds
        didChangeGeometry?()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        didChangeGeometry?()
    }
}
