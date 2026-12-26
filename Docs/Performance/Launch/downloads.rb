# Optional offline downloads profile. All rewrites apply to the disposable checkout only.
app = 'App/EhPandaApp.swift'
File.open(app, 'a') { |f| f.puts "\n", File.read(File.join(__dir__, 'Downloads.swift')) }
inject(app, '"resume,-downloads,-pinned,-popular,-frontpage,-toplists"',
       '"resume,downloads,-pinned,-popular,-frontpage,-toplists"')
inject(app, 'do { try seed() }', 'do { try seed(); try seedLocalBooks() }')
inject(app, 'guard let shown = marks["frame"]', <<~'SWIFT'.strip)
  if marks["localShelf"] != nil && marks["localCover"] != nil {
      if marks["localTick"] == nil { mark("localTick") } else { mark("localFrame") }
  }
  guard let loaded = marks["localFrame"], let scanned = LocalLaunchClock.shared.snapshot["scanEnd"],
        now > max(loaded, scanned - epoch) + 0.25 else { return }
  guard let shown = marks["frame"]
SWIFT
inject(app, 'var usage = rusage()', <<~'SWIFT'.strip)
  for (name, value) in LocalLaunchClock.shared.snapshot { marks[name] = value - epoch }
  var usage = rusage()
SWIFT
inject(app, 'values["maxGap"] = gap * 1000', <<~'SWIFT'.strip)
  values["maxGap"] = gap * 1000
  values["localCount"] = Double(localCount)
  values["localPages"] = Double(localPages)
  values["localUpdates"] = Double(localUpdates)
  values["rescans"] = Double(LocalLaunchClock.shared.rescans)
  values["indexWrites"] = Double(LocalLaunchClock.shared.writes)
  values["pausedCount"] = Double(pausedCount)
  values["downloadPasses"] = Double(downloadPasses)
  values["resumePasses"] = Double(resumePasses)
  values["downloadCards"] = Double(downloadCards)
  values["resumeCards"] = Double(resumeCards)
  checkRedaction()
  guard let diskIndex = try? Data(contentsOf: Self.localIndex, options: .mappedIfSafe) else { exit(2) }
  values["indexBytes"] = Double(diskIndex.count)
  struct IndexHeader: Decodable { let schemaVersion: Int }
  guard let header = try? JSONDecoder().decode(IndexHeader.self, from: diskIndex) else { exit(2) }
  values["diskSchema"] = Double(header.schemaVersion)
SWIFT
inject(app, 'private var samples = 0', <<~'SWIFT'.strip)
  private var samples = 0
  private var localUpdates = 0
  private var downloadPasses = 0
  private var resumePasses = 0
  private var downloadCards = 0
  private var resumeCards = 0
SWIFT
inject('View/Home/HomeView.swift', 'precondition(layout.visible == [.resume])',
       'precondition(layout.visible == [.resume, .downloads])')
shelves = 'View/Home/HomeShelves.swift'
anchor = 'return SubSection(title: section.title, showAllAction: showAll) {'
anchor = 'let books = Self.visibleBooks(galleries)' unless File.read(shelves).include?(anchor)
inject(shelves, anchor, "LaunchProbe.shared.shelfPass(section == .downloads)\n        #{anchor}")
inject(shelves, 'VStack(alignment: .leading, spacing: 7) {', <<~'SWIFT'.strip)
  let _ = LaunchProbe.shared.cardPass(!progress)
  VStack(alignment: .leading, spacing: 7) {
SWIFT
inject(shelves, '.onAppear { LaunchProbe.shared.home(books.map(\.id)) }', <<~'SWIFT'.strip)
  .onAppear {
      if section == .resume { LaunchProbe.shared.home(books.map(\.id)) }
      if section == .downloads { LaunchProbe.shared.localShelf(books.map(\.id)) }
  }
SWIFT
image = 'KFImage(local?.coverFileURL ?? gallery.coverURL)'
image = 'KFImage.url(cover?.url ?? gallery.coverURL, cacheKey: cacheKey)' unless File.read(shelves).include?(image)
inject(shelves, image, <<~SWIFT.strip)
  #{image}
      .onSuccess { result in
          if gallery.id == "9000001" && result.image.size.width > 0 {
              MainActor.assumeIsolated { LaunchProbe.shared.mark("localCover") }
          }
      }
SWIFT
files = 'App/Tools/Utilities/FileUtil.swift'
inject(files, 'guard let documentsURL = documentDirectory?.standardizedFileURL else { return nil }',
       'let documentsURL = LaunchProbe.localDocuments.standardizedFileURL')
inject(files, 'cachesDirectory?.appendingPathComponent("GalleryCacheLibraryIndex-v1.json")',
       'LaunchProbe.localIndex')
client = 'App/Tools/Clients/CacheClient.swift'
inject(client, 'private func writeLibraryIndexNow() {', <<~'SWIFT'.strip)
  private func writeLibraryIndexNow() {
      LocalLaunchClock.shared.write()
      LocalLaunchClock.shared.mark("writeStart")
      defer { LocalLaunchClock.shared.mark("writeEnd") }
SWIFT
{
  'didLoadItems = true' => 'indexStart',
  'deferredManualGIDs.formIntersection(busy)' => 'scanEnd',
  'if manual { deferredManualGIDs.formUnion(busy) }' => 'scanStart'
}.each do |anchor, label|
  inject(client, anchor, "#{anchor}\n        LocalLaunchClock.shared.mark(\"#{label}\")")
end
inject(client, 'indexedDirectories = index.directories.reduce(into: [:])', <<~'SWIFT'.strip)
  LocalLaunchClock.shared.mark("indexDecoded")
  indexedDirectories = index.directories.reduce(into: [:])
SWIFT
inject(client, 'rebuildStoredItems()', <<~'SWIFT'.strip)
  LocalLaunchClock.shared.mark("indexValid")
  rebuildStoredItems()
  LocalLaunchClock.shared.mark("indexReady")
SWIFT
inject(client, 'private func reconciledItem(from directoryURL: URL) -> GalleryCacheItem? {', <<~'SWIFT'.strip)
  private func reconciledItem(from directoryURL: URL) -> GalleryCacheItem? {
      LocalLaunchClock.shared.rescan()
SWIFT
inject('View/Cache/CacheReducer.swift', 'state.items = items', <<~'SWIFT'.strip)
  state.items = items
  MainActor.assumeIsolated { LaunchProbe.shared.localState(items) }
SWIFT
