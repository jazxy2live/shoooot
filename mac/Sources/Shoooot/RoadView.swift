import AppKit
import ShooootCore
import SwiftUI

struct PrintActions {
    var copy: (ShelfItem) -> Void
    var open: (ShelfItem) -> Void
    var save: ([ShelfItem]) -> Void
    var keep: (ShelfItem) -> Void
    var reveal: ([ShelfItem]) -> Void
    var remove: ([ShelfItem]) -> Void
    var dragBegan: () -> Void
    var dragEnded: (_ dropped: Bool) -> Void
    var close: () -> Void
    var sendCopied: () -> Void
    var pair: () -> Void
    var settings: () -> Void
}

/// The car at the left, and behind it everything it has printed, newest nearest.
struct RoadView: View {
    let model: AppModel
    let stage: Stage
    let actions: PrintActions

    private var items: [ShelfItem] { model.shelf.items.filter { stage.printed.contains($0.id) } }
    private var picked: [ShelfItem] { items.filter { model.selection.contains($0.id) } }

    var body: some View {
        let groups = Shelf.groups(of: items)
        let width = RoadLayout.width(of: groups, stage.progress)

        HStack(alignment: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                car
                controls.frame(height: RoadLayout.roadHeight).opacity(stage.mode == .catching && !stage.isWaiting ? 0 : 1)
            }
            .frame(width: PrinterCar.size.width)
            .zIndex(1)

            if stage.mode == .everything, items.isEmpty {
                emptySlip
            } else if width > stage.maxPrints {
                ScrollView(.horizontal, showsIndicators: false) { row(groups) }
                    .frame(width: stage.maxPrints)
            } else {
                row(groups).frame(width: width, alignment: .leading)
            }
        }
        // A long row runs off the screen, like the road.
        .padding(.trailing, width > stage.maxPrints ? 0 : RoadLayout.edge)
        .background(alignment: .bottom) {
            // Runs off the edge of the screen, where the car came from.
            UnevenRoundedRectangle(topLeadingRadius: 8, bottomLeadingRadius: 8)
                .fill(Color.road)
                .frame(height: RoadLayout.roadHeight)
                .padding(.leading, 6)
                .shadow(color: .black.opacity(0.3), radius: 6, y: 3)
                .opacity(stage.isSpeedingAway ? 0 : 1)
        }
        .offset(x: stage.offset)
        .padding(.bottom, RoadLayout.bottomRoom)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        .environment(\.colorScheme, .light)
    }

    private var car: some View {
        PrinterCar(distance: stage.distance, isMoving: stage.isMoving, isPrinting: stage.isPrinting)
            .compositingGroup()
            .shadow(color: .black.opacity(0.25), radius: 5, y: 2)
            .overlay {
                ItemHandle(
                    dragged: { picked.isEmpty ? items : picked }, fileURL: model.shelf.fileURL, actions: actions,
                    menu: { items.isEmpty ? nil : ItemMenu.build(for: items, actions: actions) })
            }
            .help(items.count > 1 ? "Drag me to take all \(items.count)" : "")
            .background(alignment: .bottomTrailing) { if stage.isSpeedingAway { dust } }
            .overlay(alignment: .topLeading) { if let words = stage.bubble { bubble(words) } }
    }

    private func bubble(_ words: String) -> some View {
        Text(words)
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(Color.ink)
            .multilineTextAlignment(.leading)
            .lineLimit(3)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 11).padding(.vertical, 7)
            .background(alignment: .bottomLeading) {
                ZStack(alignment: .bottomLeading) {
                    RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.paper)
                    Path { path in
                        path.move(to: CGPoint(x: 0, y: 0))
                        path.addLine(to: CGPoint(x: 14, y: 0))
                        path.addLine(to: CGPoint(x: 10, y: 8))
                        path.closeSubpath()
                    }
                    .fill(Color.paper).frame(width: 14, height: 8).offset(x: 60, y: 7.5)
                }
                .compositingGroup()
                .shadow(color: .black.opacity(0.25), radius: 4, y: 2)
            }
            .frame(width: 176, height: 60, alignment: .bottomLeading)
            .offset(x: 2, y: -4)
            .allowsHitTesting(false)
            .transition(.scale(scale: 0.7, anchor: .bottom).combined(with: .opacity))
    }

    /// The streaks from the logo, trailing behind.
    private var dust: some View {
        VStack(alignment: .leading, spacing: 13) {
            ForEach([70.0, 110, 54], id: \.self) { length in
                Capsule()
                    .fill(LinearGradient(colors: [.white.opacity(0.95), .white.opacity(0)], startPoint: .leading, endPoint: .trailing))
                    .frame(width: length, height: 5)
            }
        }
        .offset(x: 116, y: -34)
    }

    private var controls: some View {
        HStack(spacing: 2) {
            RoadButton(symbol: "xmark", label: "Put away", action: actions.close)
            RoadButton(symbol: "gearshape.fill", label: "Settings", action: actions.settings)
            Spacer(minLength: 0)
            if stage.isWaiting {
                Button(action: actions.sendCopied) {
                    Text("Send what I copied")
                        .font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.ink)
                        .padding(.horizontal, 10).frame(height: 21)
                        .background(.white, in: Capsule())
                }
                .buttonStyle(.plain)
                .padding(.trailing, 8)
            }
        }
        .padding(.leading, 12)
    }

    private func row(_ groups: [[ShelfItem]]) -> some View {
        HStack(alignment: .bottom, spacing: 0) {
            ForEach(groups, id: \.last!.id) { group in
                GroupView(group: group, model: model, stage: stage, actions: actions)
                    .padding(.trailing, group == groups.last ? 0 : RoadLayout.groupGap * (stage.progress[group.last!.id] ?? 0))
            }
        }
    }

    private var emptySlip: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                if let reason = model.engine?.problem {
                    Text("Can't hear your phone").font(.system(size: 14, weight: .semibold))
                    Text(reason).foregroundStyle(Color.ink.opacity(0.65))
                } else if model.isPaired {
                    Text("Nothing here yet").font(.system(size: 14, weight: .semibold))
                    Text("On your phone, tap Share, then Shoot it.").foregroundStyle(Color.ink.opacity(0.65))
                } else {
                    Text("Pair your phone").font(.system(size: 14, weight: .semibold))
                    Text("Then whatever you shoot from it gets printed here.").foregroundStyle(Color.ink.opacity(0.65))
                    Button("Show Code", action: actions.pair).controlSize(.small).padding(.top, 2)
                }
            }
            .font(.system(size: 12))
            .foregroundStyle(Color.ink)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 16)
            .frame(width: RoadLayout.emptySlip, alignment: .leading)
            .background(Color.paper, in: SlipShape())
            .shadow(color: .black.opacity(0.22), radius: 4, y: 2)
            Color.clear.frame(height: RoadLayout.roadHeight)
        }
        .padding(.leading, RoadLayout.gap)
    }
}

