import AntresolKit
import SwiftUI

/// «Who is entering the password?» for a Family: the Family's own password (when it has one) and its
/// adult members (`AppState.familyMembers`; the server never lists the kids). A member without a
/// password cannot be picked, and says to confirm on the phone instead. Menu and «Back» return to the QR.
struct MemberPickerView: View {
    let family: Profile
    let members: [FamilySignInMember]
    /// nil: the Family's own password; otherwise that member's.
    let onPick: (FamilySignInMember?) -> Void
    let onBack: () -> Void

    @FocusState private var focused: Int?

    /// The focus id of the Family's own tile (members are profiles, never negative).
    private static let ownId = -1

    var body: some View {
        VStack(spacing: 56) {
            Text("Who is entering the password?")
                .font(Theme.Typography.pageTitle)
                .foregroundStyle(Theme.Colors.label)

            HStack(alignment: .top, spacing: 64) {
                if family.hasPassword {
                    Button {
                        onPick(nil)
                    } label: {
                        MemberTile(name: String(localized: "\(family.name)'s password", bundle: .localized),
                                   avatar: AvatarView(profile: family, size: 200), enabled: true)
                    }
                    .buttonStyle(CardButtonStyle())
                    .focused($focused, equals: Self.ownId)
                }
                ForEach(members) { member in
                    Button {
                        onPick(member)
                    } label: {
                        MemberTile(name: member.name,
                                   avatar: AvatarView(name: member.name, preset: member.avatarPreset, photo: member.photo, size: 200),
                                   enabled: member.hasPassword)
                    }
                    .buttonStyle(CardButtonStyle())
                    .disabled(!member.hasPassword)
                    .focused($focused, equals: member.id)
                }
            }
            .focusSection()

            VStack(spacing: 12) {
                ForEach(members.filter { !$0.hasPassword }) { member in
                    Text("\(member.name) has no password — confirm on the phone")
                        .font(Theme.Typography.meta)
                        .foregroundStyle(Theme.Colors.label3)
                        .multilineTextAlignment(.center)
                }
            }

            Button("Back", action: onBack)
                .buttonStyle(PillButtonStyle(kind: .glass))
                .focusSection()
        }
        .padding(.horizontal, Theme.Layout.margin)
        .onAppear {
            focused = family.hasPassword ? Self.ownId : members.first(where: \.hasPassword)?.id
        }
        .onExitCommand(perform: onBack)
    }
}

/// An avatar with a name under it, like a tile of «Who's watching?»; dimmed when it cannot be picked.
private struct MemberTile: View {
    let name: String
    let avatar: AvatarView
    let enabled: Bool

    @Environment(\.isCardFocused) private var isFocused

    var body: some View {
        VStack(spacing: 26) {
            avatar
                .overlay(
                    Circle().strokeBorder(.white.opacity(isFocused ? 0.95 : 0), lineWidth: 6)
                        .padding(-12)
                )
                .scaleEffect(isFocused ? Theme.Motion.Focus.tile : 1)
                .focusShadow(Theme.Shadow.tile, isFocused: isFocused)
            Text(verbatim: name)
                .font(Theme.Typography.headline)
                .foregroundStyle(isFocused ? Theme.Colors.label : Theme.Colors.label2)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .offset(y: isFocused ? 10 : 0)
        }
        .frame(width: 280)
        .padding(.vertical, 16)
        .opacity(enabled ? 1 : Theme.Colors.disabled)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(verbatim: name))
    }
}
