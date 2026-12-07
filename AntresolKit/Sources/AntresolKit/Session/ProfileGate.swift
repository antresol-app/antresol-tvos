import Foundation

/// The admin's «Вход на ТВ» as this TV follows it (`GET /api/auth/tv-signin`).
public enum TVSignInMode: String, Sendable, Equatable {
    /// A core without the setting (`404`): today's behaviour.
    case legacy
    /// «Спрашивать»: a profile with a password asks at every change of profile.
    case ask
    /// «Помнить всех»: tokens are kept; only leaving a kid's profile, or a password without a
    /// stored token, asks.
    case remember
}

/// Whether choosing a profile on «Кто смотрит?» needs a confirmation. Going back to the current
/// profile is decided before this and never asks.
public enum ProfileGate {
    public enum Need: Equatable, Sendable {
        case none
        case confirm(password: Bool)   // QR; password: «Ввести пароль» is offered
    }

    /// `fromKid`: see `fromKid(sessionIsKid:storedLastKid:hasStoredTokens:)`. `hasStoredToken`:
    /// a token for `target` is in the token store (not in `TVProfileMemory`, which may outlive it).
    /// `hasPasswordMembers`: `target` is a Family with an adult member who has a password
    /// (`familyMembers`); `false` for any other profile.
    public static func need(target: Profile, mode: TVSignInMode, fromKid: Bool,
                            hasStoredToken: Bool, hasPasswordMembers: Bool) -> Need {
        switch mode {
        case .legacy, .ask:
            return target.hasPassword ? .confirm(password: true) : .none
        case .remember:
            if fromKid && !target.isKid {
                // only here a profile without a password asks: by QR, or a member's password for a Family
                return .confirm(password: target.hasPassword || (target.isFamily && hasPasswordMembers))
            }
            if target.hasPassword && !hasStoredToken {
                return .confirm(password: true)
            }
            return .none
        }
    }

    /// «from» for the guard: the live session's kid flag if there is one, else the stored flag;
    /// never recorded → guarded only when tokens are stored on this TV.
    public static func fromKid(sessionIsKid: Bool?, storedLastKid: Bool?, hasStoredTokens: Bool) -> Bool {
        sessionIsKid ?? storedLastKid ?? hasStoredTokens
    }

    /// Back in «Спрашивать», the profiles whose stored tokens the next change of profile revokes and
    /// forgets: those remembered on this TV that have a password (by `profiles`, the picker's list),
    /// except `incoming`. Nothing in the other modes.
    public static func sweptOnSwitch(mode: TVSignInMode, remembered: Set<Int>, profiles: [Profile], incoming: Int) -> [Int] {
        guard mode == .ask else { return [] }
        return profiles.filter { $0.hasPassword && $0.id != incoming && remembered.contains($0.id) }.map(\.id).sorted()
    }
}