private struct RoadButton: View {
    let symbol: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(.white.opacity(0.8))
                .frame(width: 28, height: RoadLayout.roadHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }
}

/// Things that arrived together. The button on the road takes all of them at once, or just the picked ones.
private struct GroupView: View {
    let group: [ShelfItem]
    let model: AppModel
    let stage: Stage
    let actions: PrintActions
    @ViewState private var isHovering = false

    private var ids: [String] { group.map(\.id) }
    /// How many have all their bytes, and so can be dragged.
    private var here: Int { group.count { $0.isReady } }
    private var isOut: Bool { group.contains { stage.progress[$0.id] == 1 } }
    /// Everything picked, if any of it is in this group.
    private var picked: [ShelfItem] {
        guard !model.selection.isDisjoint(with: ids) else { return [] }
        return model.shelf.items.filter { model.selection.contains($0.id) }
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 0) {
            HStack(alignment: .bottom, spacing: 0) {
                ForEach(group) { item in
                    let progress = stage.progress[item.id] ?? 0
                    PrintView(item: item, model: model, stage: stage, actions: actions)
                        // The print stays still while the car drives away from it, so it appears from its far end.
                        .frame(width: (RoadLayout.width(of: item) + RoadLayout.gap) * progress, alignment: .trailing)
                        .clipShape(Rectangle().inset(by: progress < 1 ? 0 : -24))
                        .transition(.opacity)
                }
            }
            .frame(height: RoadLayout.printHeight, alignment: .bottom)

            label
                .fixedSize()
                .opacity(isOut ? 1 : 0)
                .frame(height: RoadLayout.roadHeight)
                // Beside the car, so it stays in view however long the row gets.
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .clipped()
                .overlay {
                    ItemHandle(
                        dragged: { picked.isEmpty ? group : picked }, fileURL: model.shelf.fileURL, actions: actions,
                        onHover: { isHovering = $0 },
                        menu: { ItemMenu.build(for: picked.isEmpty ? group : picked, actions: actions) })
                }
                .help(group.count > 1 ? "Drag this to where you want them" : "")
        }
        .frame(width: RoadLayout.width(of: group, stage.progress), alignment: .trailing)
    }

    private var label: some View {
        HStack(spacing: 5) {
            if here < group.count {
                Text(group.count == 1 ? "On its way" : "\(here) of \(group.count) here").monospacedDigit().fontWeight(.semibold).foregroundStyle(.white)
            } else if group.count > 1 {
                HStack(spacing: 5) {
                    Image(systemName: "hand.draw.fill").font(.system(size: 10))
                    Text(picked.isEmpty ? "Drag all \(group.count)" : "Drag \(picked.count) picked").monospacedDigit()
                }
                .fontWeight(.semibold)
                .foregroundStyle(isHovering || !picked.isEmpty ? .white : Color.ink)
                .padding(.horizontal, 9).frame(height: 21)
                .background(isHovering || !picked.isEmpty ? Color.signal : .white, in: Capsule())
            } else {
                Text(summary).fontWeight(.semibold).foregroundStyle(.white)
            }
            TimelineView(.periodic(from: .now, by: 20)) { context in
                Text(age(at: context.date)).foregroundStyle(.white.opacity(0.6))
            }
        }
        .font(.system(size: 11))
        .padding(.leading, RoadLayout.gap)
    }

    private var summary: String {
        switch group[0].meta.kind {
        case .image: "1 image"
        case .file: "1 file"
        case .text: "1 note"
        case .link: "1 link"
        }
    }

    private func age(at now: Date) -> String {
        let minutes = Int(now.timeIntervalSince(group[0].arrivedAt) / 60)
        if minutes < 1 { return "now" }
        return minutes < 60 ? "\(minutes)m ago" : "\(minutes / 60)h ago"
    }
}

