//
//  QRCodeImage.swift
//  Pairfoil
//
//  A QR code for a link, so a phone can open it with its camera instead of
//  someone typing a store address on it.
//

import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI

nonisolated enum QRCode {
    /// The code's modules as a bitmap, one pixel each; nil if the text
    /// doesn't fit a QR code.
    static func image(for text: String) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        // Medium recovery: still scans off a dim or glossy screen.
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        return CIContext().createCGImage(output, from: output.extent)
    }
}

struct QRCodeImage: View {
    let url: URL
    var size: CGFloat = 112

    var body: some View {
        Group {
            if let image = QRCode.image(for: url.absoluteString) {
                // Nearest-neighbour keeps the modules sharp when scaled up.
                Image(decorative: image, scale: 1)
                    .interpolation(.none)
                    .resizable()
                    .padding(8)
            } else {
                Image(systemName: "qrcode").font(.largeTitle).foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        // Black on white in either appearance: cameras read a dark code on
        // light far better than the reverse.
        .background(.white, in: .rect(cornerRadius: 8, style: .continuous))
        .accessibilityLabel(Text("QR code for \(url.host() ?? url.absoluteString)"))
    }
}
