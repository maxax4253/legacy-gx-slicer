import AppKit
import GXSlicerCore
import RealityKit
import SwiftUI

/// The 3D bed that fills the window.
struct BedView: View {
    @Environment(AppState.self) private var state
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let colors = Theme.scene(dark: scheme == .dark)
        RealityView { content in
            content.camera = .virtual
            let root = Entity()
            root.name = "root"
            root.addChild(BedScene.makeStage())
            let holder = Entity()
            holder.name = "modelHolder"
            root.addChild(holder)
            root.addChild(state.previewScene.root)
            let cam = PerspectiveCamera()
            cam.name = "camera"
            cam.camera.fieldOfViewInDegrees = OrbitCamera.fieldOfViewDegrees
            cam.camera.near = 1
            cam.camera.far = 6000
            root.addChild(cam)
            content.add(root)
        } update: { content in
            guard let root = content.entities.first(where: { $0.name == "root" }) else { return }
            if let stage = root.findEntity(named: "stage") {
                BedScene.applyColors(colors, to: stage)
            }
            if let cam = root.findEntity(named: "camera") {
                cam.look(at: state.camera.target, from: state.camera.position, relativeTo: nil)
            }
            updateModel(in: root, colors: colors)
            updateCutPlane(in: root)
            let previewing = state.isPreviewing
            root.findEntity(named: "modelHolder")?.isEnabled = !previewing
            state.previewScene.root.isEnabled = previewing
            if previewing {
                state.previewScene.show(upTo: state.previewLayer, hidden: state.previewHidden,
                                        single: state.previewSingleLayer)
            }
        }
        .background(Color(nsColor: colors.background))
        .overlay { SceneInput(state: state) }
    }

    /// The cut tool's see-through plane, level at the cut height across the selected model.
    private func updateCutPlane(in root: Entity) {
        let existing = root.findEntity(named: "cutPlane") as? ModelEntity
        guard let plane = state.cutPlane else {
            existing?.isEnabled = false
            return
        }
        let entity: ModelEntity
        if let existing {
            entity = existing
        } else {
            var m = UnlitMaterial(color: NSColor(Theme.accent))
            m.blending = .transparent(opacity: .init(floatLiteral: 0.55))
            entity = ModelEntity(mesh: .generateBox(width: 1, height: 1, depth: 1), materials: [m])
            entity.name = "cutPlane"
            root.addChild(entity)
        }
        entity.isEnabled = true
        entity.position = BedScene.scenePoint(plane.centre)
        entity.scale = [plane.size.x, 0.3, plane.size.y]
    }

    private func updateModel(in root: Entity, colors: Theme.SceneColors) {
        guard let holder = root.findEntity(named: "modelHolder") else { return }
        let ids = Set(state.models.map { $0.id.uuidString })
        for child in holder.children where !ids.contains(child.name) {
            child.removeFromParent()
        }
        let overlapping = state.overlappingIDs
        let several = state.models.count > 1
        for model in state.models {
            let name = model.id.uuidString
            let entity: ModelEntity
            if let existing = holder.findEntity(named: name) as? ModelEntity {
                entity = existing
            } else {
                entity = ModelEntity(mesh: model.renderMesh, materials: [])
                entity.name = name
                holder.addChild(entity)
            }
            let bad = !model.placed.canPrint || overlapping.contains(model.id)
            let color = bad ? colors.modelOutside
                : (several && model.id != state.selectedID) ? colors.modelOther : colors.model
            entity.model?.materials = [BedScene.modelMaterial(color: color)]
            entity.transform = BedScene.sceneTransform(model.placed.transform)

            // Red overhang layer, a child so it follows the model.
            let overlay = entity.children.first(where: { $0.name == "overhangs" }) as? ModelEntity
            if let mesh = state.overhangMeshes[model.id], state.showsOverhangs {
                if let overlay {
                    if overlay.model?.mesh !== mesh { overlay.model?.mesh = mesh }
                    overlay.isEnabled = true
                } else {
                    let o = ModelEntity(mesh: mesh, materials: [BedScene.overhangMaterial])
                    o.name = "overhangs"
                    entity.addChild(o)
                }
            } else {
                overlay?.isEnabled = false
            }
        }
    }
}

/// Turns mouse and trackpad input into camera moves, and in the Move tool into model drags.
///
/// Drag or two-finger swipe orbits; pinch or mouse wheel zooms;
/// right-drag, Option-drag, Shift-drag or Shift + two-finger swipe pans; double-click goes home.
/// With the Move tool, dragging the model slides it across the bed.
struct SceneInput: NSViewRepresentable {
    let state: AppState

    func makeNSView(context: Context) -> InputView {
        let v = InputView()
        v.state = state
        return v
    }

    func updateNSView(_ v: InputView, context: Context) {
        v.state = state
    }

    @MainActor
    final class InputView: NSView {
        weak var state: AppState?
        /// While dragging a model: the height of the grab point and where it last met that plane.
        private var grab: (z: Float, last: SIMD3<Float>)?

        override var acceptsFirstResponder: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        private func camera(_ change: (inout OrbitCamera) -> Void) {
            guard let state else { return }
            var c = state.camera
            change(&c)
            state.camera = c
        }

        /// The ray under the mouse, in printer space.
        private func ray(for event: NSEvent) -> Ray? {
            guard let state, bounds.width > 0, bounds.height > 0 else { return nil }
            let p = convert(event.locationInWindow, from: nil)
            // NSView y runs bottom-up unless flipped; the camera wants top-down.
            let y = isFlipped ? p.y : bounds.height - p.y
            return state.camera.ray(x: Float(p.x), y: Float(y),
                                    width: Float(bounds.width), height: Float(bounds.height)).inPrinterSpace
        }