/// One thing, on paper.
private struct PrintView: View {
    let item: ShelfItem
    let model: AppModel
    let stage: Stage
    let actions: PrintActions
    @ViewState private var isHovering = false

    private var isSelected: Bool { model.selection.contains(item.id) }
    private var isCopied: Bool { stage.copied == item.id }
    private var isKept: Bool { stage.kept.contains(item.id) }

    private var saveButton: some View {
        PrintButton(
            symbol: isKept ? "tray.and.arrow.down.fill" : "arrow.down.to.line",
            label: isKept ? "Saved to Downloads" : "Save to Downloads, so it isn't deleted after 24 hours"
        ) { if !isKept { actions.keep(item) } }
        .padding(5)
    }

    var body: some View {
        face
            .foregroundStyle(Color.ink)
            .frame(width: RoadLayout.width(of: item), height: height)
            .overlay { handle }
            .overlay { if !item.isReady { arriving } }
            .overlay(alignment: .bottomLeading) { if item.hasFile, item.isReady { tick } }
            .overlay(alignment: .bottomTrailing) { if item.hasFile, item.isReady, isHovering || isKept { saveButton } }
            .overlay(alignment: item.hasFile ? .topTrailing : .bottom) {
                // A link always shows what it can do. Everything else waits for the mouse.
                if item.isReady, isHovering || isCopied || item.meta.kind == .link { controls }
            }
            .shadow(color: .black.opacity(0.22), radius: 4, y: 2)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(spoken)
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { click() }
            .accessibilityAction(named: "Copy") { actions.copy(item) }
            .accessibilityAction(named: "Open") { actions.open(item) }
            .accessibilityAction(named: "Save to Downloads") { if item.hasFile { actions.keep(item) } }
            .accessibilityAction(named: "Remove") { actions.remove([item]) }
    }

