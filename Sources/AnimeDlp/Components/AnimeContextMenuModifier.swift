import SwiftUI

struct AnimeContextMenuModifier: ViewModifier {
    let item: AnimeItem

    @EnvironmentObject var appState: AppState

    func body(content: Content) -> some View {
        let hasShikimoriId = !(item.shikimoriId?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let isFav = appState.isFavorite(item.shikimoriId)

        content.contextMenu {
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
                ShareLink(item: shikiURL, subject: Text(item.title), message: Text(item.title)) {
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
    }
}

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
