import SwiftUI

/// Shared geometry for the window's native controls. Control labels can
/// wrap without pushing the trailing column out of alignment.
enum ControlLayout {
    static let column: CGFloat = 176
    static let row: CGFloat = 32
    static let icon: CGFloat = 20
    static let gap: CGFloat = 10
    static let quitTarget: CGFloat = 30

    static func contentWidth(for window: CGFloat) -> CGFloat {
        let margin: CGFloat = window < 610 ? 12 : 20
        return min(720, max(0, window - margin * 2))
    }
    // Regular bordered buttons add eight points on each side of the label.
    static let actionLabel: CGFloat = column - 16
    static let actionHeight: CGFloat = 18
}

/// Both columns share one proposal. No general setting moves below the sample.
struct GeneralLayout {
    let width: CGFloat
    let gap: CGFloat
    let fields: CGFloat
    let preview: CGFloat
    let control: CGFloat
    let row: CGFloat
    let showsIcons: Bool

    init(size: CGSize) {
        width = size.width
        gap = width < 570 ? 14 : 20
        fields = min(384, ((width - gap) * 0.59).rounded())
        preview = max(0, width - gap - fields)
        showsIcons = fields >= 334
        control = min(ControlLayout.column, max(140, fields - (showsIcons ? 178 : 148)))
        row = max(34, min(44, floor((size.height - 85) / 5)))
    }
}

struct FormRow<Icon: View, Control: View>: View {
    let title: String
    var layout: GeneralLayout? = nil
    @ViewBuilder var icon: () -> Icon
    @ViewBuilder var control: () -> Control

    var body: some View {
        HStack(spacing: layout == nil ? ControlLayout.gap : 7) {
            if layout?.showsIcons != false {
                icon().frame(width: ControlLayout.icon, height: ControlLayout.icon)
                    .accessibilityHidden(true)
            }
            Text(title)
                .font(layout?.showsIcons == false ? .callout : .body)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            control()
        }
        .frame(minHeight: layout?.row ?? ControlLayout.row)
        .accessibilityElement(children: .contain)
    }
}

struct PreferenceMenu<Option: Hashable, Options: View>: View {
    let title: String
    let symbol: String
    let identifier: String
    let layout: GeneralLayout
    @Binding var selection: Option
    @ViewBuilder var choices: () -> Options

    var body: some View {
        FormRow(title: title, layout: layout) {
            Image(systemName: symbol).foregroundStyle(.secondary)
        } control: {
            Picker(title, selection: $selection) { choices() }
                .pickerStyle(.menu)
                .labelsHidden()
                .controlSize(.regular)
                .frame(width: layout.control)
                .accessibilityIdentifier(identifier)
        }
    }
}

struct PreferenceGroup<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 0) { content() }
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

extension View {
    func sectionPickerLayout() -> some View {
        self.frame(maxWidth: .infinity).padding(.bottom, 12)
    }

    func utilityLabel() -> some View {
        self.lineLimit(1).frame(width: ControlLayout.actionLabel, height: ControlLayout.actionHeight)
    }
}