    private var height: CGFloat { item.meta.kind == .link ? 112 : RoadLayout.printHeight }

    @ViewBuilder private var face: some View {
        switch item.meta.kind {
        case .image:
            Color.clear
                .overlay(alignment: .top) {
                    if let image = item.thumb.flatMap(NSImage.init(data:)) {
                        Image(nsImage: image).resizable().scaledToFill()
                    } else {
                        Image(systemName: "photo").font(.system(size: 22)).frame(maxHeight: .infinity)
                    }
                }
                .clipped()
                .padding(3)
                .background(Color.paper)
                .clipShape(RoundedRectangle(cornerRadius: 3))
                .overlay { outline(RoundedRectangle(cornerRadius: 3)) }
        case .file:
            VStack(spacing: 7) {
                Image(nsImage: NSWorkspace.shared.icon(for: .init(filenameExtension: fileExtension) ?? .data))
                    .resizable().frame(width: 44, height: 44)
                Text(item.meta.name).font(.system(size: 11, weight: .medium)).lineLimit(2).truncationMode(.middle)
                    .multilineTextAlignment(.center)
                Text(Int64(item.meta.size), format: .byteCount(style: .file))
                    .font(.system(size: 10)).foregroundStyle(Color.ink.opacity(0.6))
            }
            .padding(8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.paper)
            .clipShape(RoundedRectangle(cornerRadius: 3))
            .overlay { outline(RoundedRectangle(cornerRadius: 3)) }
        case .text:
            Text(item.meta.text?.trimmingCharacters(in: .whitespacesAndNewlines).prefix(600) ?? "")
                .font(.system(size: 11, design: .monospaced)).lineSpacing(2)
                .padding(.horizontal, 11).padding(.top, 10).padding(.bottom, 12)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(Color.paper)
                .clipShape(SlipShape())
                .overlay { outline(SlipShape()) }
        case .link:
            VStack(alignment: .leading, spacing: 3) {
                Text(host).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Text(rest).font(.system(size: 10, design: .monospaced)).foregroundStyle(Color.ink.opacity(0.6))
                    .lineLimit(2).truncationMode(.middle)
            }
            .padding(.horizontal, 11).padding(.top, 11)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Color.paper)
            .clipShape(SlipShape())
            .overlay { outline(SlipShape()) }
        }
    }

    private func outline(_ shape: some InsettableShape) -> some View {
        shape.strokeBorder(isSelected ? Color.signal : .black.opacity(0.08), lineWidth: isSelected ? 3 : 1)
    }

    private var fileExtension: String { (item.meta.name as NSString).pathExtension }

    private var host: String {
        let host = item.link?.host() ?? item.meta.text ?? ""
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    private var rest: String {
        guard let link = item.link else { return "" }
        let path = link.path() + (link.query().map { "?\($0)" } ?? "")
        return path.isEmpty || path == "/" ? link.absoluteString : path
    }

    private var handle: some View {
        ItemHandle(
            dragged: { isSelected ? model.shelf.items.filter { model.selection.contains($0.id) } : [item] },
            fileURL: model.shelf.fileURL, actions: actions,
            onClick: click,
            onDoubleClick: { if item.hasFile { actions.open(item) } },
            onHover: { isHovering = $0 },
            menu: {
                let picked = model.shelf.items.filter { model.selection.contains($0.id) }
                return ItemMenu.build(for: isSelected ? picked : [item], actions: actions)
            })
    }

    /// The preview is here and the real thing is close behind.
    private var arriving: some View {
        ZStack(alignment: .bottom) {
            RoundedRectangle(cornerRadius: 3).fill(.white.opacity(0.45))
            ZStack(alignment: .leading) {
                Capsule().fill(Color.ink.opacity(0.25))
                GeometryReader { space in
                    Capsule().fill(Color.signal)
                        .frame(width: max(5, space.size.width * (model.shelf.progress[item.id] ?? 0)))
                        .animation(.linear(duration: 0.15), value: model.shelf.progress[item.id])
                }
            }
            .frame(height: 5)
            .padding(9)
        }
        .allowsHitTesting(false)
    }

    /// Always showing, so it's plain that prints can be picked.
    private var tick: some View {
        ZStack {
            Circle().fill(isSelected ? Color.signal : .black.opacity(0.28))
            Circle().strokeBorder(.white, lineWidth: 1.5)
            if isSelected {
                Image(systemName: "checkmark").font(.system(size: 9, weight: .black)).foregroundStyle(.white)
            }
        }
        .frame(width: 19, height: 19)
        .padding(7)
        .allowsHitTesting(false)
    }

    @ViewBuilder private var controls: some View {
        if item.hasFile {
            HStack(spacing: 2) {
                PrintButton(symbol: isCopied ? "checkmark" : "doc.on.doc", label: "Copy") { actions.copy(item) }
                PrintButton(symbol: "xmark", label: "Remove") { actions.remove([item]) }
            }
            .padding(5)
        } else {
            HStack(spacing: 6) {
                if item.meta.kind == .link {
                    SlipButton(title: "Open", symbol: "safari") { actions.open(item) }
                } else if isHovering, item.linkInText != nil {
                    SlipButton(title: "Open link", symbol: "safari") { actions.open(item) }
                }
                SlipButton(
                    title: isCopied ? "Copied" : "Copy", symbol: isCopied ? "checkmark" : "doc.on.doc", isDone: isCopied
                ) { actions.copy(item) }
            }
            .padding(.bottom, 14)
        }
    }

    /// Links are for opening and words for copying. Pictures and files are for dragging, so a click picks them.
    private func click() {
        if item.meta.kind == .link {
            actions.open(item)
        } else if !item.hasFile {
            actions.copy(item)
        } else if isSelected {
            model.selection.remove(item.id)
        } else {
            model.selection.insert(item.id)
        }
    }

    private var spoken: String {
        guard item.hasFile else { return item.meta.text ?? "" }
        return "\(item.meta.kind == .image ? "Image" : "File") \(item.meta.name)" + (item.isReady ? "" : ", arriving")
    }
}

