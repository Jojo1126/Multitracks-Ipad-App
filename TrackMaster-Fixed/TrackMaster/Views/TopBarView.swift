import SwiftUI

// MARK: - Top Bar View (DAW-style toolbar — all functions)

struct TopBarView: View {
    @EnvironmentObject var session: SessionManager
    @Binding var showFileImporter: Bool
    @Binding var showSettings: Bool

    var body: some View {
        HStack(spacing: 0) {
            // === LEFT: Transport cluster ===
            HStack(spacing: 6) {
                // Import
                toolbarButton(icon: "plus.circle.fill", color: Theme.primary, size: 20) {
                    showFileImporter = true
                }

                dividerBar

                // Previous track
                toolbarButton(icon: "backward.end.fill", color: Theme.textSecondary, size: 16) {
                    session.previousSetlistSong()
                }
                .opacity(session.currentSetlistID != nil ? 1 : 0.3)

                // Stop
                toolbarButton(icon: "stop.fill", color: Theme.stopRed, size: 18) {
                    session.stop()
                }

                // Play / Pause
                toolbarButton(
                    icon: session.isPlaying ? "pause.fill" : "play.fill",
                    color: session.isPlaying ? Theme.pauseAmber : Theme.playGreen,
                    size: 22
                ) {
                    session.togglePlayPause()
                }

                // Next track
                toolbarButton(icon: "forward.end.fill", color: Theme.textSecondary, size: 16) {
                    session.nextSetlistSong()
                }
                .opacity(session.currentSetlistID != nil ? 1 : 0.3)

                dividerBar

                // Time display
                Text(formatTime(session.currentPosition))
                    .font(.system(size: 13, weight: .medium, design: .monospaced))
                    .foregroundColor(Theme.textPrimary)
                Text("/")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(Theme.textDim)
                Text(formatTime(session.duration))
                    .font(.system(size: 13, weight: .medium, design: .monospaced))
                    .foregroundColor(Theme.textSecondary)
            }
            .padding(.leading, 10)

            Spacer()

            // === CENTER: Song info (constrained width) ===
            if let song = session.currentSong {
                HStack(spacing: 8) {
                    Text(song.name)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(Theme.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: 160)

                    // BPM with +/- controls
                    HStack(spacing: 2) {
                        Button {
                            session.setBPM(session.detectedBPM - 1)
                        } label: {
                            Image(systemName: "minus")
                                .font(.system(size: 8, weight: .bold))
                                .foregroundColor(Theme.bpmGold)
                                .frame(width: 18, height: 22)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        HStack(spacing: 2) {
                            Image(systemName: "metronome")
                                .font(.system(size: 8))
                            Text("\(Int(session.detectedBPM))")
                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                        }
                        .foregroundColor(Theme.bpmGold)

                        Button {
                            session.setBPM(session.detectedBPM + 1)
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 8, weight: .bold))
                                .foregroundColor(Theme.bpmGold)
                                .frame(width: 18, height: 22)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 4)
                    .padding(.vertical, 2)
                    .background(Theme.bpmGold.opacity(0.12))
                    .cornerRadius(4)

                    HStack(spacing: 2) {
                        Image(systemName: "music.note")
                            .font(.system(size: 8))
                        Text("\(session.detectedKey) \(session.detectedMode)")
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                    }
                    .foregroundColor(Theme.keyPurple)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 3)
                    .background(Theme.keyPurple.opacity(0.12))
                    .cornerRadius(4)

                    if session.pitchSemitones != 0 {
                        Text("\(session.pitchSemitones > 0 ? "+" : "")\(session.pitchSemitones)")
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundColor(.orange)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 3)
                            .background(Color.orange.opacity(0.12))
                            .cornerRadius(4)
                    }

                    if !session.stems.isEmpty {
                        Text("\(session.stems.count) St")
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundColor(Theme.primary)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 3)
                            .background(Theme.primary.opacity(0.12))
                            .cornerRadius(4)
                    }
                }
            } else {
                Text("Kein Song geladen")
                    .font(.system(size: 14))
                    .foregroundColor(Theme.textDim)
            }

            Spacer()

            // === RIGHT: Tools ===
            HStack(spacing: 6) {
                // Re-separate
                toolbarButton(icon: "waveform.badge.magnifyingglass", color: Theme.textSecondary, size: 17) {
                    session.separateStems()
                }
                .opacity(session.currentSong != nil ? 1 : 0.3)

                // Metronome
                toolbarButton(
                    icon: "metronome.fill",
                    color: session.metronomeEnabled ? Theme.primary : Theme.textDim,
                    size: 18
                ) {
                    session.toggleMetronome()
                }

                dividerBar

                // Settings
                toolbarButton(icon: "gearshape.fill", color: Theme.textSecondary, size: 18) {
                    showSettings = true
                }
            }
            .padding(.trailing, 10)
        }
        .padding(.vertical, 10)
        .padding(.top, 4)
        .background(
            LinearGradient(
                colors: [Theme.topBarStart, Theme.topBarEnd],
                startPoint: .top,
                endPoint: .bottom
            )
        )
    }

    private var dividerBar: some View {
        Rectangle()
            .fill(Theme.textDim.opacity(0.3))
            .frame(width: 1, height: 22)
            .padding(.horizontal, 4)
    }

    private func toolbarButton(icon: String, color: Color, size: CGFloat, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: size))
                .foregroundColor(color)
                .frame(width: 32, height: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func formatTime(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds >= 0 else { return "0:00" }
        let mins = Int(seconds) / 60
        let secs = Int(seconds) % 60
        return String(format: "%d:%02d", mins, secs)
    }
}
