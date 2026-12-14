//
//  LaboratorySettingView.swift
//  LabSettingView
//

import SwiftUI
import ComposableArchitecture

struct LaboratorySettingView: View {
    @Bindable var store: StoreOf<GeneralSettingReducer>
    @Binding var bypassesSNIFiltering: Bool

    var body: some View {
        Form {
            Section {
                Toggle(
                    L10n.Localizable.LaboratorySettingView.Title.bypassesSNIFiltering,
                    isOn: $bypassesSNIFiltering
                )
            }
            Section {
                Button(L10n.Localizable.GeneralSettingView.Button.logs) {
                    store.send(.setNavigation(.logs))
                }
                .foregroundStyle(.primary).withArrow()
            }
        }
        .appNavigationTitle(L10n.Localizable.Beta.advanced)
        .navigationDestination(isPresented: Binding(
            get: { store.route == .logs }, set: { if !$0 { store.send(.setNavigation(nil)) } }
        )) {
            LogsView(store: store.scope(state: \.logsState, action: \.logs))
        }
    }
}

struct LaboratorySettingView_Previews: PreviewProvider {
    static var previews: some View {
        NavigationView {
            LaboratorySettingView(
                store: .init(initialState: .init()) { GeneralSettingReducer() },
                bypassesSNIFiltering: .constant(false)
            )
        }
    }
}
