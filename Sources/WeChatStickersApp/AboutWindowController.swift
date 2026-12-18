import AppKit
import WeChatStickersCore

/// Small custom About window (native AppKit) shown from the panel's settings
/// menu.
final class AboutWindow: NSWindow {
    override func cancelOperation(_ sender: Any?) {
        close()
    }
}

final class AboutWindowController: NSObject, NSWindowDelegate {
    static let shared = AboutWindowController()

    private(set) var window: AboutWindow?

    func show() {
        if window == nil {
            window = makeWindow()
        }
        guard let window else { return }
        window.center()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func close() {
        window?.close()
    }

    private func makeWindow() -> AboutWindow {
        let size = NSSize(width: 360, height: 360)
        let window = AboutWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "关于 \(AppIdentity.appName)"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.backgroundColor = .windowBackgroundColor
        window.delegate = self
        window.setContentSize(size)

        let container = NSView(frame: NSRect(origin: .zero, size: size))
        window.contentView = container

        let iconView = NSImageView()
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.image = NSApp.applicationIconImage
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.imageAlignment = .alignCenter
        container.addSubview(iconView)

        let titleLabel = NSTextField(labelWithString: AppIdentity.appName)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = .systemFont(ofSize: 20, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.alignment = .center
        container.addSubview(titleLabel)

        let versionLabel = NSTextField(labelWithString: "版本 \(AppIdentity.version)（\(AppIdentity.build)）")
        versionLabel.translatesAutoresizingMaskIntoConstraints = false
        versionLabel.font = .systemFont(ofSize: 11, weight: .regular)
        versionLabel.textColor = .secondaryLabelColor
        versionLabel.alignment = .center
        container.addSubview(versionLabel)

        let descriptionLabel = NSTextField(wrappingLabelWithString: "轻量的 macOS 状态栏小工具\n查看微信最近表情，直接拖到其他应用")
        descriptionLabel.translatesAutoresizingMaskIntoConstraints = false
        descriptionLabel.font = .systemFont(ofSize: 12, weight: .regular)
        descriptionLabel.textColor = .labelColor
        descriptionLabel.alignment = .center
        descriptionLabel.maximumNumberOfLines = 0
        descriptionLabel.lineBreakMode = .byWordWrapping
        container.addSubview(descriptionLabel)

        let privacyLabel = NSTextField(wrappingLabelWithString: "原生 Swift + AppKit 构建\n所有数据仅在本机读取，不联网、不上传")
        privacyLabel.translatesAutoresizingMaskIntoConstraints = false
        privacyLabel.font = .systemFont(ofSize: 11, weight: .regular)
        privacyLabel.textColor = .tertiaryLabelColor
        privacyLabel.alignment = .center
        privacyLabel.maximumNumberOfLines = 0
        privacyLabel.lineBreakMode = .byWordWrapping
        container.addSubview(privacyLabel)

        let okButton = NSButton(title: "好", target: self, action: #selector(okClicked))
        okButton.translatesAutoresizingMaskIntoConstraints = false
        okButton.bezelStyle = .rounded
        okButton.controlSize = .regular
        okButton.font = .systemFont(ofSize: 12, weight: .regular)
        okButton.keyEquivalent = "\r"
        container.addSubview(okButton)

        NSLayoutConstraint.activate([
            iconView.topAnchor.constraint(equalTo: container.topAnchor, constant: 30),
            iconView.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 96),
            iconView.heightAnchor.constraint(equalToConstant: 96),

            titleLabel.topAnchor.constraint(equalTo: iconView.bottomAnchor, constant: 12),
            titleLabel.centerXAnchor.constraint(equalTo: container.centerXAnchor),

            versionLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 4),
            versionLabel.centerXAnchor.constraint(equalTo: container.centerXAnchor),

            descriptionLabel.topAnchor.constraint(equalTo: versionLabel.bottomAnchor, constant: 14),
            descriptionLabel.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 28),
            descriptionLabel.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -28),

            privacyLabel.topAnchor.constraint(equalTo: descriptionLabel.bottomAnchor, constant: 10),
            privacyLabel.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 28),
            privacyLabel.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -28),

            okButton.topAnchor.constraint(equalTo: privacyLabel.bottomAnchor, constant: 16),
            okButton.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            okButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 72),
            okButton.bottomAnchor.constraint(lessThanOrEqualTo: container.bottomAnchor, constant: -18)
        ])

        return window
    }

    @objc private func okClicked() {
        close()
    }
}
