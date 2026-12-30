//
//  PrintProgressButtonStyle.swift
//  OpenMiao
//
//  Created by megabits on 2026/05/18.
//

import SwiftUI

struct PrintProgressButtonStyle: ButtonStyle {
    let progress: Double
    let tint: Color
    @Environment(\.isEnabled) private var isEnabled

    init(progress: Double = 1.0, tint: Color = .accentColor) {
        self.progress = progress
        self.tint = tint
    }

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: 24)
            .padding(.vertical, 12)
            .background(progressBackground)
            .clipShape(Capsule())
            .opacity(isEnabled ? (configuration.isPressed ? 0.75 : 1.0) : 0.5)
            .animation(.linear(duration: 0.15), value: configuration.isPressed)
    }

    private var progressBackground: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                tint.opacity(0.25)
                tint
                    .frame(width: max(0, geo.size.width * progress))
                    .animation(.linear(duration: 0.3), value: progress)
            }
        }
    }
}
