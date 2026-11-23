import SwiftUI
import AppKit

/// Full-window image viewer for pasted/attached images. Click anywhere or press Esc to close.
@Observable
final class Lightbox {
    static let shared = Lightbox()
    var image: NSImage?
    func show(_ img: NSImage) { withAnimation(.easeOut(duration: 0.18)) { image = img } }
    func close() { withAnimation(.easeOut(duration: 0.15)) { image = nil } }
}

struct LightboxView: View {
    @State private var box = Lightbox.shared
    @FocusState private var focused: Bool

    var body: some View {
        if let img = box.image {
            ZStack {
                Color.black.opacity(0.82)
                Image(nsImage: img)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(maxWidth: img.size.width, maxHeight: img.size.height)   // never upscale past native size
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .shadow(color: .black.opacity(0.5), radius: 30)
                    .padding(40)
                    .onTapGesture {}   // clicking the image itself doesn't close
                VStack {
                    HStack {
                        Spacer()
                        Text("\(Int(img.size.width)) × \(Int(img.size.height))")
                            .font(Theme.font(Theme.baseSize - 4)).foregroundStyle(Theme.faint)
                        Button { box.close() } label: {
                            Image(systemName: "xmark").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text)
                                .frame(width: 30, height: 30).background(Circle().fill(Theme.surface2))
                        }
                        .buttonStyle(.plain).help("Close (Esc)")
                    }
                    Spacer()
                }
                .padding(14)
            }
            .contentShape(Rectangle())
            .onTapGesture { box.close() }
            .focusable()
            .focusEffectDisabled()
            .focused($focused)
            .onAppear { focused = true }
            .onKeyPress(.escape) { box.close(); return .handled }
            .onKeyPress(.space) { box.close(); return .handled }
            .transition(.opacity)
        }
    }
}
