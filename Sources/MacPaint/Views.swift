import AppKit
import PaintCore
import SwiftUI

struct ContentView: View {
    @ObservedObject var store: DocumentStore

    var body: some View {
        VStack(spacing: 0) {
            ToolbarView(store: store)
            Divider()
            HStack(spacing: 0) {
                CanvasRepresentable(store: store)
                    .frame(minWidth: 400, minHeight: 300)
                Divider()
                LayerPanel(store: store)
                    .frame(width: 250)
            }
            Divider()
            StatusBar(store: store)
        }
    }
}

struct CanvasRepresentable: NSViewRepresentable {
    let store: DocumentStore

    func makeNSView(context: Context) -> CanvasContainerView { CanvasContainerView(store: store) }

    func updateNSView(_ nsView: CanvasContainerView, context: Context) {}
}

// MARK: Toolbar

struct ToolbarView: View {
    @ObservedObject var store: DocumentStore

    private var strokeColor: Binding<Color> {
        Binding(get: { Color(cgColor: store.style.strokeColor.cgColor) },
                set: { store.style.strokeColor = $0.rgba })
    }

    private var fillEnabled: Binding<Bool> {
        Binding(get: { store.style.fillColor != nil },
                set: { store.style.fillColor = $0 ? RGBAColor(red: 1, green: 0.85, blue: 0.3) : nil })
    }

    private var fillColor: Binding<Color> {
        Binding(get: { Color(cgColor: (store.style.fillColor ?? .white).cgColor) },
                set: { store.style.fillColor = $0.rgba })
    }

