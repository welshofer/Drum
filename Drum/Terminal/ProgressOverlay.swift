import SwiftUI

/// The thin line for a program's progress, drawn over the mirrored picture as
/// SwiftTerm draws its own.
struct ProgressOverlay: View {
    let mirror: TerminalMirror

    var body: some View {
        if let progress = mirror.progress {
            Canvas { context, size in
                if let track = progress.track { context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(cgColor: track))) }
                let bar = CGRect(x: progress.start * size.width, y: 0, width: progress.width * size.width, height: size.height)
                context.fill(Path(bar), with: .color(Color(cgColor: progress.colour)))
            }
            .frame(height: 2)
            .allowsHitTesting(false)
        }
    }
}
