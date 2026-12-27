# Offline audit of the final Release measurements, not a benchmark or a test runner.
require 'csv'
require 'open3'
require 'rbconfig'

def check(label, value, expected)
  raise "#{label}: got #{value.inspect}, expected #{expected.inspect}" unless value == expected
end

def records(name)
  CSV.read(File.join(__dir__, "#{name}.csv"), headers: true).map(&:to_h)
end

def summarize(script, *args, first: false)
  env = { 'EH_FIRST_UPGRADE' => first ? '1' : nil }
  out, err, status = Open3.capture3(env, RbConfig.ruby, File.join(__dir__, script), *args)
  raise "#{script}: #{err}" unless status.success?
  CSV.parse(out, headers: true).map(&:to_h)
end

def median(values)
  sorted = values.sort
  n = sorted.length
  (sorted.fetch((n - 1) / 2) + sorted.fetch(n / 2)) / 2.0
end

def regression
  cases = records('Results-40')
  devices = cases.first.keys.drop(1)
  check('test names', [cases.size, cases.map { |r| r.fetch('case') }.uniq.size], [392, 392])
  check('simulators', devices, ['iPhone 18 Pro 27.0', 'iPhone 17 Pro 26.5',
                                'iPad mini (A17 Pro) 26.5', 'iPad mini (A17 Pro) 27.0'])
  devices.each do |device|
    stats = cases.group_by { |r| r.fetch(device) }.transform_values(&:size)
    expected = { 'Passed' => 345, 'Skipped' => 47 }
    expected.merge!('Passed' => 343, 'Failed' => 2) if device == 'iPhone 18 Pro 27.0'
    check(device, stats, expected)
  end
  failures = cases.select { |r| r.values.include?('Failed') }.map { |r| r['case'] }.sort
  details = records('Results-40-failures')
  runs = details.group_by { |r| r['run'] }
  check('assertions', runs.transform_values(&:size),
        'full' => 22, 'titles1' => 33, 'titles2' => 26, 'titles3' => 31, 'titles4' => 33)
  check('failed tests', failures, %w[ReadingLibraryTests/testLibraryTitleFollowsScrolling()
                                     WaterfallLayoutTests/testRootTitlesAfterScrollingAndSwitchingTabs()])
  runs.each { |name, rows| check(name, rows.map { |r| r['case'] }.uniq.sort, failures) }
  # ReadingLibraryTests gained exactly one source line above these assertions.
  signatures = details.group_by { |r| r['revision'] }.transform_values do |rows|
    rows.map do |r|
      shift = r['revision'] == 'e89a391a' && r['file'] == 'ReadingLibraryTests.swift' ? 1 : 0
      [r['case'], Integer(r['line']) - shift, r['message']]
    end.uniq.sort
  end
  check('assertion signatures', signatures.fetch('6bd2285d').size, 30)
  check('same signatures', signatures.fetch('6bd2285d'), signatures.fetch('e89a391a'))
  puts '40: 392 x 4; 1378 passed, 188 skipped, 2 failed (30 shared title assertion signatures)'
end

def launch
  file = File.join(__dir__, 'Launch/Results-41.csv')
  samples = records('Launch/Results-41')
  check('process count', samples.size, 160)
  revisions = samples.group_by { |r| Integer(r['order']) }.sort.map do |_, rows|
    check('revisions per batch', rows.map { |r| r['rev'] }.uniq.size, 1)
    rows.first['rev']
  end
  check('launch order', revisions, %w[6bd2285d2cbb e89a391a e89a391a 6bd2285d2cbb] + ['e89a391a'] * 6)
  groups = summarize('Launch/summary.rb', file)
  ready, reopened = groups.partition { |r| r['series'] == 'downloads' }
  first = summarize('Launch/summary.rb', file, first: true)
  check('upgrade sample counts', [first, reopened].map { |rows| rows.map { |r| Integer(r['n']) } },
        [[3] * 4, [21] * 4])
  check('steady state', ready.map { |r| r['n'] }, ['14'] * 4)
  metrics = %w[localFrame bothReady peakMiB scanEnd-scanStart maxGap frame bothReady-settings]
  ready.group_by { |r| r['size'] }.each do |size, pair|
    base, branch = pair.sort_by { |r| r['revision'] }
    metrics.each do |name|
      a, b = [base, branch].map { |r| Float(r.fetch(name)) }
      puts format('41: %-5s %-20s %8.2f -> %8.2f (%6.2fx)', size, name, a, b, a / b)
    end
  end
  checks = records('Results-41-checks').group_by { |r| r.values_at('order', 'size') }
  expected = samples.select { |r| Integer(r['order']) >= 5 }.map { |r| r.values_at('order', 'size') }.uniq
  check('matched stores', checks.keys.sort, expected.sort)
  checks.each do |key, rows|
    check(key, rows.map { |r| r.values_at('i', 'schema', 'indexes') },
          [%w[-1 1 0], %w[0 3 4], %w[7 3 4]])
    check(key, rows.map { |r| r['rows'] }.uniq, [key.last == 'large' ? '20481' : '113'])
    scope = 'history+progress+translations+metadata'
    scope += '+settings+pages' if Integer(key.first) >= 7
    check(key, rows.map { |r| r['comparison'] }.uniq, [scope])
  end
  check('verified stores', checks.size, 12)
  puts '41: 12 old stores, 84 subsequent launches; 8 stores include settings and page identity checks'
