# Run each version in its own database, on a freshly created disposable simulator.
require 'json'
require 'open3'
require 'securerandom'

sim = ENV.fetch('PERF_SIM')
root = File.realpath(ENV.fetch('PERF_ROOT'))
raise 'Use the build scratch directory' unless root.start_with?('/private/tmp/')
devices = JSON.parse(IO.popen(['xcrun', 'simctl', 'list', 'devices', '--json'], &:read))
device = devices['devices'].values.flatten.find { |d| d['udid'] == sim }
abort 'Boot an isolated simulator named EhPanda Perf 181 Startup' unless device &&
      device['name'] == 'EhPanda Perf 181 Startup' && device['state'] == 'Booted'
revision = ARGV.fetch(0)
raise 'Expected local build' unless /\A[0-9a-f]{8,40}\z/.match?(revision)
runs = Integer(ARGV.fetch(1, '7'))
raise 'Use 1 to 30 samples' unless (1..30).cover?(runs)
bundle = 'dev.ehpanda'
variant = ENV['EH_PHASES'] == '1' ? 'phases' : 'launch'
variant = 'loading' if ENV['EH_LOADING'] == '1'
variant = 'downloads' if ENV['EH_DOWNLOADS'] == '1'
variant = 'shelf' if ENV['EH_SHELF'] == '1'
upgrade = ENV['EH_UPGRADE_181'] == '1'
stop = ENV['EH_STOP']
if stop
  raise 'Interrupt only a real 181 upgrade' unless upgrade && %w[checkpoint staged replaced encoded saved].include?(stop)
end
if upgrade
  raise 'Use the downloads probe without a synthetic legacy index' unless variant == 'downloads' && !ENV['EH_LEGACY_INDEX']
  require_relative 'upgrade'
end
install = lambda do |commit|
  target = stop && commit == revision ? 'interrupt' : variant
  app = File.join(root, "dd-#{target}-#{commit}", 'Build/Products/Release-iphonesimulator/EhPanda.app')
  raise 'Missing simulator build' unless File.file?(File.join(app, 'EhPanda'))
  raise 'Cannot install simulator build' unless system('xcrun', 'simctl', 'install', sim, app)
end
install.call(revision) unless upgrade

def launch(sim, bundle, env)
  output, status = Open3.capture2e(env, 'xcrun', 'simctl', 'launch', '--console', sim, bundle)
  line = output.lines.find { |l| l.start_with?('EH_LAUNCH ', 'EH_SEED ') }
  unless status.success? && line
    warn output.lines.grep(/EH_FAILED|error:|Fatal error|Precondition failed|Exception|terminated|Signal/).last(10)
    abort "Launch failed: #{status}"
  end
  line.strip
end