        override func keyDown(with event: NSEvent) {
            // Delete / forward delete removes the selected model (only while the 3D view has the
            // keyboard, so it can't fire while typing a number in a panel).
            if let state, !state.isPreviewing, state.model != nil,
               event.specialKey == .delete || event.specialKey == .deleteForward {
                state.removeModel()
                return
            }
            guard let state, state.isPreviewing else { return super.keyDown(with: event) }
            switch event.specialKey {
            case .upArrow?, .rightArrow?: state.stepPreview(event.modifierFlags.contains(.shift) ? 10 : 1)
            case .downArrow?, .leftArrow?: state.stepPreview(event.modifierFlags.contains(.shift) ? -10 : -1)
            default: super.keyDown(with: event)
            }
        }

        override func mouseDown(with event: NSEvent) {
            window?.makeFirstResponder(self)
            grab = nil
            if event.clickCount == 2 {
                camera { $0.apply(.home) }
                return
            }
            guard let state, !state.isPreviewing,
                  !event.modifierFlags.contains(.option), !event.modifierFlags.contains(.shift),
                  let r = ray(for: event), let hit = pick(r) else { return }
            if state.pickingFlatFace {
                state.layFlat(model: hit.id, triangle: hit.triangle)
                return
            }
            state.select(model: hit.id)
            guard state.tool == .move else { return }
            let point = r.at(hit.t)
            grab = (point.z, point)
            NSCursor.closedHand.push()
        }

        /// The nearest model under the ray.
        private func pick(_ r: Ray) -> (id: UUID, t: Float, triangle: Int)? {
            guard let state else { return nil }
            var best: (id: UUID, t: Float, triangle: Int)?
            for m in state.models {
                if let h = m.placed.hit(r), best == nil || h.t < best!.t { best = (m.id, h.t, h.triangle) }
            }
            return best
        }

        override func resetCursorRects() {
            if state?.pickingFlatFace == true { addCursorRect(bounds, cursor: .crosshair) }
        }

        override func mouseDragged(with event: NSEvent) {
            if let g = grab {
                guard let r = ray(for: event), let p = r.hitPlane(z: g.z) else { return }
                var d = p - g.last
                d.z = 0
                // Keep a runaway drag (ray nearly parallel to the bed) from flinging the model.
                let limit: Float = 60
                if simd_length(d) > limit { d = simd_normalize(d) * limit }
                state?.dragModel(by: d)
                grab = (g.z, g.last + d)
                return
            }
            let dx = Float(event.deltaX), dy = Float(event.deltaY)
            if event.modifierFlags.contains(.option) || event.modifierFlags.contains(.shift) {
                camera { $0.pan(dx: dx, dy: dy) }
            } else {
                camera { $0.orbit(dx: dx, dy: dy) }
            }
        }

        override func mouseUp(with event: NSEvent) {
            if grab != nil {
                grab = nil
                NSCursor.pop()
                state?.endDrag()
            }
        }

        /// Right-drag pans; a right-click without dragging on a model opens its menu.
        private var rightDown: NSPoint?

        override func rightMouseDown(with event: NSEvent) {
            window?.makeFirstResponder(self)
            rightDown = event.locationInWindow
        }

        override func rightMouseDragged(with event: NSEvent) {
            if let start = rightDown, hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y) > 3 {
                rightDown = nil
            }
            camera { $0.pan(dx: Float(event.deltaX), dy: Float(event.deltaY)) }
        }

        override func rightMouseUp(with event: NSEvent) {
            defer { rightDown = nil }
            guard rightDown != nil, let state, !state.isPreviewing, let r = ray(for: event), let hit = pick(r) else { return }
            state.select(model: hit.id)
            let menu = NSMenu()
            let id = hit.id
            menu.addItem(ClosureMenuItem("Duplicate") { state.select(model: id); state.duplicateModel() })
            menu.addItem(ClosureMenuItem("Lay Flat") { state.select(model: id); state.layFlatAutomatically() })
            menu.addItem(ClosureMenuItem("Repair Mesh") { state.repairModel(id) })
            menu.addItem(.separator())
            menu.addItem(ClosureMenuItem("Delete") { state.removeModel(id) })
            NSMenu.popUpContextMenu(menu, with: event, for: self)
        }

        override func otherMouseDragged(with event: NSEvent) { rightMouseDragged(with: event) }

        override func scrollWheel(with event: NSEvent) {
            let dx = Float(event.scrollingDeltaX), dy = Float(event.scrollingDeltaY)
            if event.hasPreciseScrollingDeltas {
                if event.modifierFlags.contains(.shift) {
                    camera { $0.pan(dx: dx, dy: dy) }
                } else {
                    camera { $0.orbit(dx: -dx, dy: -dy) }
                }
            } else {
                camera { $0.zoom(factor: pow(0.9, dy)) }
            }
        }

        override func magnify(with event: NSEvent) {
            let m = Float(event.magnification)
            camera { $0.zoom(factor: 1 / max(0.2, 1 + m)) }
        }
    }
}

/// A menu item that runs a closure.
final class ClosureMenuItem: NSMenuItem {
    private let run: () -> Void
    init(_ title: String, _ run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
    }
    required init(coder: NSCoder) { fatalError("not used") }
    @objc private func fire() { run() }
}