    static let swatches: [RGBAColor] = [
        RGBAColor(red: 0, green: 0, blue: 0), RGBAColor(red: 0.5, green: 0.5, blue: 0.5), RGBAColor(red: 1, green: 1, blue: 1),
        RGBAColor(red: 0.85, green: 0.1, blue: 0.1), RGBAColor(red: 1, green: 0.55, blue: 0), RGBAColor(red: 1, green: 0.85, blue: 0),
        RGBAColor(red: 0.1, green: 0.65, blue: 0.2), RGBAColor(red: 0.1, green: 0.35, blue: 0.9), RGBAColor(red: 0.5, green: 0.2, blue: 0.75),
        RGBAColor(red: 0.55, green: 0.33, blue: 0.15),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 14) {
                Picker("Tool", selection: $store.tool) {
                    ForEach(Tool.allCases) { tool in
                        Image(systemName: tool.symbol)
                            .accessibilityLabel(tool.title)
                            .help("\(tool.title) (\(String(tool.key).uppercased()))")
                            .tag(tool)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .accessibilityIdentifier("toolbar.tool")

                if store.tool == .brush {
                    Picker("Brush", selection: $store.brushKind) {
                        ForEach(BrushKind.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .fixedSize()
                    .help("Pencil: hard thin line · Brush: soft wide stroke · Pen: calligraphy nib")
                    .accessibilityIdentifier("toolbar.brushKind")
                }

                Spacer()

                Picker("Units", selection: Binding(get: { store.unit }, set: { store.setUnit($0) })) {
                    ForEach(MeasureUnit.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .fixedSize()
                .help("Units for rulers and new measurements")
                .accessibilityIdentifier("toolbar.units")

                if let mmPerUnit = store.unit.millimetres {
                    HStack(spacing: 4) {
                        Text("1 px =")
                        TextField("Scale", value: Binding(get: { store.scale / mmPerUnit },
                                                          set: { store.setScale($0 * mmPerUnit) }),
                                  format: .number.precision(.significantDigits(1...6)))
                            .textFieldStyle(.roundedBorder)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 64)
                            .accessibilityIdentifier("toolbar.scale")
                        Text(store.unit.rawValue)
                    }
                    .help("Scale for rulers and measure labels: how many \(store.unit.rawValue) one canvas pixel represents")
                }

                Button { store.zoomOut() } label: { Image(systemName: "minus.magnifyingglass") }
                    .help("Zoom Out (⌘-)")
                Text("\(Int((store.zoom * 100).rounded()))%")
                    .monospacedDigit()
                    .frame(width: 44)
                    .accessibilityIdentifier("toolbar.zoom")
                Button { store.zoomIn() } label: { Image(systemName: "plus.magnifyingglass") }
                    .help("Zoom In (⌘=)")
                Button("100%") { store.actualSize() }
                Button { store.zoomToFit() } label: { Image(systemName: "arrow.up.left.and.arrow.down.right") }
                    .help("Zoom to Fit (⌘9)")
            }

            HStack(spacing: 14) {
                ColorPicker("Colour", selection: strokeColor, supportsOpacity: true)
                HStack(spacing: 4) {
                    ForEach(Self.swatches, id: \.self) { color in
                        Button { store.style.strokeColor = color } label: {
                            Circle()
                                .fill(Color(cgColor: color.cgColor))
                                .overlay(Circle().stroke(Color.secondary.opacity(0.6), lineWidth: 1))
                                .overlay(Circle().stroke(Color.accentColor, lineWidth: 2).padding(-3)
                                    .opacity(store.style.strokeColor == color ? 1 : 0))
                                .frame(width: 16, height: 16)
                        }
                        .buttonStyle(.plain)
                        .help("Use this colour")
                    }
                }
                Divider().frame(height: 18)
                Toggle("Fill", isOn: fillEnabled)
                if store.style.fillColor != nil {
                    ColorPicker("Fill colour", selection: fillColor, supportsOpacity: true).labelsHidden()
                }
                Stepper("Width \(Int(store.style.lineWidth))", value: $store.style.lineWidth, in: 1...40)
                    .fixedSize()
                Stepper("Text \(Int(store.style.fontSize))", value: $store.style.fontSize, in: 8...200, step: 2)
                    .fixedSize()
                Spacer()
            }
        }
        .controlSize(.small)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }
}

extension Color {
    var rgba: RGBAColor {
        let c = NSColor(self).usingColorSpace(.sRGB) ?? .black
        return RGBAColor(red: c.redComponent, green: c.greenComponent, blue: c.blueComponent, alpha: c.alphaComponent)
    }
}

// MARK: Layers

struct LayerPanel: View {
    @ObservedObject var store: DocumentStore

    private var activeLayer: Binding<UUID?> {
        Binding(get: { store.model.activeLayerID }, set: { if let id = $0 { store.setActiveLayer(id) } })
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Layers").font(.headline)
                Spacer()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)

            List(selection: activeLayer) {
                // Top of the paint order is shown first.
                ForEach(store.model.layers.reversed()) { layer in
                    LayerRow(store: store, layer: layer).tag(layer.id)
                }
                .onMove { store.moveLayersInDisplayOrder(from: $0, to: $1) }
            }
            .listStyle(.inset)
            .accessibilityIdentifier("layers.list")

            Divider()
            HStack(spacing: 10) {
                Button { store.addLayer() } label: { Image(systemName: "plus") }
                    .help("New Layer").accessibilityIdentifier("layer.add").testAnchor("layer.add")
                Button { store.deleteLayer(store.model.activeLayerID) } label: { Image(systemName: "minus") }
                    .help("Delete Layer").accessibilityIdentifier("layer.delete").testAnchor("layer.delete")
                    .disabled(store.model.layers.count <= 1)
                Button { store.moveLayer(store.model.activeLayerID, up: true) } label: { Image(systemName: "arrow.up") }
                    .help("Move Layer Up").accessibilityIdentifier("layer.up").testAnchor("layer.up")
                    .disabled(store.model.activeLayerIndex == store.model.layers.count - 1)
                Button { store.moveLayer(store.model.activeLayerID, up: false) } label: { Image(systemName: "arrow.down") }
                    .help("Move Layer Down").accessibilityIdentifier("layer.down").testAnchor("layer.down")
                    .disabled(store.model.activeLayerIndex == 0)
                Spacer()
            }
            .buttonStyle(.borderless)
            .padding(8)
        }
    }
}

struct LayerRow: View {
    @ObservedObject var store: DocumentStore
    let layer: Layer
    @State private var isRenaming = false
    @State private var draftName = ""
    @FocusState private var nameFocused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Button { store.setLayerVisible(layer.id, !layer.isVisible) } label: {
                Image(systemName: layer.isVisible ? "eye" : "eye.slash").frame(width: 18)
            }
            .help(layer.isVisible ? "Hide Layer" : "Show Layer")
            .accessibilityIdentifier("layer.visibility.\(layer.name)")
            .testAnchor("layer.visibility.\(layer.name)")
            Button { store.setLayerLocked(layer.id, !layer.isLocked) } label: {
                Image(systemName: layer.isLocked ? "lock.fill" : "lock.open").frame(width: 18)
            }
            .help(layer.isLocked ? "Unlock Layer" : "Lock Layer")
            .accessibilityIdentifier("layer.lock.\(layer.name)")
            .testAnchor("layer.lock.\(layer.name)")

