import SwiftUI

#if os(macOS)
import AppKit
#else
import UIKit
#endif

private struct MainActorActivityItems: @unchecked Sendable {
    let items: [Any]
}

@MainActor
enum PlatformShare {
    #if os(macOS)
    private static var activePicker: NSSharingServicePicker?
    private static let pickerDelegate = PickerDelegate()

    private final class PickerDelegate: NSObject, NSSharingServicePickerDelegate {
        nonisolated func sharingServicePicker(
            _ sharingServicePicker: NSSharingServicePicker,
            didChoose service: NSSharingService?
        ) {
            let pickerId = ObjectIdentifier(sharingServicePicker)
            Task { @MainActor in
                if let current = PlatformShare.activePicker, ObjectIdentifier(current) == pickerId {
                    PlatformShare.activePicker = nil
                }
            }
        }
    }

    static func share(
        items: [Any],
        anchorView: NSView,
        anchorRect: NSRect,
        delaySeconds: Double = 0.05
    ) {
        guard !items.isEmpty else { return }
        let box = MainActorActivityItems(items: items)
        Task { @MainActor in
            if delaySeconds > 0 {
                try? await Task.sleep(nanoseconds: UInt64(delaySeconds * 1_000_000_000))
            }
            guard anchorView.window != nil else { return }
            let picker = NSSharingServicePicker(items: box.items)
            picker.delegate = pickerDelegate
            activePicker = picker
            picker.show(relativeTo: anchorRect, of: anchorView, preferredEdge: .minY)
        }
    }
    #endif

    static func share(items: [Any], sourceRect: CGRect? = nil, afterContextMenuDismiss: Bool = false) {
        guard !items.isEmpty else { return }
        #if os(macOS)
        guard let window = NSApp.keyWindow ?? NSApp.mainWindow,
              let contentView = window.contentView else { return }
        let anchorRect: NSRect
        if let sourceRect, sourceRect != .zero {
            let flippedY = contentView.isFlipped ? sourceRect.minY : (contentView.bounds.height - sourceRect.maxY)
            anchorRect = NSRect(x: sourceRect.minX, y: flippedY, width: sourceRect.width, height: sourceRect.height)
        } else {
            let screenPoint = NSEvent.mouseLocation
            let windowPoint = window.convertPoint(fromScreen: screenPoint)
            if window.frame.contains(screenPoint) {
                let viewPoint = contentView.convert(windowPoint, from: nil)
                anchorRect = NSRect(x: viewPoint.x - 1, y: viewPoint.y - 1, width: 2, height: 2)
            } else {
                anchorRect = NSRect(x: contentView.bounds.midX, y: contentView.bounds.midY, width: 1, height: 1)
            }
        }
        share(items: items, anchorView: contentView, anchorRect: anchorRect, delaySeconds: 0)
        #else
        let box = MainActorActivityItems(items: items)
        Task { @MainActor in
            if afterContextMenuDismiss {
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
            guard let window = activeKeyWindow(),
                  let rootVC = window.rootViewController else { return }

            var presenter = topPresenter(from: rootVC)
            for _ in 0..<10 {
                if !presenter.isBeingDismissed,
                   let next = presenter.presentedViewController,
                   next.isBeingDismissed {
                    try? await Task.sleep(nanoseconds: 50_000_000)
                    presenter = topPresenter(from: rootVC)
                } else {
                    break
                }
            }

            let activityVC = UIActivityViewController(activityItems: box.items, applicationActivities: nil)
            if let popover = activityVC.popoverPresentationController {
                let targetView = presenter.view ?? window
                popover.sourceView = targetView
                if let sourceRect, sourceRect != .zero {
                    popover.sourceRect = targetView.convert(sourceRect, from: window)
                } else {
                    popover.sourceRect = CGRect(
                        x: targetView.bounds.midX,
                        y: targetView.bounds.midY,
                        width: 1,
                        height: 1
                    )
                    popover.permittedArrowDirections = []
                }
            }
            presenter.present(activityVC, animated: true)
        }
        #endif
    }

    #if os(iOS)
    private static func activeKeyWindow() -> UIWindow? {
        let scenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
        let activeScene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first
        return activeScene?.windows.first(where: \.isKeyWindow) ?? activeScene?.windows.first
    }

    private static func topPresenter(from root: UIViewController) -> UIViewController {
        var current = root
        while let next = current.presentedViewController, !next.isBeingDismissed {
            current = next
        }
        return current
    }
    #endif
}
