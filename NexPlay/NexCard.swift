import SwiftUI
import UIKit

// 10.5.18: in-game tools as a card on iPad, without UISheetPresentationController.
// iPadOS 27.3 can lay a detent sheet out forever when the keyboard opens in it (six watchdog kills on 2026-12-22,
// main thread in -[UISheetPresentationController _handleKeyboardNotification:] and its layout). A full-screen
// presentation with a clear background has no sheet controller, and SwiftUI moves the card for the keyboard itself.
// iPhone keeps the normal sheets.

@MainActor
enum NexCard {
    static var isUsed: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    /// The controller for an in-game tool: a card on iPad, a half/full-height sheet on iPhone.
    static func controller<Content: View>(_ content: Content, halfHeight: Bool = true) -> UIViewController {
        guard isUsed else {
            let host = UIHostingController(rootView: content)
            host.modalPresentationStyle = .pageSheet
            if halfHeight, let sheet = host.sheetPresentationController {
                sheet.detents = [.medium(), .large()]
                sheet.prefersGrabberVisible = true
            }
            return host
        }
        let host = UIHostingController(rootView: NexCardView(width: 700, height: 820) { content })
        host.modalPresentationStyle = .overFullScreen
        host.modalTransitionStyle = .crossDissolve
        host.view.backgroundColor = .clear
        return host
    }
}

/// The dimmed background and the card. A tap beside the card closes it.
struct NexCardView<Content: View>: View {
    @Environment(\.dismiss) private var dismiss
    let width: CGFloat
    let height: CGFloat
    @ViewBuilder let content: () -> Content

    var body: some View {
        ZStack {
            Color.black.opacity(0.45)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { dismiss() }
                .accessibilityHidden(true)
            content()
                .frame(maxWidth: width, maxHeight: height)
                .background(Color(uiColor: .secondarySystemBackground))
                .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
                .padding(16)
        }
    }
}

extension View {
    /// A small value sheet: a card on iPad, a sheet of `height` on iPhone.
    @ViewBuilder
    func nexSheet<Item: Identifiable, Sheet: View>(item: Binding<Item?>, height: CGFloat,
                                                   @ViewBuilder content: @escaping (Item) -> Sheet) -> some View {
        if NexCard.isUsed {
            fullScreenCover(item: item) { value in
                NexCardView(width: 460, height: height) { content(value) }
                    .presentationBackground(.clear)
            }
        } else {
            sheet(item: item) { value in content(value).presentationDetents([.height(height)]) }
        }
    }

    @ViewBuilder
    func nexSheet<Sheet: View>(isPresented: Binding<Bool>, height: CGFloat,
                               @ViewBuilder content: @escaping () -> Sheet) -> some View {
        if NexCard.isUsed {
            fullScreenCover(isPresented: isPresented) {
                NexCardView(width: 460, height: height) { content() }
                    .presentationBackground(.clear)
            }
        } else {
            sheet(isPresented: isPresented) { content().presentationDetents([.height(height)]) }
        }
    }
}