            if isRenaming {
                TextField("Layer name", text: $draftName)
                    .textFieldStyle(.roundedBorder)
                    .focused($nameFocused)
                    .onSubmit(commitRename)
                    .onChange(of: nameFocused) { _, focused in if !focused { commitRename() } }
                    .onExitCommand { isRenaming = false }
                    .accessibilityIdentifier("layer.renameField")
                    .testAnchor("layer.renameField")
            } else {
                Text(layer.name)
                    .foregroundStyle(layer.isVisible ? .primary : .secondary)
                    .onTapGesture(count: 2, perform: startRename)
                    .testAnchor("layer.name.\(layer.name)")
            }
            Spacer()
            Text("\(layer.objects.count)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .help("Objects on this layer")
        }
        .buttonStyle(.borderless)
        .onReceive(store.$renamingLayerID) { id in
            if id == layer.id {
                store.renamingLayerID = nil
                startRename()
            }
        }
        .contextMenu {
            Button("Rename…", action: startRename)
            Button("Delete Layer") { store.deleteLayer(layer.id) }.disabled(store.model.layers.count <= 1)
        }
    }

    private func startRename() {
        draftName = layer.name
        isRenaming = true
        DispatchQueue.main.async { nameFocused = true }
    }

    private func commitRename() {
        guard isRenaming else { return }
        isRenaming = false
        if draftName != layer.name { store.renameLayer(layer.id, to: draftName) }
    }
}

// MARK: Status bar

struct StatusBar: View {
    @ObservedObject var store: DocumentStore

    var body: some View {
        HStack(spacing: 16) {
            if let p = store.cursorDocPoint {
                Text("\(store.formatValue(p.x)), \(store.formatValue(p.y)) \(store.unit.rawValue)").monospacedDigit()
            } else {
                Text("—")
            }
            if let length = store.displayedLength {
                Text("Length: \(store.format(length))")
                    .monospacedDigit()
                    .accessibilityIdentifier("status.length")
                    .testAnchor("status.length")
            }
            if let object = store.selectedObject {
                Text("Selected: \(object.kindName)")
            }
            if !store.statusMessage.isEmpty {
                Text(store.statusMessage).foregroundStyle(.secondary)
            }
            Spacer()
            Text("Layer: \(store.model.activeLayer?.name ?? "—")")
            Text("\(Int(store.model.canvasWidth)) × \(Int(store.model.canvasHeight)) px")
                .foregroundStyle(.secondary)
        }
        .font(.callout)
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
    }
}

// MARK: UI-test anchors

/// Frames of tagged SwiftUI controls in window coordinates, recorded only while the UI test runs
/// so it can click them with real mouse events.
enum TestAnchors {
    static var enabled = false
    static var frames: [String: CGRect] = [:]
}

private struct TestAnchor: ViewModifier {
    let id: String

    func body(content: Content) -> some View {
        if TestAnchors.enabled {
            content.background(GeometryReader { g in
                Color.clear
                    .onAppear { TestAnchors.frames[id] = g.frame(in: .global) }
                    .onChange(of: g.frame(in: .global)) { _, f in TestAnchors.frames[id] = f }
                    .onDisappear { TestAnchors.frames[id] = nil }
            })
        } else {
            content
        }
    }
}

extension View {
    func testAnchor(_ id: String) -> some View { modifier(TestAnchor(id: id)) }
}