end

def paired
  { '42' => [44, 35, 6], '43' => [18, 18, 8] }.each do |group, expected|
    pairs = summarize('compare.rb', group).group_by { |r| r['scenario'] }
    speeds = pairs.transform_values do |rows|
      rows.flat_map do |r|
        [1, 2].map { |i| Float(r.fetch("base#{i}_ms")) / Float(r.fetch("new#{i}_ms")) }
      end
    end
    check("pairs #{group}", speeds.values.map(&:size).uniq, [4])
    counts = [speeds.size, speeds.values.count { |v| v.min > 1 }, speeds.values.count { |v| v.min > 10 }]
    check(group, counts, expected)
    puts "#{group}: #{counts[0]} metrics, #{counts[1]} faster and #{counts[2]} over 10x in all four pairs"
    speeds.each do |name, values|
      next unless name.match?(/\A(Database |Shelf |HomePNG .*n=4096|Tags completion|Library sort)/)
      puts format('    %-38s %6.2fx .. %6.2fx', name, *values.minmax)
    end
  end
  check('combined mount and scroll', summarize('compare.rb', '42', '--combined').length, 10)
end

def vertical
  rows = records('Results-44')
  devices = rows.group_by { |r| r['sim'] }
  check('stress devices', devices.keys.sort, %w[pad26 pad27 phone26 phone27])
  devices.each do |device, samples|
    passes = samples.group_by { |r| Integer(r['pass']) }
    check(device, passes.keys.sort, (0...24).to_a)
    passes.each do |pass, pages|
      check("#{device} pass #{pass}", pages.map { |r| Integer(r['page']) }, (1..9).to_a + [1025, 2048])
      check('warm mode', pages.map { |r| r['warm'] }.uniq, [pass.odd?.to_s])
    end
    passes.values.group_by { |pages| pages.first['warm'] }.each do |warm, cycles|
      # From the first page ready to the last: exclude opening the first page.
      totals = cycles.map do |pages|
        turns = pages.drop(1)
        wait = turns.sum { |r| Float(r.fetch('wait_ms')) }
        [wait, wait + turns.sum { |r| Float(r.fetch('pre_ms')) }]
      end
      puts format('44: %-7s warm=%-5s wait=%.2f incl. pauses=%.2f ms', device, warm,
                  *totals.transpose.map { |v| median(v) })
    end
  end
  stalls = rows.select { |r| Float(r.fetch('wait_ms')) > 100 }
  check('outliers', stalls.map { |r| r.values_at('sim', 'pass', 'page') }.sort, [%w[pad26 2 7], %w[pad27 2 9]])
  puts format('44: %d targets, %d above 100 ms, max %.2f ms', rows.size, stalls.size,
              stalls.map { |r| Float(r['wait_ms']) }.max)
end

