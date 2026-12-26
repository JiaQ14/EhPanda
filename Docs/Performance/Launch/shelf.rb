# Only the disposable simulator build receives these comparison branches.
# Keep the same items and callbacks. "plain" bypasses the preview modifier
# branch to measure its cost; it must never be shipped as an optimization.
app = 'App/EhPandaApp.swift'
shelves = 'View/Home/HomeShelves.swift'
menu = 'View/Support/Components/Cells/GalleryDetailCell.swift'
inject(app, 'private var samples = 0', <<~'SWIFT'.strip)
  private var samples = 0
  let rowMode = ["eager", "plain", "lazy"].firstIndex(of: ProcessInfo.processInfo.environment["EH_ROW"]!)!
  private var cards = Set<String>()
  private var cardBodies = 0
  private var initialCards = 0
  var previewStores = 0
  var menuBodies = 0
  func card(_ id: String) {
      cards.insert(id)
      cardBodies += 1
  }
SWIFT
inject(app, 'if samples == 2 { mark("frame") }', 'if samples == 2 { initialCards = cards.count; mark("frame") }')
inject(app, 'values["maxGap"] = gap * 1000', <<~'SWIFT'.strip)
  values["maxGap"] = gap * 1000
  values["rowMode"] = Double(rowMode)
  values["uniqueCards"] = Double(cards.count)
  values["initialCards"] = Double(initialCards)
  values["cardBodies"] = Double(cardBodies)
  values["menuBodies"] = Double(menuBodies)
  values["previewStores"] = Double(previewStores)
SWIFT
inject(shelves, 'VStack(alignment: .leading, spacing: 7) {', <<~'SWIFT'.strip)
  let _ = LaunchProbe.shared.card(gallery.id)
  VStack(alignment: .leading, spacing: 7) {
SWIFT
row = File.read(shelves)[/\bHStack\(alignment: \.top, spacing: GalleryStyle\.spacing\) \{.*?\.scrollTargetLayout\(\)/m]
raise 'Expected HomeShelf' unless row && row.include?('ForEach(books)')
inject(shelves, row, "if LaunchProbe.shared.rowMode == 2 {\nLazy#{row}\n} else {\n#{row}\n}")
inject(menu, 'if let configuration {', <<~'SWIFT'.strip)
  if let configuration, LaunchProbe.shared.rowMode != 1 {
      let _ = LaunchProbe.shared.menuBodies += 1
SWIFT
inject(menu, 'private static func makeStore(_ gallery: Gallery) -> StoreOf<DetailReducer> {', <<~'SWIFT'.strip)
  private static func makeStore(_ gallery: Gallery) -> StoreOf<DetailReducer> {
      LaunchProbe.shared.previewStores += 1
SWIFT
