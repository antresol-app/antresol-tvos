import SwiftUI

/// The design's segmented pill: options in a dark glass capsule, the selected one drawn
/// as a white pill with black text. Selection changes when an option is clicked, not when
/// it gains focus, so moving focus through the control (for example up from a grid)
/// never reloads content by accident.
struct SegmentedPill<Value: Hashable>: View {
    struct Option: Identifiable {
        let value: Value
        let title: String
        var id: Value { value }
    }

    let options: [Option]
    @Binding var selection: Value
    /// What the whole control is for («View»), read before its options by VoiceOver; none by default.
    var label: String?
    /// The selected option is a grey fill, so that the only white on it is focus (a page's source switch).
    var quiet = false

    var body: some View {
        HStack(spacing: 6) {
            ForEach(options) { option in
                Button {
                    selection = option.value
                } label: {
                    Text(verbatim: option.title)
                }
                .buttonStyle(SegmentButtonStyle(isSelected: option.value == selection, quiet: quiet))
                .accessibilityAddTraits(option.value == selection ? .isSelected : [])
            }
        }
        .padding(6)
        .glassSurface(in: Capsule(), highlighted: false)
        .focusSection()
        .modifier(ControlLabel(label: label))
    }
}

/// Names a group of controls for VoiceOver; nothing without a label (the group stays as it was).
private struct ControlLabel: ViewModifier {
    let label: String?

    func body(content: Content) -> some View {
        if let label {
            content.accessibilityElement(children: .contain).accessibilityLabel(Text(verbatim: label))
        } else {
            content
        }
    }
}

private struct SegmentButtonStyle: ButtonStyle {
    let isSelected: Bool
    let quiet: Bool

    func makeBody(configuration: Configuration) -> some View {
        SegmentBody(configuration: configuration, isSelected: isSelected, quiet: quiet)
    }
}

private struct SegmentBody: View {
    let configuration: ButtonStyleConfiguration
    let isSelected: Bool
    let quiet: Bool
    @Environment(\.isFocused) private var isFocused

    var body: some View {
        configuration.label
            .font(Theme.Typography.segment)
            .lineLimit(1)
            .foregroundStyle(foreground)
            .padding(.horizontal, 30)
            .frame(minHeight: 60)
            // Plain fills inside the capsule's glass (no glass on glass): white for the
            // selected option, a lighter white for a focused unselected one; `quiet`: grey for
            // the selected option, white for the focused one.
            .background(plate, in: Capsule())
            .scaleEffect(isFocused ? Theme.Motion.Focus.pill : (configuration.isPressed ? Theme.Motion.Press.control : 1))
            .focusShadow(Theme.Shadow.chip, isFocused: isFocused)
            .animation(Theme.Motion.easeOut, value: isFocused)
            .animation(Theme.Motion.easeOut, value: isSelected)
    }

    private var foreground: Color {
        if quiet && isSelected && !isFocused { return Theme.Colors.label }
        return isSelected || isFocused ? Theme.Colors.labelInverse : Theme.Colors.label2
    }

    private var plate: Color {
        if quiet {
            if isFocused { return Theme.Colors.focusPlate }
            return isSelected ? Theme.Colors.fill1 : .clear
        }
        if isSelected { return Theme.Colors.focusPlate }
        return isFocused ? Theme.Colors.segmentFocusTint : .clear
    }

}
