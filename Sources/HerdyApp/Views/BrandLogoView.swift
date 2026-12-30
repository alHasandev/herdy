import AppKit
import SwiftUI

enum HerdyBrandAssets {
    private static let resourceBundle = Bundle.main.url(forResource: "Herdy_HerdyApp", withExtension: "bundle")
        .flatMap(Bundle.init(url:)) ?? .module

    static var appIconImage: NSImage? {
        resourceBundle.url(forResource: "HerdyAppIcon", withExtension: "png", subdirectory: "Branding")
            .flatMap(NSImage.init(contentsOf:))
    }

    static func menuBarImage(isActive: Bool) -> NSImage? {
        let name = isActive ? "HerdyMenuBarActive@2x" : "HerdyMenuBarIdle@2x"
        guard let url = resourceBundle.url(forResource: name, withExtension: "png", subdirectory: "Branding"),
              let image = NSImage(contentsOf: url) else {
            return nil
        }
        image.size = NSSize(width: 18, height: 18)
        image.isTemplate = true
        return image
    }
}

struct HerdyAppIconView: View {
    let size: CGFloat

    var body: some View {
        if let icon = HerdyBrandAssets.appIconImage {
            Image(nsImage: icon)
                .renderingMode(.original)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(width: size, height: size)
        } else {
            Image(systemName: "server.rack")
                .font(.system(size: size * 0.6))
                .foregroundStyle(Color.accentColor)
                .frame(width: size, height: size)
        }
    }
}

struct HerdyMenuBarIconView: View {
    let isActive: Bool

    var body: some View {
        if let icon = HerdyBrandAssets.menuBarImage(isActive: isActive) {
            Image(nsImage: icon)
        } else {
            Image(systemName: isActive ? "server.rack" : "bolt.horizontal.circle")
        }
    }
}
