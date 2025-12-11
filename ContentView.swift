import SwiftUI
import SceneKit
import AVFoundation

struct SceneViewContainer: UIViewRepresentable {
    @ObservedObject var audioAnalyzer: AudioAnalyzer
    @State private var noiseGenerator = NoiseGenerator()
    @State private var displayLink: CADisplayLink?
    @State private var startTime = Date()

    func makeUIView(context: Context) -> SCNView {
        let view = SCNView()
        view.backgroundColor = .clear
        view.allowsCameraControl = true
        view.autoenablesDefaultLighting = false

        // Add gesture recognizer for touch interaction
        let panGesture = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handlePan(_:)))
        view.addGestureRecognizer(panGesture)

        let tapGesture = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTap(_:)))
        view.addGestureRecognizer(tapGesture)

        // Create scene
        let scene = SCNScene()
        scene.background.contents = UIColor.clear
        view.scene = scene

        // Camera
        let cameraNode = SCNNode()
        cameraNode.camera = SCNCamera()
        cameraNode.position = SCNVector3(0, 0, 5)
        cameraNode.camera?.fieldOfView = 45
        scene.rootNode.addChildNode(cameraNode)

        // Enhanced lighting for metallic ferrofluid look
        let ambientLight = SCNLight()
        ambientLight.type = .ambient
        ambientLight.intensity = 300
        ambientLight.color = UIColor.white
        let ambientNode = SCNNode()
        ambientNode.light = ambientLight
        scene.rootNode.addChildNode(ambientNode)

        // Main light
        let spotLight = SCNLight()
        spotLight.type = .spot
        spotLight.intensity = 1200
        spotLight.spotInnerAngle = 45
        spotLight.spotOuterAngle = 60
        let spotLightNode = SCNNode()
        spotLightNode.light = spotLight
        spotLightNode.position = SCNVector3(-10, 40, 20)
        spotLightNode.look(at: SCNVector3(0, 0, 0))
        scene.rootNode.addChildNode(spotLightNode)

        // Additional point lights
        let pointLight1 = SCNLight()
        pointLight1.type = .omni
        pointLight1.intensity = 800
        let pointLightNode1 = SCNNode()
        pointLightNode1.light = pointLight1
        pointLightNode1.position = SCNVector3(15, 15, 15)
        scene.rootNode.addChildNode(pointLightNode1)

        let pointLight2 = SCNLight()
        pointLight2.type = .omni
        pointLight2.intensity = 600
        let pointLightNode2 = SCNNode()
        pointLightNode2.light = pointLight2
        pointLightNode2.position = SCNVector3(-15, -15, 15)
        scene.rootNode.addChildNode(pointLightNode2)

        // Create deformable sphere with high resolution
        let sphereRadius: Float = 0.6
        let segments = 64 // Higher resolution for smoother deformation

        // Create sphere geometry
        let sphereGeometry = SCNSphere(radius: CGFloat(sphereRadius))
        sphereGeometry.segmentCount = Int(segments)

        // Ferrofluid material
        let material = SCNMaterial()
        material.diffuse.contents = UIColor(white: 0.7, alpha: 1.0) // Dark gray
        material.metalness.contents = 0.9
        material.roughness.contents = 0.22
        material.lightingModel = .physicallyBased
        sphereGeometry.materials = [material]

        let sphereNode = SCNNode(geometry: sphereGeometry)
        sphereNode.position = SCNVector3(0, 0, 0)

        // Store reference for animation
        context.coordinator.sphereNode = sphereNode
        context.coordinator.sphereRadius = sphereRadius
        context.coordinator.noiseGenerator = noiseGenerator

        scene.rootNode.addChildNode(sphereNode)

        // Start animation loop
        startAnimationLoop(view: view, coordinator: context.coordinator)

        return view
    }

    func updateUIView(_ uiView: SCNView, context: Context) {
        context.coordinator.audioAnalyzer = audioAnalyzer
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    private func startAnimationLoop(view: SCNView, coordinator: Coordinator) {
        let displayLink = CADisplayLink(target: coordinator, selector: #selector(Coordinator.update(_:)))
        displayLink.add(to: .main, forMode: .common)
        coordinator.displayLink = displayLink
        coordinator.sceneView = view
    }

    @MainActor
    class Coordinator: NSObject {
        var sphereNode: SCNNode?
        var sphereRadius: Float = 0.6
        var noiseGenerator: NoiseGenerator?
        var displayLink: CADisplayLink?
        var sceneView: SCNView?
        var audioAnalyzer: AudioAnalyzer?
        var startTime = Date()
        var mousePosition: SCNVector3?
        var mouseActive: Bool = false

        // 音に反応したアニメーション用のスムージング値
        var smoothedBass: Float = 0.0
        var smoothedTreble: Float = 0.0
        var smoothedScale: Float = 1.0
        var smoothedPosition: SCNVector3 = SCNVector3(0, 0, 0)

        @objc func handlePan(_ gesture: UIPanGestureRecognizer) {
            // @objc methods are typically called on main thread, but ensure MainActor isolation
            Task { @MainActor [weak self] in
                self?.handlePanOnMainThread(gesture)
            }
        }

        @MainActor
        private func handlePanOnMainThread(_ gesture: UIPanGestureRecognizer) {
            guard let view = gesture.view as? SCNView else { return }

            let location = gesture.location(in: view)
            let normalizedX = (Float(location.x) / Float(view.bounds.width)) * 2.0 - 1.0
            let normalizedY = -(Float(location.y) / Float(view.bounds.height)) * 2.0 + 1.0

            // Convert screen coordinates to 3D space (simplified)
            // Camera is at z=5, looking at origin, so we project onto z=0 plane
            mousePosition = SCNVector3(
                normalizedX * 3.0,  // Scale based on camera distance
                normalizedY * 3.0,
                0
            )

            let state = gesture.state
            mouseActive = state != .ended && state != .cancelled

            if state == .ended || state == .cancelled {
                mouseActive = false
            }
        }

        @objc func handleTap(_ gesture: UITapGestureRecognizer) {
            // Handle tap if needed
        }

        private var lastUpdateTime: CFTimeInterval = 0
        private let updateInterval: CFTimeInterval = 1.0 / 30.0 // 30 FPS for geometry updates

        @objc func update(_ displayLink: CADisplayLink) {
            // Throttle updates to reduce CPU/memory usage
            let currentTime = CACurrentMediaTime()
            guard currentTime - lastUpdateTime >= updateInterval else { return }
            lastUpdateTime = currentTime

            // CADisplayLink callbacks are typically on main thread, but ensure main queue
            // Use DispatchQueue.main.async for consistency with audio callbacks
            DispatchQueue.main.async { [weak self] in
                guard let self = self,
                      let sphereNode = self.sphereNode,
                      let geometry = sphereNode.geometry as? SCNSphere,
                      let noiseGen = self.noiseGenerator else { return }

                let elapsedTime = Float(Date().timeIntervalSince(self.startTime))

                // Get audio values - we're now on main queue
                let bassFr = self.audioAnalyzer?.bassFrequency ?? 0.0
                let trebleFr = self.audioAnalyzer?.trebleFrequency ?? 0.0

                self.updateGeometry(
                    sphereNode: sphereNode,
                    geometry: geometry,
                    noiseGen: noiseGen,
                    elapsedTime: elapsedTime,
                    bassFr: bassFr,
                    trebleFr: trebleFr
                )
            }
        }

        @MainActor
        private func updateGeometry(
            sphereNode: SCNNode,
            geometry: SCNSphere,
            noiseGen: NoiseGenerator,
            elapsedTime: Float,
            bassFr: Float,
            trebleFr: Float
        ) {
            // スムージング係数（0.0-1.0、小さいほど滑らか）
            let smoothingFactor: Float = 0.15

            // ベースとトレブルの値をスムージング
            smoothedBass = smoothedBass * (1.0 - smoothingFactor) + bassFr * smoothingFactor
            smoothedTreble = smoothedTreble * (1.0 - smoothingFactor) + trebleFr * smoothingFactor

            // 1. スケールをベース周波数に応じて変更（Equalizer3Dスタイル）
            // ベースが強いほど大きく、弱いほど小さく
            let targetScale = 1.0 + smoothedBass * 0.5 // 最大50%拡大
            smoothedScale = smoothedScale * (1.0 - smoothingFactor) + targetScale * smoothingFactor
            sphereNode.scale = SCNVector3(smoothedScale, smoothedScale, smoothedScale)

            // 2. 位置を音に応じて動かす（Equalizer3Dスタイル）
            // ベース: 上下の動き、トレブル: 横方向の動き
            let verticalMovement = smoothedBass * 0.4 // ベースが強いほど上下に動く
            let horizontalMovement = sin(elapsedTime * 0.8 + smoothedTreble * 2.0) * smoothedTreble * 0.3
            let depthMovement = cos(elapsedTime * 0.6) * (smoothedBass + smoothedTreble) * 0.15

            // スムージングされた位置を計算
            let targetPosition = SCNVector3(
                horizontalMovement,
                verticalMovement - 0.1, // 少し下にオフセット
                depthMovement
            )
            smoothedPosition = SCNVector3(
                smoothedPosition.x * (1.0 - smoothingFactor) + targetPosition.x * smoothingFactor,
                smoothedPosition.y * (1.0 - smoothingFactor) + targetPosition.y * smoothingFactor,
                smoothedPosition.z * (1.0 - smoothingFactor) + targetPosition.z * smoothingFactor
            )

            // 3. ノイズジェネレーターを使った微細な動きを追加
            let noiseX = noiseGen.noise3DWithTime(0, 0, 0, time: elapsedTime) * smoothedTreble * 0.15
            let noiseY = noiseGen.noise3DWithTime(1, 1, 1, time: elapsedTime) * smoothedBass * 0.15
            let noiseZ = noiseGen.noise3DWithTime(2, 2, 2, time: elapsedTime) * (smoothedBass + smoothedTreble) * 0.1

            // 最終位置を設定（スムージング位置 + ノイズ）
            sphereNode.position = SCNVector3(
                smoothedPosition.x + noiseX,
                smoothedPosition.y + noiseY,
                smoothedPosition.z + noiseZ
            )

            // 4. 回転速度を音に応じて変更
            // ベースが強いほど速く回転、トレブルで回転軸を変化
            let baseRotationSpeed = 0.005 + smoothedBass * 0.015
            let trebleRotationInfluence = smoothedTreble * 0.002

            // 親ノードでY軸回転（メイン回転）
            if let parent = sphereNode.parent {
                parent.rotation = SCNVector4(0, 1, 0, parent.rotation.w + baseRotationSpeed)
            }

            // 球体自体にX軸とZ軸の微細な回転を追加（トレブルに反応）
            sphereNode.rotation = SCNVector4(
                sin(elapsedTime * 0.3) * trebleRotationInfluence,
                0,
                cos(elapsedTime * 0.3) * trebleRotationInfluence,
                0.1
            )

            // ジオメトリ変形は後で有効化する可能性があるため、コメントアウトしたまま
            return

            // TODO: Re-enable geometry deformation after fixing memory issues
            // All geometry deformation code is temporarily disabled to prevent crashes
            /*
            // Get original sphere geometry source
            let sources = geometry.sources
            guard let positionSource = sources.first(where: { $0.semantic == .vertex }) else {
                print("No vertex source found")
                return
            }

            // Create mutable copy of vertices by reading from data
            var vertices = [SCNVector3]()
            let data = positionSource.data
            let stride = positionSource.dataStride
            let offset = positionSource.dataOffset
            let componentsPerVector = positionSource.componentsPerVector
            let bytesPerComponent = positionSource.bytesPerComponent

            guard componentsPerVector == 3, bytesPerComponent == MemoryLayout<Float>.size else {
                print("Unexpected geometry format: components=\(componentsPerVector), bytes=\(bytesPerComponent)")
                return
            }

            for i in 0..<positionSource.vectorCount {
                let byteOffset = offset + i * stride
                let requiredBytes = componentsPerVector * bytesPerComponent
                guard byteOffset + requiredBytes <= data.count else {
                    print("Index out of bounds: \(i), offset: \(byteOffset), required: \(requiredBytes), available: \(data.count)")
                    continue
                }

                // Use withUnsafeBytes for safer memory access
                let x = data.withUnsafeBytes { bytes -> Float in
                    guard let baseAddress = bytes.baseAddress else { return 0 }
                    let ptr = baseAddress.advanced(by: byteOffset).assumingMemoryBound(to: Float.self)
                    return ptr.pointee
                }
                let y = data.withUnsafeBytes { bytes -> Float in
                    guard let baseAddress = bytes.baseAddress else { return 0 }
                    let ptr = baseAddress.advanced(by: byteOffset + bytesPerComponent).assumingMemoryBound(to: Float.self)
                    return ptr.pointee
                }
                let z = data.withUnsafeBytes { bytes -> Float in
                    guard let baseAddress = bytes.baseAddress else { return 0 }
                    let ptr = baseAddress.advanced(by: byteOffset + bytesPerComponent * 2).assumingMemoryBound(to: Float.self)
                    return ptr.pointee
                }

                vertices.append(SCNVector3(x, y, z))
            }

            guard !vertices.isEmpty else {
                print("No vertices extracted")
                return
            }

            // Deform vertices
            let baseRadius = sphereRadius
            let amp: Float = 2.0

            for i in 0..<vertices.count {
                let vertex = vertices[i]
                let length = sqrt(vertex.x * vertex.x + vertex.y * vertex.y + vertex.z * vertex.z)
                guard length > 0 else { continue }

                let nx = vertex.x / length
                let ny = vertex.y / length
                let nz = vertex.z / length

                // Noise-based deformation
                let noiseValue = noiseGen.noise3DWithTime(
                    nx * 1.5,
                    ny * 1.5,
                    nz * 1.5,
                    time: elapsedTime
                )

                var distance = baseRadius + bassFr * 0.8 + noiseValue * amp * trebleFr

                // Magnetic attraction to mouse/touch
                if mouseActive, let mousePos = mousePosition {
                    let vertexWorldPos = SCNVector3(
                        nx * baseRadius,
                        ny * baseRadius,
                        nz * baseRadius
                    )
                    let toMouse = SCNVector3(
                        mousePos.x - vertexWorldPos.x,
                        mousePos.y - vertexWorldPos.y,
                        mousePos.z - vertexWorldPos.z
                    )
                    let distToMouse = sqrt(toMouse.x * toMouse.x + toMouse.y * toMouse.y + toMouse.z * toMouse.z)

                    if distToMouse < 60.0 && distToMouse > 0.1 {
                        let force: Float = 40.0 / (distToMouse * distToMouse + 1.0)
                        let pullDirection = SCNVector3(
                            toMouse.x / distToMouse,
                            toMouse.y / distToMouse,
                            toMouse.z / distToMouse
                        )
                        let pullAmount = force * 0.1
                        let dot = pullDirection.x * nx + pullDirection.y * ny + pullDirection.z * nz
                        distance += pullAmount * max(0, dot)
                    }
                }

                // Add spike at 8 o'clock position
                let spikeDir = SCNVector3(
                    -sin(Float.pi / 6), // -0.5
                    -cos(Float.pi / 6), // -√3/2 ≈ -0.866
                    0
                )
                let alignment = max(0, nx * spikeDir.x + ny * spikeDir.y + nz * spikeDir.z)
                let spikeSharpness: Float = 300.0
                let spikeHeight: Float = 2.5
                let spikeFactor = pow(alignment, spikeSharpness)
                distance += spikeHeight * spikeFactor

                vertices[i] = SCNVector3(
                    nx * distance,
                    ny * distance,
                    nz * distance
                )
            }

            // Update geometry - create new position source from vertex data
            var vertexData = Data()
            for vertex in vertices {
                var x = vertex.x
                var y = vertex.y
                var z = vertex.z
                vertexData.append(contentsOf: withUnsafeBytes(of: &x) { Data($0) })
                vertexData.append(contentsOf: withUnsafeBytes(of: &y) { Data($0) })
                vertexData.append(contentsOf: withUnsafeBytes(of: &z) { Data($0) })
            }

            let newPositionSource = SCNGeometrySource(
                data: vertexData,
                semantic: .vertex,
                vectorCount: vertices.count,
                usesFloatComponents: true,
                componentsPerVector: 3,
                bytesPerComponent: MemoryLayout<Float>.size,
                dataOffset: 0,
                dataStride: MemoryLayout<Float>.size * 3
            )

            let elements = geometry.elements
            let newGeometry = SCNGeometry(sources: [newPositionSource], elements: elements)
            newGeometry.materials = geometry.materials

            sphereNode.geometry = newGeometry
            */
        }
    }
}


struct AnimatedGradientBackground: View {
    @State private var animate = false

    var body: some View {
        LinearGradient(
            colors: [
                Color(red: 0.10, green: 0.00, blue: 0.30),
                Color(red: 0.05, green: 0.15, blue: 0.50),
                Color(red: 0.02, green: 0.40, blue: 0.60),
                Color(red: 0.05, green: 0.10, blue: 0.30)
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
        .hueRotation(.degrees(animate ? 360 : 0)) // 色相をぐるっと回す
        .animation(
            .linear(duration: 30)   // ゆっくり Apple っぽく
                .repeatForever(autoreverses: false),
            value: animate
        )
        .onAppear {
            animate = true
        }
    }
}

struct ContentView: View {
    @StateObject private var audioAnalyzer = AudioAnalyzer()
    @State private var isRecording = false

    var body: some View {
        ZStack {
            AnimatedGradientBackground()
                .ignoresSafeArea()

            SceneViewContainer(audioAnalyzer: audioAnalyzer)
                .ignoresSafeArea()

            // Control buttons
            VStack {
                Spacer()
                HStack(spacing: 16) {
                    Button(action: {
                        if isRecording {
                            audioAnalyzer.stopAnalysis()
                            isRecording = false
                        } else {
                            audioAnalyzer.startMicrophoneAnalysis()
                            isRecording = true
                        }
                    }) {
                        Image(systemName: isRecording ? "mic.fill" : "mic.slash.fill")
                            .font(.title2)
                            .foregroundColor(.white)
                            .frame(width: 50, height: 50)
                            .background(isRecording ? Color.red.opacity(0.6) : Color.blue.opacity(0.6))
                            .clipShape(Circle())
                    }
                }
                .padding(.bottom, 40)
            }
        }
    }
}

