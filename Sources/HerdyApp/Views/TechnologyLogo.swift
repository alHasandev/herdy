import AppKit
import HerdyCore
import SwiftUI

struct TechnologyLogo: View {
    let technology: SiteTechnology

    private static let logoBundle = Bundle.main.url(forResource: "Herdy_HerdyApp", withExtension: "bundle")
        .flatMap(Bundle.init(url:)) ?? .module

    private var assetName: String {
        let brand: String
        switch technology.name {
        case "Docker Compose": brand = "Docker"
        case "SvelteKit": brand = "Svelte"
        default: brand = technology.name.replacingOccurrences(of: " client", with: "")
        }
        return String(brand.lowercased().filter(\.isLetter))
    }

    private var image: NSImage? {
        let url = Self.logoBundle.url(forResource: assetName, withExtension: "png", subdirectory: "TechnologyLogos")
        return url.flatMap(NSImage.init(contentsOf:))
    }

    private var fallbackSymbol: String {
        switch technology.category {
        case .language: "chevron.left.forwardslash.chevron.right"
        case .framework: "square.stack.3d.up"
        case .styling: "paintbrush"
        case .data: "cylinder"
        case .tooling: "wrench.and.screwdriver"
        }
    }

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .renderingMode(.original)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 24, height: 24)
                    .frame(width: 36, height: 36)
                    .background(.white, in: RoundedRectangle(cornerRadius: 8))
            } else {
                Image(systemName: fallbackSymbol)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 36, height: 36)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: 8).strokeBorder(.separator)
        }
        .accessibilityHidden(true)
    }
}
