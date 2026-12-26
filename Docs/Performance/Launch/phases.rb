# Optional detailed markers for the isolated launch checkout. Keep the main
# control probe unchanged: additional SwiftUI modifiers can affect the result.
app = 'App/EhPandaApp.swift'
delegate = 'DataFlow/AppDelegateReducer.swift'
inject(delegate, 'AppIntentDependencies.register()', <<~'SWIFT'.strip)
  AppIntentDependencies.register()
  LaunchProbe.shared.mark("intents")
SWIFT
inject(delegate, 'store.send(.onLaunchFinish)', <<~'SWIFT'.strip)
  let initialStore = store
  LaunchProbe.shared.mark("bootstrap")
  initialStore.send(.onLaunchFinish)
  LaunchProbe.shared.mark("finish")
SWIFT
inject(app, '_store = State(initialValue: Store(initialState: .init()) { AppReducer() })', <<~'SWIFT'.strip)
  LaunchProbe.shared.mark("stateStart")
  _store = State(initialValue: Store(initialState: .init()) { AppReducer() })
  LaunchProbe.shared.mark("stateEnd")
SWIFT
inject(app, 'store.send(.onDatabaseReady(nil))', <<~'SWIFT'.strip)
  store.send(.onDatabaseReady(nil))
  LaunchProbe.shared.mark("sceneSent")
SWIFT
migration = 'View/Migration/MigrationView.swift'
inject(migration, 'var body: some View {', <<~'SWIFT'.strip)
  var body: some View {
      let _ = LaunchProbe.shared.mark("migration")
SWIFT
inject(migration, '.animation(.default, value: store.databaseState)', <<~'SWIFT'.strip)
  .animation(.default, value: store.databaseState)
  .onAppear { LaunchProbe.shared.mark("migrationAppeared") }
SWIFT
inject(app, 'TabBarView(store: store)', <<~'SWIFT'.strip)
  let _ = LaunchProbe.shared.mark("tabs")
  TabBarView(store: store)
SWIFT
inject('View/Home/HomeView.swift', 'self.embedsInNavigationStack = embedsInNavigationStack', <<~'SWIFT'.strip)
  self.embedsInNavigationStack = embedsInNavigationStack
  LaunchProbe.shared.mark("home")
SWIFT
inject('View/Home/HomeView.swift', 'precondition(layout.visible == [.resume])', <<~'SWIFT'.strip)
  LaunchProbe.shared.mark("module")
  precondition(layout.visible == [.resume])
SWIFT
inject('Models/Gallery/ReadingLibrary.swift', 'let books = continueReading(limit: 12)', <<~'SWIFT'.strip)
  LaunchProbe.shared.mark("recentStart")
  let books = continueReading(limit: 12)
  LaunchProbe.shared.mark("recentEnd")
SWIFT
database = 'App/Tools/Clients/DatabaseClient.swift'
if File.read(database).include?('await Self.launchTags.take()')
  inject('View/Migration/MigrationReducer.swift', 'await databaseClient.prepareLaunchTags()', <<~'SWIFT'.strip)
    await LaunchProbe.shared.mark("prepareStart")
    await databaseClient.prepareLaunchTags()
    await LaunchProbe.shared.mark("prepareEnd")
  SWIFT
  inject(database, 'let prepared = await Self.launchTags.take()', <<~'SWIFT'.strip)
    LaunchProbe.shared.mark("consumeStart")
    let prepared = await Self.launchTags.take()
    LaunchProbe.shared.mark("consumeEnd")
  SWIFT
  anchor = 'return fetchOrCreate(entityType: AppEnvMO.self).toEntity(prepared: prepared)'
  conversion = 'stored.toEntity(prepared: prepared)'
else
  anchor = 'fetchOrCreate(entityType: AppEnvMO.self).toEntity()'
  conversion = 'stored.toEntity()'
end
inject(database, anchor, <<~SWIFT.strip)
  LaunchProbe.shared.mark("envStart")
  let stored = fetchOrCreate(entityType: AppEnvMO.self)
  LaunchProbe.shared.mark("envFetch")
  let decoded = #{conversion}
  LaunchProbe.shared.mark("envEnd")
  return decoded
SWIFT
inject('View/Setting/SettingReducer.swift', 'case .onLoadUserSettings(let appEnv):', <<~'SWIFT'.strip)
  case .onLoadUserSettings(let appEnv):
      MainActor.assumeIsolated { LaunchProbe.shared.mark("envAction") }
SWIFT

# Experiment only: bypass inactive navigation and recovery controls while
# loading. Keep the same overlay, title and animation. The failure branch
# retains the original implementation; these timing runs never enter it.
if ENV['EH_LOADING'] == '1'
  inject(migration, 'NavigationView {', <<~'SWIFT'.strip)
    if store.databaseState.failed == nil {
        ZStack {
            reversedPrimary.ignoresSafeArea()
            LoadingView(title: L10n.Localizable.LoadingView.Title.preparingDatabase)
                .opacity(store.databaseState == .loading ? 1 : 0)
        }
        .animation(.default, value: store.databaseState)
        .onAppear { LaunchProbe.shared.mark("migrationAppeared") }
    } else {
        recovery
    }
    }
    private var recovery: some View {
        NavigationView {
  SWIFT
end
