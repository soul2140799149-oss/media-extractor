import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct SystemPasteButton: View {
    let onPaste: (String) -> Void

    var body: some View {
        ZStack {
            Label("粘贴并提取", systemImage: "doc.on.clipboard")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.brandGreen)
                .allowsHitTesting(false)
            PasteControlRepresentable(onPaste: onPaste)
                .opacity(0.011)
        }
        .frame(minWidth: 110, minHeight: 40)
        .accessibilityLabel("粘贴并提取")
    }
}

private struct PasteControlRepresentable: UIViewRepresentable {
    let onPaste: (String) -> Void

    func makeUIView(context: Context) -> PasteTargetView {
        PasteTargetView(onPaste: onPaste)
    }

    func updateUIView(_ uiView: PasteTargetView, context: Context) {
        uiView.onPaste = onPaste
    }
}

private final class PasteTargetView: UIView {
    var onPaste: (String) -> Void
    private let control: UIPasteControl

    init(onPaste: @escaping (String) -> Void) {
        self.onPaste = onPaste
        let configuration = UIPasteControl.Configuration()
        configuration.displayMode = .labelOnly
        control = UIPasteControl(configuration: configuration)
        super.init(frame: .zero)
        pasteConfiguration = UIPasteConfiguration(acceptableTypeIdentifiers: [
            UTType.plainText.identifier,
            UTType.url.identifier,
        ])
        control.target = self
        control.translatesAutoresizingMaskIntoConstraints = false
        addSubview(control)
        NSLayoutConstraint.activate([
            control.leadingAnchor.constraint(equalTo: leadingAnchor),
            control.trailingAnchor.constraint(equalTo: trailingAnchor),
            control.topAnchor.constraint(equalTo: topAnchor),
            control.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { nil }

    override func paste(itemProviders: [NSItemProvider]) {
        if let text = UIPasteboard.general.string, !text.isEmpty {
            onPaste(text)
            return
        }
        guard let provider = itemProviders.first(where: {
            $0.hasItemConformingToTypeIdentifier(UTType.plainText.identifier)
                || $0.hasItemConformingToTypeIdentifier(UTType.url.identifier)
        }) else { return }
        let type = provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier)
            ? UTType.plainText.identifier
            : UTType.url.identifier
        provider.loadItem(forTypeIdentifier: type, options: nil) { [weak self] item, _ in
            let text: String?
            if let string = item as? String { text = string }
            else if let url = item as? URL { text = url.absoluteString }
            else if let data = item as? Data { text = String(data: data, encoding: .utf8) }
            else { text = nil }
            guard let text, !text.isEmpty else { return }
            DispatchQueue.main.async { self?.onPaste(text) }
        }
    }
}
