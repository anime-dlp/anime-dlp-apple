import SwiftUI
#if os(macOS)
import AppKit
#endif

struct AnimeContextMenuModifier: ViewModifier {
    let item: AnimeItem

    @EnvironmentObject var appState: AppState
    @State private var anchorFrame: CGRect = .zero

    func body(content: Content) -> some View {
        #if os(macOS)
        content
            .overlay {
                MacContextMenuOverlay(item: item, appState: appState)
            }
        #else
        let hasShikimoriId = !(item.shikimoriId?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let isFav = appState.isFavorite(item.shikimoriId)

        content
            .onGeometryChange(for: CGRect.self) { proxy in
                proxy.frame(in: .global)
            } action: { frame in
                anchorFrame = frame
            }
            .contextMenu {
                Button {
                    appState.quickWatch(item)
                } label: {
                    Label("Смотреть", systemImage: "play.fill")
                }
                .disabled(!hasShikimoriId)

                Button {
                    appState.quickDownloadAll(item)
                } label: {
                    Label("Скачать", systemImage: "arrow.down.circle")
                }
                .disabled(!hasShikimoriId)

                if let shikiURL = item.resolvedShikimoriURL {
                    Button {
                        PlatformShare.share(
                            items: [shikiURL],
                            sourceRect: anchorFrame,
                            afterContextMenuDismiss: true
                        )
                    } label: {
                        Label("Поделиться", systemImage: "square.and.arrow.up")
                    }
                }

                Divider()

                Button {
                    appState.toggleFavorite(item)
                } label: {
                    Label(
                        isFav ? "Убрать из избранного" : "Добавить в избранное",
                        systemImage: isFav ? "star.slash" : "star"
                    )
                }
                .disabled(!hasShikimoriId)
            }
        #endif
    }
}

#if os(macOS)
private struct MacContextMenuOverlay: NSViewRepresentable {
    let item: AnimeItem
    let appState: AppState

    func makeNSView(context: Context) -> ContextMenuNSView {
        let view = ContextMenuNSView()
        view.item = item
        view.appState = appState
        return view
    }

    func updateNSView(_ nsView: ContextMenuNSView, context: Context) {
        nsView.item = item
        nsView.appState = appState
    }
}

private final class ContextMenuNSView: NSView {
    var item: AnimeItem?
    weak var appState: AppState?
    private var lastClickPoint: NSPoint?

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard bounds.contains(convert(point, from: superview)),
              let event = NSApp.currentEvent else {
            return nil
        }
        let isContextClick =
            event.type == .rightMouseDown ||
            event.type == .rightMouseUp ||
            (event.type == .leftMouseDown && event.modifierFlags.contains(.control))
        return isContextClick ? self : nil
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let item, let appState else { return nil }
        lastClickPoint = convert(event.locationInWindow, from: nil)

        let hasShikimoriId = !(item.shikimoriId?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let isFav = appState.isFavorite(item.shikimoriId)

        let menu = NSMenu()
        menu.autoenablesItems = false

        menu.addItem(makeMenuItem(
            title: "Смотреть",
            symbolName: "play.fill",
            action: #selector(handleWatch),
            enabled: hasShikimoriId
        ))
        menu.addItem(makeMenuItem(
            title: "Скачать",
            symbolName: "arrow.down.circle",
            action: #selector(handleDownload),
            enabled: hasShikimoriId
        ))

        if item.resolvedShikimoriURL != nil {
            menu.addItem(makeMenuItem(
                title: "Поделиться",
                symbolName: "square.and.arrow.up",
                action: #selector(handleShare),
                enabled: true
            ))
        }

        menu.addItem(NSMenuItem.separator())

        menu.addItem(makeMenuItem(
            title: isFav ? "Убрать из избранного" : "Добавить в избранное",
            symbolName: isFav ? "star.slash" : "star",
            action: #selector(handleToggleFavorite),
            enabled: hasShikimoriId
        ))

        return menu
    }

    private func makeMenuItem(
        title: String,
        symbolName: String,
        action: Selector,
        enabled: Bool
    ) -> NSMenuItem {
        let menuItem = NSMenuItem(title: title, action: enabled ? action : nil, keyEquivalent: "")
        menuItem.target = self
        menuItem.isEnabled = enabled
        if let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: title) {
            let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
            menuItem.image = img.withSymbolConfiguration(config) ?? img
        }
        let visibilitySelector = NSSelectorFromString("setPreferredImageVisibility:")
        if menuItem.responds(to: visibilitySelector) {
            // NSMenuItemImageVisibilityVisible = 1 on macOS 27+; checked dynamically so Xcode 26 SDKs still compile.
            menuItem.setValue(1, forKey: "preferredImageVisibility")
        }
        return menuItem
    }

    @objc private func handleWatch() {
        guard let item, let appState else { return }
        Task { @MainActor in
            appState.quickWatch(item)
        }
    }

    @objc private func handleDownload() {
        guard let item, let appState else { return }
        Task { @MainActor in
            appState.quickDownloadAll(item)
        }
    }

    @objc private func handleShare() {
        guard let url = item?.resolvedShikimoriURL else { return }
        let pt = lastClickPoint ?? NSPoint(x: bounds.midX, y: bounds.midY)
        let anchorRect = NSRect(x: pt.x - 1, y: pt.y - 1, width: 2, height: 2)
        Task { @MainActor [weak self] in
            guard let self else { return }
            PlatformShare.share(items: [url], anchorView: self, anchorRect: anchorRect, delaySeconds: 0.08)
        }
    }

    @objc private func handleToggleFavorite() {
        guard let item, let appState else { return }
        Task { @MainActor in
            appState.toggleFavorite(item)
        }
    }
}
#endif

extension View {
    @ViewBuilder
    func animeContextMenu(item: AnimeItem?) -> some View {
        if let item {
            modifier(AnimeContextMenuModifier(item: item))
        } else {
            self
        }
    }
}
