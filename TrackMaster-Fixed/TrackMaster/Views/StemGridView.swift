import SwiftUI

// MARK: - Stem Grid View (2-row layout — reference style)

struct StemGridView: View {
    @EnvironmentObject var session: SessionManager

    var body: some View {
        if session.stems.isEmpty {
            VStack(spacing: 12) {
                Image(systemName: "waveform.path.ecg")
                    .font(.system(size: 40))
                    .foregroundColor(Theme.textSecondary.opacity(0.4))
                Text("Keine Stems geladen")
                    .font(.system(size: 14))
                    .foregroundColor(Theme.textSecondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let stems = session.stems
            let half = (stems.count + 1) / 2
            let row1 = Array(stems.prefix(half))
            let row2 = Array(stems.suffix(from: half))

            GeometryReader { geo in
                let spacing: CGFloat = 5
                let colCount = max(row1.count, row2.count)
                let totalSpacing = spacing * CGFloat(colCount - 1)
                let cardWidth = max(50, (geo.size.width - totalSpacing) / CGFloat(colCount))
                let rowHeight = (geo.size.height - spacing) / 2

                VStack(spacing: spacing) {
                    // Row 1
                    HStack(spacing: spacing) {
                        ForEach(row1) { stem in
                            StemFaderView(stem: stem, cardWidth: cardWidth, cardHeight: rowHeight)
                        }
                        // Fill empty slots if row2 has more
                        if row1.count < colCount {
                            ForEach(0..<(colCount - row1.count), id: \.self) { _ in
                                Color.clear.frame(width: cardWidth)
                            }
                        }
                    }
                    .frame(height: rowHeight)

                    // Row 2
                    HStack(spacing: spacing) {
                        ForEach(row2) { stem in
                            StemFaderView(stem: stem, cardWidth: cardWidth, cardHeight: rowHeight)
                        }
                        if row2.count < colCount {
                            ForEach(0..<(colCount - row2.count), id: \.self) { _ in
                                Color.clear.frame(width: cardWidth)
                            }
                        }
                    }
                    .frame(height: rowHeight)
                }
            }
        }
    }
}

// MARK: - Stem Fader (The colored block IS the volume control)

struct StemFaderView: View {
    @EnvironmentObject var session: SessionManager
    let stem: Stem
    let cardWidth: CGFloat
    let cardHeight: CGFloat

    @State private var isDragging = false

    var body: some View {
        let buttonAreaHeight: CGFloat = 32

        VStack(spacing: 0) {
            // Label above the block
            Text(stem.displayName.uppercased())
                .font(.system(size: 9, weight: .bold, design: .monospaced))
                .foregroundColor(Theme.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .frame(height: 14)

            // The fader block
            GeometryReader { geo in
                let blockHeight = geo.size.height
                let fillableHeight = blockHeight - buttonAreaHeight
                let fillHeight = CGFloat(stem.volume) * fillableHeight

                ZStack(alignment: .bottom) {
                    // Dark background
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color(hex: 0x161618))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(
                                    isDragging ? stem.category.color.opacity(0.5) : Color(hex: 0x252528),
                                    lineWidth: 1
                                )
                        )

                    // Colored volume fill from bottom
                    VStack(spacing: 0) {
                        Spacer()

                        Rectangle()
                            .fill(fillColor)
                            .frame(height: max(0, fillHeight))
                            .animation(.interactiveSpring(response: 0.15, dampingFraction: 0.85), value: stem.volume)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 8))

                    // M / S buttons at bottom
                    HStack(spacing: 3) {
                        Button {
                            session.toggleStemMute(stem)
                        } label: {
                            Text("M")
                                .font(.system(size: 10, weight: .heavy, design: .monospaced))
                                .frame(maxWidth: .infinity, minHeight: 24)
                                .background(
                                    stem.isMuted
                                        ? Color.red.opacity(0.85)
                                        : Color.black.opacity(0.35)
                                )
                                .foregroundColor(stem.isMuted ? .white : Color(hex: 0x777777))
                                .cornerRadius(4)
                        }
                        .buttonStyle(.plain)

                        Button {
                            session.toggleStemSolo(stem)
                        } label: {
                            Text("S")
                                .font(.system(size: 10, weight: .heavy, design: .monospaced))
                                .frame(maxWidth: .infinity, minHeight: 24)
                                .background(
                                    stem.isSoloed
                                        ? Color.yellow.opacity(0.85)
                                        : Color.black.opacity(0.35)
                                )
                                .foregroundColor(stem.isSoloed ? .black : Color(hex: 0x777777))
                                .cornerRadius(4)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 4)
                    .padding(.bottom, 4)
                    .zIndex(2)
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 1)
                        .onChanged { value in
                            isDragging = true
                            let yFromBottom = blockHeight - value.location.y - buttonAreaHeight
                            let newVolume = Float(max(0, min(1, yFromBottom / fillableHeight)))
                            session.setStemVolume(stem, volume: newVolume)
                        }
                        .onEnded { _ in
                            isDragging = false
                        }
                )
            }
        }
        .frame(width: cardWidth)
    }

    private var fillColor: LinearGradient {
        if stem.isMuted {
            return LinearGradient(
                colors: [Color.red.opacity(0.7), Color.red.opacity(0.4)],
                startPoint: .top, endPoint: .bottom
            )
        }
        return LinearGradient(
            colors: [stem.category.color.opacity(0.95), stem.category.color.opacity(0.6)],
            startPoint: .top, endPoint: .bottom
        )
    }
}
