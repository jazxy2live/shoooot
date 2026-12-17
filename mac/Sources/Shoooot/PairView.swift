import AppKit
import CoreImage.CIFilterBuiltins
import ShooootCore
import SwiftUI

struct PairView: View {
    let model: AppModel
    let sendShortcut: String
    let showShortcut: String
    let close: () -> Void
    @ViewState private var copied = false

    var body: some View {
        Group {
            if let name = model.justPaired {
                paired(name)
            } else if let link = model.pairLink {
                code(link)
            } else if case .offline(let reason) = model.engine?.status {
                VStack(spacing: 8) {
                    Text("No network").font(.title2.bold())
                    Text(reason).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 236)
            } else {
                ProgressView().frame(maxWidth: .infinity, minHeight: 236)
            }
        }
        .padding(28)
        .frame(width: 520)
        .frame(minHeight: 300)
    }

    private func code(_ link: String) -> some View {
        HStack(alignment: .top, spacing: 28) {
            if let image = Self.qr(link) {
                Image(nsImage: image)
                    .interpolation(.none).resizable()
                    .frame(width: 208, height: 208)
                    .padding(14)
                    .background(.white, in: RoundedRectangle(cornerRadius: 14))
                    .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.primary.opacity(0.12)))
                    .accessibilityLabel("Pairing code")
            }
            VStack(alignment: .leading, spacing: 12) {
                Text("Get it on your phone").font(.title2.bold())
                Text("Use your phone's camera, then install the app from the page that opens. It comes already paired.")
                    .fixedSize(horizontal: false, vertical: true)
                Text(
                    model.engine?.isReachableFromAfar == true || AppModel.relay != nil
                        ? "Works on any network, mobile data too. Keep the code to yourself: it's the key to your Mac's printer."
                        : "This Mac is offline, so put both on the same Wi-Fi, or this Mac on your phone's hotspot. Keep the code to yourself: it's the key to your Mac's printer.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Waiting for your phone").foregroundStyle(.secondary)
                }
                Button(copied ? "Copied" : "Copy Pairing Link") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(link, forType: .string)
                    copied = true
                }
                .help("Opening this link on the phone also pairs it")
            }
            .frame(maxHeight: 236)
        }
    }

    private func paired(_ name: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            PrinterCar(distance: 0, isMoving: false, isPrinting: false)
                .frame(maxWidth: .infinity)
            Text("\(name) is paired").font(.title2.bold()).padding(.top, 14)
            Text("You won't need this window again. Here's all there is to it:")
                .foregroundStyle(.secondary).padding(.top, 2)

            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 16, verticalSpacing: 11) {
                tip("From your phone", "Share anything and tap **Shoot it**. The car brings it to the top right of your screen.")
                tip("To your phone", "Click files in Finder, or copy some text, and press **\(sendShortcut)**.")
                tip("The last 24 hours", "Press **\(showShortcut)**. After that things are deleted, unless you save them.")
            }
            .padding(.vertical, 20)

            HStack {
                LoginToggle()
                Spacer()
                Button("Done", action: close).keyboardShortcut(.defaultAction)
            }
        }
    }

    private func tip(_ title: String, _ words: LocalizedStringKey) -> some View {
        GridRow {
            Text(title).fontWeight(.semibold)
            Text(words).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private static func qr(_ text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage, let image = CIContext().createCGImage(output, from: output.extent)
        else { return nil }
        return NSImage(cgImage: image, size: output.extent.size)
    }
}
