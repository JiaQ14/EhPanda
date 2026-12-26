# Run from the repository root, with PERF_ROOT, PERF_SIM and a local revision.
# Production sources are never modified. Both revisions receive identical probes.
require 'tmpdir'
require 'open3'

root = File.realpath(ENV.fetch('PERF_ROOT'))
sim = ENV.fetch('PERF_SIM')
raise 'Use a temporary work directory' unless root.start_with?('/private/tmp/')
revision = ARGV.fetch(0)
variant = ENV['EH_PHASES'] == '1' ? 'phases' : 'launch'
variant = 'loading' if ENV['EH_LOADING'] == '1'
variant = 'downloads' if ENV['EH_DOWNLOADS'] == '1'
variant = 'shelf' if ENV['EH_SHELF'] == '1'
if ENV['EH_INTERRUPT_BUILD'] == '1'
  raise 'Interruptions require the offline downloads probe' unless variant == 'downloads'
  variant = 'interrupt'
end
raise 'Expected a local commit' unless /\A[0-9a-f]{8,40}\z/.match?(revision)
checkout = Dir.mktmpdir("launch-#{revision}-", root)
puts "LAUNCH_CHECKOUT=#{checkout}"
$stdout.flush
archive = Open3.pipeline(['git', 'archive', revision], ['tar', '-xf', '-', '-C', checkout])
raise 'Cannot extract revision' unless archive.all?(&:success?)
Dir.chdir(File.join(checkout, 'EhPanda')) do
  def inject(file, anchor, replacement)
    input = File.read(file)
    raise "Expected one match in #{file}: #{anchor}" unless input.scan(anchor).length == 1
    File.write(file, input.sub(anchor) { replacement })
  end

  app = 'App/EhPandaApp.swift'
  File.open(app, 'a') { |f| f.puts "\n", File.read(File.join(__dir__, 'Probe.swift')) }
  inject(app, '@main struct EhPandaApp: App {', <<~'SWIFT'.strip)
    @main struct EhPandaApp: App {
        init() { LaunchProbe.shared.mark("init") }
  SWIFT
  inject(app, 'store.send(.onDatabaseReady(nil))', <<~'SWIFT'.strip)
    LaunchProbe.shared.mark("scene")
    store.send(.onDatabaseReady(nil))
  SWIFT
  delegate = 'DataFlow/AppDelegateReducer.swift'
  inject(delegate, 'AppIntentDependencies.register()', <<~'SWIFT'.strip)
    LaunchProbe.shared.begin()
    AppIntentDependencies.register()
  SWIFT
  inject(delegate, 'await databaseClient.removeExpiredImageURLs()', <<~'SWIFT'.strip)
    await LaunchProbe.shared.mark("cleanupStart")
    await databaseClient.removeExpiredImageURLs()
    await LaunchProbe.shared.mark("clean")
  SWIFT
  inject('Database/Persistence.swift', 'let description = container.persistentStoreDescriptions.first', <<~'SWIFT'.strip)
    let description = container.persistentStoreDescriptions.first
    description?.url = LaunchProbe.database
  SWIFT
  inject('Models/Gallery/ReadingLibrary.swift',
         'FileUtil.url(for: .applicationSupportDirectory)?.appendingPathComponent("ReadingMetadata-v1.json")',
         'LaunchProbe.metadata')
  migration = 'View/Migration/MigrationReducer.swift'
  inject(migration, 'let result = await databaseClient.prepareDatabase()', <<~'SWIFT'.strip)
    await LaunchProbe.shared.mark("dbStart")
    let result = await databaseClient.prepareDatabase()
    await LaunchProbe.shared.mark("db")
  SWIFT
  inject(migration, 'await send(.prepareDatabaseDone(result.error))', <<~'SWIFT'.strip)
    await LaunchProbe.shared.mark("reading")
    await send(.prepareDatabaseDone(result.error))
  SWIFT
  inject('View/Setting/SettingReducer.swift', 'state.hasLoadedInitialSetting = true', <<~'SWIFT'.strip)
    state.hasLoadedInitialSetting = true
    MainActor.assumeIsolated { LaunchProbe.shared.settings(state.tagTranslator) }
  SWIFT
  inject('View/Home/HomeShelves.swift', '.id(section == .resume ? books.first?.id : nil)', <<~'SWIFT'.strip)
    .id(section == .resume ? books.first?.id : nil)
    .onAppear { LaunchProbe.shared.home(books.map(\.id)) }
  SWIFT
  inject('View/Home/HomeView.swift', 'store.send(.loadModules(layout.visible))', <<~'SWIFT'.strip)
    precondition(layout.visible == [.resume])
    store.send(.loadModules(layout.visible))
  SWIFT
  inject('Network/Request.swift', 'await publisher.receive(on: DispatchQueue.main).async()',
         'fatalError("The offline launch fixture must not issue any requests")')
  require_relative 'phases' unless %w[launch shelf].include?(variant)
  require_relative 'shelf' if variant == 'shelf'
  require_relative 'downloads' if %w[downloads interrupt].include?(variant)
  if variant == 'interrupt'
    # The guard in Probe.swift rejects device builds. Only the disposable copy gets these hooks.
    File.open(app, 'a') do |f|
      f.puts <<~'SWIFT'

        extension LaunchProbe {
            nonisolated static func stopAt(_ stage: String) {
                guard ProcessInfo.processInfo.environment["EH_STOP"] == stage else { return }
                print("EH_STOP \(stage)")
                fflush(stdout)
                _exit(73)
            }
        }
      SWIFT
    end
    migrator = 'Database/Migration/CoreDataMigrator.swift'
    checkpoint = 'try forceWALCheckpointingForStore(at: storeURL)'
    inject(migrator, checkpoint, checkpoint + %Q{\n        LaunchProbe.stopAt("checkpoint")})
    replace = 'try NSPersistentStoreCoordinator.replaceStore(at: storeURL, withStoreAt: currentURL)'
    inject(migrator, replace, %Q{LaunchProbe.stopAt("staged")\n        #{replace}\n        LaunchProbe.stopAt("replaced")})
    write = 'try data.write(to: fileURL, options: .atomic)'
    inject('App/Tools/Clients/CacheClient.swift', write,
           %Q{LaunchProbe.stopAt("encoded")\n        #{write}\n        LaunchProbe.stopAt("saved")})
  end
end
exec('xcodebuild', '-project', File.join(checkout, 'EhPanda.xcodeproj'), '-scheme', 'EhPanda',
     '-configuration', 'Release', '-destination', "platform=iOS Simulator,id=#{sim}",
     '-derivedDataPath', File.join(root, "dd-#{variant}-#{revision}"),
     '-clonedSourcePackagesDirPath', File.join(root, 'Packages'),
     '-disableAutomaticPackageResolution', '-skipPackageUpdates', '-skipMacroValidation',
     'ONLY_ACTIVE_ARCH=YES', 'ARCHS=arm64', 'build')