private struct PrintButton: View {
    let symbol: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 22, height: 22)
                .background(Color.ink.opacity(0.85), in: Circle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityHidden(true)
    }
}

private struct SlipButton: View {
    let title: String
    let symbol: String
    var isDone = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 10).frame(height: 26)
                .background(isDone ? Color.signal : Color.ink, in: Capsule())
                .fixedSize()
        }
        .buttonStyle(.plain)
        .accessibilityHidden(true)
    }
}

@MainActor
enum ItemMenu {
    static func build(for items: [ShelfItem], actions: PrintActions) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let files = items.filter { $0.hasFile && $0.isReady }
        if items.count == 1, let item = items.first, item.isReady {
            let noun = switch item.meta.kind {
            case .image: "Copy Image"
            case .file: "Copy File"
            case .text: "Copy Text"
            case .link: "Copy Link"
            }
            menu.addItem(ActionItem(noun) { actions.copy(item) })
            if item.meta.kind != .text {
                menu.addItem(ActionItem(item.link == nil ? "Open" : "Open in Browser") { actions.open(item) })
            } else if item.linkInText != nil {
                menu.addItem(ActionItem("Open Link") { actions.open(item) })
            }
        }
        if !files.isEmpty {
            menu.addItem(ActionItem(files.count == 1 ? "Save to Downloads" : "Save \(files.count) to Downloads") {
                actions.save(files)
            })
            menu.addItem(ActionItem("Show in Finder") { actions.reveal(files) })
        }
        menu.addItem(.separator())
        menu.addItem(ActionItem(items.count == 1 ? "Remove" : "Remove \(items.count) Items") { actions.remove(items) })
        return menu
    }
}

private final class ActionItem: NSMenuItem {
    private let run: () -> Void

    init(_ title: String, run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(choose), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) { fatalError("not used") }

    @objc private func choose() { run() }
}
