//
//  MigrationView.swift
//  EhPanda
//

import SwiftUI
import ComposableArchitecture

struct MigrationView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Bindable private var store: StoreOf<MigrationReducer>

    private var reversedPrimary: Color {
        colorScheme == .light ? .white : .black
    }

    init(store: StoreOf<MigrationReducer>) {
        self.store = store
    }

    var body: some View {
        ZStack {
            reversedPrimary.ignoresSafeArea()
            LoadingView(title: L10n.Localizable.LoadingView.Title.preparingDatabase)
                .opacity(store.databaseState == .loading ? 1 : 0)
            if let error = store.databaseState.failed {
                recovery(error)
                    .transition(.opacity)
            }
        }
        .animation(.default, value: store.databaseState)
    }

    // Only the failure screen needs navigation and a confirmation presenter.
    private func recovery(_ error: AppError) -> some View {
        NavigationView {
            ZStack {
                reversedPrimary.ignoresSafeArea()
                AlertView(symbol: error.symbol, message: error.localizedDescription) {
                    AlertViewButton(title: L10n.Localizable.ErrorView.Button.dropDatabase) {
                        store.send(.setNavigation(.dropDialog))
                    }
                    .confirmationDialog(
                        message: L10n.Localizable.ConfirmationDialog.Title.dropDatabase,
                        unwrapping: $store.route,
                        case: \.dropDialog
                    ) {
                        Button(L10n.Localizable.ConfirmationDialog.Button.dropDatabase, role: .destructive) {
                            store.send(.dropDatabase)
                        }
                    }
                }
            }
        }
    }
}

struct MigrationView_Previews: PreviewProvider {
    static var previews: some View {
        MigrationView(store: .init(initialState: .init(), reducer: MigrationReducer.init))
    }
}
