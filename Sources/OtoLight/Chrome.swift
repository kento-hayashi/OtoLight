import SwiftUI

// ガラスの部品と、タイトルバーまでつながる背景。自作アプリ Layer と同じ見た目にそろえた。

extension View {
    @ViewBuilder func glassButton(prominent: Bool = false) -> some View {
        if #available(macOS 26.0, *) {
            if prominent { buttonStyle(.glassProminent) } else { buttonStyle(.glass) }
        } else {
            if prominent { buttonStyle(.borderedProminent) } else { buttonStyle(.bordered) }
        }
    }
}

struct Backdrop: View {
    private struct Blur: NSViewRepresentable {
        func makeNSView(context: Context) -> NSVisualEffectView {
            let view = NSVisualEffectView()
            view.material = .sidebar
            view.blendingMode = .behindWindow
            view.state = .active
            return view
        }
        func updateNSView(_ view: NSVisualEffectView, context: Context) {}
    }

    var body: some View {
        ZStack {
            Blur()
            Color(nsColor: .windowBackgroundColor).opacity(0.28)
            LinearGradient(colors: [.blue.opacity(0.10), .clear, .indigo.opacity(0.07)], startPoint: .topLeading, endPoint: .bottomTrailing)
        }.ignoresSafeArea()
    }
}
