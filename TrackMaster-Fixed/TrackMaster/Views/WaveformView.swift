import SwiftUI

// MARK: - Waveform View (Clean single-color display)

struct WaveformView: View {
    @EnvironmentObject var session: SessionManager

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                // Background
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color(hex: 0x0E0E10))

                // Waveform bars — single color (cyan/primary)
                if !session.waveformSamples.isEmpty {
                    Canvas { context, size in
                        let samples = session.waveformSamples
                        let count = samples.count
                        guard count > 0 else { return }

                        let barWidth: CGFloat = 2
                        let gap: CGFloat = 1
                        let totalBarWidth = barWidth + gap
                        let barCount = Int(size.width / totalBarWidth)
                        let step = max(1, count / barCount)
                        let centerY = size.height / 2

                        for i in 0..<barCount {
                            let sampleIdx = min(i * step, count - 1)
                            let sample = CGFloat(samples[sampleIdx])
                            let h = max(2, sample * size.height * 0.85)

                            let x = CGFloat(i) * totalBarWidth

                            let fraction = Double(i) / Double(barCount)
                            let playedFraction = session.duration > 0 ? session.currentPosition / session.duration : 0
                            
                            // Gespielt = heller, nicht gespielt = dunkler
                            let color: Color = fraction <= playedFraction ? Theme.primary : Theme.primary.opacity(0.35)

                            let rect = CGRect(x: x, y: centerY - h / 2, width: barWidth, height: h)
                            context.fill(Path(roundedRect: rect, cornerRadius: 1), with: .color(color))
                        }
                    }
                    .padding(.horizontal, 4)
                } else {
                    Text("Keine Wellenform")
                        .font(.system(size: 12))
                        .foregroundColor(Theme.textSecondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                }

                // Playhead
                if session.duration > 0 {
                    let xPos = (session.currentPosition / session.duration) * geo.size.width
                    Rectangle()
                        .fill(Color.red)
                        .frame(width: 2)
                        .offset(x: xPos)
                        .shadow(color: Color.red.opacity(0.6), radius: 4)
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let fraction = max(0, min(1, value.location.x / geo.size.width))
                        session.seek(to: fraction * session.duration)
                    }
            )
        }
    }
}