%w[small large].each do |profile|
  env = { 'SIMCTL_CHILD_EH_CASE' => SecureRandom.uuid, 'SIMCTL_CHILD_EH_PROFILE' => profile }
  if variant == 'shelf'
    mode = ENV.fetch('EH_ROW')
    raise 'Unknown shelf experiment' unless %w[eager plain lazy].include?(mode)
    env['SIMCTL_CHILD_EH_ROW'] = mode
  end
  legacy = ENV['EH_LEGACY_INDEX'] if variant == 'downloads'
  raise 'Invalid legacy schema' if legacy && !%w[1 2].include?(legacy)
  partial = variant == 'downloads' && ENV['EH_PARTIAL_INDEX'] == '1'
  env['SIMCTL_CHILD_EH_LEGACY_INDEX'] = legacy if legacy
  env['SIMCTL_CHILD_EH_PARTIAL_INDEX'] = '1' if partial
  install.call('6bd2285d2cbb') if upgrade
  puts launch(sim, bundle, env.merge('SIMCTL_CHILD_EH_SEED' => '1'))
  if upgrade
    # Carry the exact same, newly created fixture across the simulator install.
    audit = UpgradeAudit.new(sim, bundle, env.fetch('SIMCTL_CHILD_EH_CASE'), profile)
    install.call(revision)
    legacy = '1'
    if stop
      output, status = Open3.capture2e(env.merge('SIMCTL_CHILD_EH_STOP' => stop),
                                     'xcrun', 'simctl', 'launch', '--console', sim, bundle)
      unless output.lines.map(&:strip).include?("EH_STOP #{stop}")
        warn output.lines.grep(/EH_FAILED|error:|Fatal error|Precondition failed|Exception|terminated|Signal|EH_STOP/).last(8)
        raise "Missing interruption marker for #{stop}: #{status}"
      end
      audit.verify_interrupted(stop)
      # After the atomic write, the first restart should already reuse the new index.
      legacy = nil if stop == 'saved'
    end
  end
  rows = []
  (0..runs).each do |index|
    line = launch(sim, bundle, env)
    data = JSON.parse(line.split(' ', 2).last)
    expected = %w[app init delegate dbStart db reading scene cleanupStart clean settings shelf firstTick frame peakMiB maxGap]
    unless %w[launch shelf].include?(variant)
      expected += %w[intents bootstrap finish stateStart stateEnd migration migrationAppeared tabs home
                     recentStart recentEnd module sceneSent envStart envFetch envEnd envAction]
    end
    if variant == 'downloads'
      expected += %w[indexStart indexDecoded indexValid indexReady scanStart scanEnd localState
                     localShelf localCover localFrame localCount localPages localUpdates indexBytes]
    end
    raise "Missing stages #{expected - data.keys}" unless (expected - data.keys).empty?
    if variant == 'shelf'
      unique, total, initial = data.values_at('uniqueCards', 'cardBodies', 'initialCards')
      raise 'Incorrect mode' unless data['rowMode'] == %w[eager plain lazy].index(mode)
      raise 'Invalid card counts' unless (1..12).cover?(initial) && (initial..12).cover?(unique) && total >= unique
      raise 'Missing shelf identities' unless mode == 'lazy' || unique == 12
      raise 'Unexpected preview store' unless data.fetch('previewStores').zero?
      raise 'Invalid menu count' unless mode == 'plain' ? data.fetch('menuBodies').zero? : data.fetch('menuBodies') >= unique
    end
    if variant == 'downloads'
      if upgrade
        raise 'Expected the latest index' unless data['diskSchema'] == 3 && data.fetch('secondState') >= data.fetch('scanEnd')
        audit.verify(index) if index.zero? || index == runs
      end
      ordered = data.values_at('indexStart', 'indexDecoded', 'indexValid', 'indexReady', 'scanStart', 'scanEnd')
      raise 'Invalid library event order' unless ordered == ordered.sort &&
        data['localState'] >= data['indexReady'] && data['localShelf'] >= data['localState'] &&
        data['localFrame'] >= [data['localShelf'], data['localCover']].max
      raise 'Invalid library fixture' unless data.values_at('localCount', 'localPages') ==
        (profile == 'large' ? [256, 48] : [16, 8]) && data['localUpdates'] >= 1 && data['indexBytes'] > 0
      paused = partial ? data['localCount'] / 8 : 0
      if partial
        raise 'Expected restored downloads' unless data['pausedCount'] == paused && data['localUpdates'] >= 2 &&
          data.fetch('secondState') >= data.fetch('scanEnd')
      end
      if legacy || partial || data['diskSchema'] != 1
        raise 'Unexpected directory checks' unless [2, 3].include?(data['diskSchema']) &&
          data['rescans'] == (legacy == '1' && index.zero? ? data['localCount'] : paused)
        raise 'Expected v2 upgrade' if legacy == '2' && data['diskSchema'] != 3
        if data['diskSchema'] == 3
          migrating = legacy && index.zero?
          raise 'Unexpected v3 write' unless data['indexWrites'] == (migrating ? 1 : 0)
        end
      end
      if data.key?('indexWrites')
        raise 'Missing shelf measurements' unless data.values_at('downloadPasses', 'resumePasses', 'downloadCards',
                                                                 'resumeCards').all? { |n| n && n > 0 }
        if data['indexWrites'] > 0
          raise 'Invalid index write' unless data['indexWrites'] == 1 &&
            data['scanStart'] <= data.fetch('writeStart') && data['writeStart'] <= data.fetch('writeEnd') &&
            data['writeEnd'] <= data['scanEnd']
        end
      end
    end
    raise 'Unexpected event order' unless 0 < data['app'] && data['app'] <= data['delegate'] &&
          data['reading'] >= data['db'] && data['shelf'] >= data['reading'] &&
          data['frame'] >= [data['settings'], data['shelf']].max
    data['prepareMs'] = data['reading'] - data['db']
    data['cleanupMs'] = data['clean'] - data['cleanupStart']
    data['readyMs'] = [data['settings'], data['shelf']].max
    data['afterInitMs'] = data['frame'] - data['app']
    data.transform_values! { |value| value.round(3) }
    puts "EH_RAW #{revision} #{profile} #{index} #{data.to_json}"
    $stdout.flush
    rows << data unless index.zero?
  end
  median = rows.first.keys.map do |key|
    sorted = rows.map { |r| r[key] }.sort
    [key, ((sorted[(runs - 1) / 2] + sorted[runs / 2]) / 2.0).round(3)]
  end.to_h
  puts "EH_SUMMARY #{revision} #{profile} #{median.to_json}"
end
