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
                        ProfileTile(name: String(localized: "\(family.name)'s password", bundle: .localized),
                                    avatar: AvatarView(profile: family, size: 200), nameLines: 2)
                    }
                    .buttonStyle(CardButtonStyle())
                    .focused($focused, equals: Self.ownId)
                }
                ForEach(members) { member in
                    Button {
                        onPick(member)
                    } label: {
                        ProfileTile(name: member.name,
                                    avatar: AvatarView(name: member.name, preset: member.avatarPreset, photo: member.photo, size: 200),
                                    dimmed: !member.hasPassword, nameLines: 2)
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

            // the full width: Down from any tile reaches it
            Button("Back", action: onBack)
                .buttonStyle(PillButtonStyle(kind: .glass))
                .frame(maxWidth: .infinity)
                .focusSection()
        }
        .padding(.horizontal, Theme.Layout.margin)
        .onAppear {
            focused = family.hasPassword ? Self.ownId : members.first(where: \.hasPassword)?.id
        }
        .onExitCommand(perform: onBack)
    }
}