def paced
  key = %w[order sim variant scenario]
  runs = records('Results-45').group_by { |r| r.values_at(*key) }
  hits = records('Results-45-hits')
  check('hit sessions', hits.map { |r| r.values_at(*key) }.sort, runs.keys.sort)
  layouts = %w[single dualRTL vertical]
  sessions = [%w[1 phone27 base], %w[2 phone27 new], %w[3 pad26 new], %w[6 pad26 new],
              %w[7 phone27 new], %w[8 phone27 base]]
  expected = sessions.flat_map do |run|
    modes = run.last == 'new' ? %w[Demand Warm] : ['Demand']
    layouts.product(modes).map { |layout, mode| run + [layout + mode] }
  end
  check('complete sessions', runs.keys.sort, expected.sort)
  hits.each do |r|
    values = (1..5).map { |i| Integer(r.fetch("pass#{i}")) }
    check('hit bounds', values.all? { |v| (0..8).cover?(v) }, true)
    next unless r['sim'] == 'phone27'
    check(r.values_at(*key), values.sum, r['scenario'].end_with?('Warm') ? 40 : 0)
  end
  medians = runs.transform_values do |rows|
    check('metrics', rows.map { |r| r['metric'] }.sort, %w[first jumps2 mount refresh55 steps8 sync10 turns10])
    samples = rows.map do |r|
      values = (1..5).map { |i| Float(r.fetch("sample#{i}_ms")) }
      check(r.values_at(*key, 'metric'), median(values), Float(r['median_ms']))
      [r['metric'], values]
    end.to_h
    # Sum before taking medians; the two shortcuts differ in actual data.
    sums = samples['steps8'].zip(samples['jumps2']).map { |a, b| a + b }
    check('same-pass wait', sums, samples.fetch('turns10'))
    samples.transform_values { |v| median(v) }
  end
  [%w[1 2], %w[8 7]].each do |base, branch|
    layouts.each do |layout|
      a = medians.fetch([base, 'phone27', 'base', layout + 'Demand'])
      b = medians.fetch([branch, 'phone27', 'new', layout + 'Warm'])
      puts format('45: %s/%s %-9s 8 steps %.2fx, with jumps %.2fx', base, branch, layout,
                  a['steps8'] / b['steps8'], a['turns10'] / b['turns10'])
    end
  end
  errors = File.readlines(File.join(__dir__, 'Results-45-failures.txt'))
  check('aborted sessions', errors.grep(/^# \d+ pad26 base/).map { |s| s.split[1] }, %w[4 5])
  check('exceptions', errors.grep(/NSInternalInconsistencyException/).size, 2)
  puts '45: both iPad baseline exceptions retained; no iPad ratios'
end

def interruptions
  stages = %w[checkpoint staged replaced encoded saved]
  stores = records('Results-46').group_by { |r| r.values_at('stage', 'size') }
  check('interrupted stores', stores.keys.sort, stages.product(%w[small large]).sort)
  stores.each do |(stage, size), points|
    books, rows = size == 'small' ? [16, 113] : [256, 20_481]
    paused = books / 8
    check(stage, points.map { |r| r.fetch('point') }, ['-1', stage, '0', '1'])
    check(stage, points.map { |r| Integer(r.fetch('rows')) }.uniq, [rows])
    interrupted = [stage == 'saved' ? 3 : 1, stages.index(stage) < 2 ? 0 : 4]
    check(stage, points.map { |r| [Integer(r['schema']), Integer(r['indexes'])] },
          [[1, 0], interrupted, [3, 4], [3, 4]])
    points.drop(2).each do |r|
      rebuild = stage != 'saved' && r['point'] == '0'
      check(stage, r.values_at('books', 'paused', 'rescans', 'writes').map { |s| Integer(s) },
            [books, paused, rebuild ? books : paused, rebuild ? 1 : 0])
      check('restored paused sources', Integer(r.fetch('updates')) >= 2, true)
    end
  end
  puts '46: 10 interrupted upgrades; 40 audit points, 20 successful restarts'
end

def group_strip
  groups = records('Results-47').group_by { |row| row.values_at('target', 'items') }
  check('group strip matrix', groups.keys.sort, %w[ph pd phone27 pad26].product(%w[256 4096]).sort)
  groups.each do |(target, size), rows|
    order = (0...8).flat_map { |pass| [pass.even?, pass.odd?].map { |fast| [pass.to_s, fast.to_s] } }
    check(target, rows.map { |row| row.values_at('pass', 'optimized') }, order)
    check(target, rows.map { |row| Integer(row.fetch('checksum')) }.uniq, [size == '256' ? 5696928 : 22700592])
    old, current = %w[false true].map do |optimized|
      times = rows.select { |row| row['optimized'] == optimized }.map { |row| Float(row.fetch('ms_per_projection')) }
      check('valid timing', times.all? { |ms| ms.positive? && ms.finite? }, true)
      median(times)
    end
    printf "47: %-7s %4s %.4f -> %.4f ms (%5.2fx)\n", target, size, old, current, old / current
  end
end

regression
launch
paired
vertical
paced
interruptions
group_strip
