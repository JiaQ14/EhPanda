//
//  AppLockReducer.swift
//  EhPanda
//

import SwiftUI
import ComposableArchitecture

@Reducer
struct AppLockReducer {
    @ObservableState
    struct State: Equatable {
        var blurRadius: Double = 0
        var becameInactiveDate: Date?
        var isAppLocked = false
        var isAuthorizing = false

        // Setting `blurRadius` to zero causes the NavigationBar to collapse
        mutating func setBlurRadius(_ radius: Double) {
            blurRadius = max(0.00001, radius)
        }
    }

    enum Action: Equatable {
        case onBecomeActive(Int, Double)
        case onBecomeInactive(Double)
        case unlockApp
        case authorize
        case authorizeDone(Bool)
    }

    @Dependency(\.authorizationClient) private var authorizationClient

    var body: some Reducer<State, Action> {
        Reduce { state, action in
            switch action {
            case .onBecomeActive(let threshold, let blurRadius):
                // Returning from an authentication prompt is not proof of authentication.
                guard !state.isAppLocked else { return .none }
                if let date = state.becameInactiveDate, threshold >= 0,
                   Date.now.timeIntervalSince(date) >= Double(threshold)
                {
                    state.setBlurRadius(max(blurRadius, 10))
                    state.isAppLocked = true
                    return .send(.authorize)
                }
                return .send(.unlockApp)

            case .onBecomeInactive(let blurRadius):
                state.setBlurRadius(state.isAppLocked ? max(blurRadius, 10) : blurRadius)
                if state.becameInactiveDate == nil {
                    state.becameInactiveDate = .now
                }
                return .none

            case .unlockApp:
                state.setBlurRadius(0)
                state.isAppLocked = false
                state.becameInactiveDate = nil
                return .none

            case .authorize:
                guard state.isAppLocked, !state.isAuthorizing else { return .none }
                state.isAuthorizing = true
                return .run { send in
                    let success = await authorizationClient.localAuthroize(L10n.Localizable.LocalAuthorization.reason)
                    await send(.authorizeDone(success))
                }

            case .authorizeDone(let isSucceeded):
                guard state.isAuthorizing else { return .none }
                state.isAuthorizing = false
                return isSucceeded ? .send(.unlockApp) : .none
            }
        }
    }
}
