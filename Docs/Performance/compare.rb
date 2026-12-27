# Recompute the final paired comparisons from the console exports (no simulator required).
require 'csv'
require 'json'

def sample(line)
  key = line.sub(/\AEH_PERF /, '').gsub(/\b(?:median_ms|samples_ms|checksum|deepest|provider_calls)=(?:\[[^\]]*\]|\S+)\s*/, '').strip
  median = Float(line[/\bmedian_ms=(\S+)/, 1])
  raise "Invalid timing: #{key}" unless median.finite? && median > 0
  samples = line[/\bsamples_ms=(\[[^\]]*\])/, 1]
  if samples
    raw = JSON.parse(samples)
    values = raw.sort
    n = { 'Database' => 7, 'ShelfFiles' => 8 }.fetch(key.split.first, 5)
    raise "Unexpected samples: #{key}" unless values.length == n && values.all? { |x| x.finite? && x > 0 }
    value = (values[(n - 1) / 2] + values[n / 2]) / 2.0
    raise "Median mismatch: #{key}" unless (value - median).abs < 0.000001
  end
  [key, { ms: median, raw: raw, checksum: line[/\bchecksum=(\d+)/, 1], deepest: line[/\bdeepest=(\[.*\])/, 1],
          calls: line[/\bprovider_calls=(\d+)/, 1] }]
end

def sessions(file, group)
  current = nil
  runs = []
  File.foreach(file, chomp: true) do |line|
    case line
    when /\A# (base 6bd2285d|new e89a391a) (.+)\z/
      raise 'Missing XCTest result' if current
      current = { source: $1.split.first, device: $2, rows: {} }
    when /\AEH_PERF /
      key, measurement = sample(line)
      raise "Duplicate #{key}" if current[:rows].key?(key)
      current[:rows][key] = measurement
    when /\AExecuted (\d+) tests, with 0 failures \(0 unexpected\)/
      actual = $1.to_i
      expected = group == 42 ? [11, 44] : { 'base' => [4, 18], 'new' => [5, 24] }.fetch(current[:source])
      raise "Wrong sample count: #{file}" unless [actual, current[:rows].length] == expected
      rows = current[:rows].values
      counts = %i[raw checksum deepest].map { |field| rows.count { |row| row[field] } }
      expected_fields = group == 42 ? [39, 23, 6] : [rows.length - 2, 18, 0]
      raise "Missing evidence: #{file}" unless counts == expected_fields
      runs << current
      current = nil
    else
      raise "Unrecognized record in #{file}"
    end
  end
  raise "Incomplete capture: #{file}" if current || runs.length != 2
  runs
end

def combined(rows)
  # Timings in the two arrays were taken in the same pass. Sum before sorting.
  pairs = {}
  rows.each do |key, entry|
    next unless key.match?(/\ATag(?:List|Menu) .* mount /)
    action = key.start_with?('TagMenu ') ? 'scroll12' : 'scroll'
    other = rows.fetch(key.sub(' mount ', " #{action} "))
    values = entry.fetch(:raw).zip(other.fetch(:raw)).map { |a, b| a + b }
    pairs[key.sub(' mount ', " mount+#{action} ")] = { ms: values.sort.fetch(2) }
  end
  raise 'Expected five combined cases' unless pairs.length == 5
  pairs
end

group = Integer(ARGV.fetch(0, '42'))
totals = ARGV[1] == '--combined'
valid = ARGV.length <= 1 || (group == 42 && totals && ARGV.length == 2)
raise 'Use 42 [--combined] or 43' unless [42, 43].include?(group) && valid
checksums = {}
scenarios = nil
puts CSV.generate_line(%w[device scenario base1_ms new1_ms speed1 base2_ms new2_ms speed2 checksum])
[1, 3].each do |first|
  runs = [first, first + 1].flat_map { |n| sessions(File.join(__dir__, "Results-#{group}-pair#{n}.txt"), group) }
  raise 'Expected ABBA' unless runs.map { |r| r[:source] } == %w[base new new base]
  device = runs.first[:device]
  expected_device = first == 1 ? 'iPhone 18 Pro 27.0' : 'iPad mini (A17 Pro) 26.5'
  raise 'Device mismatch' unless runs.all? { |r| r[:device] == expected_device }
  paired = runs.first[:rows].keys
  scenarios ||= paired.sort
  raise 'Different scenarios across devices' unless paired.sort == scenarios
  runs.each do |run|
    extras = run[:rows].keys - paired
    expected = []
    if group == 43 && run[:source] == 'new'
      expected = %w[oneByOne batch].product([1, 6, 12]).map { |name, n| "ShelfFiles #{name} n=#{n} repeats=24" }
    end
    raise 'Unexpected unpaired metrics' unless extras.sort == expected.sort
  end
  measurements = runs.map { |run| run.fetch(:rows) }
  paired.each do |key|
    entries = measurements.map { |rows| rows.fetch(key) }
    sums = entries.map { |row| row[:checksum] }
    checksums[key] = sums.first unless checksums.key?(key)
    raise "Checksum mismatch: #{key}" unless sums.all? { |x| x == checksums[key] }
    raise "Different scroll depth: #{key}" unless entries.map { |row| row[:deepest] }.uniq.size == 1
    if key.start_with?('TagReflow ')
      expected = key.include?('resize=false') ? %w[11520 0 0 11520] : ['11520'] * 4
      raise "Reflow mismatch: #{key}" unless entries.map { |row| row[:calls] } == expected
    end
  end
  measurements = measurements.map { |rows| combined(rows) } if totals
  measurements.first.each_key do |key|
    a, b, c, d = measurements.map { |rows| rows.fetch(key).fetch(:ms) }
    puts CSV.generate_line([device, key, a, b, (a / b).round(4), d, c, (d / c).round(4), checksums[key]])
  end
end
