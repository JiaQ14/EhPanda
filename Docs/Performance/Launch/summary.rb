# Summarize the archived launch samples without starting a simulator.
require 'csv'

def median(values)
  ordered = values.sort
  n = ordered.length
  (ordered[(n - 1) / 2] + ordered[n / 2]) / 2.0
end

def duration(sample, expression)
  last, first = expression.split('-')
  sample.fetch(last) - (first ? sample.fetch(first) : 0)
end

source = ARGV.fetch(0, File.join(__dir__, 'Results-15.csv'))
samples = CSV.read(source, headers: true).map do |row|
  fields = row.to_h
  raise 'Expected all columns' unless row.length == fields.length
  fields.each do |key, value|
    next if ['series', 'rev', 'size'].include?(key) || value.nil?
    fields[key] = Float(value)
    raise "Invalid #{key}" unless fields[key].finite?
  end
  %w[app init delegate dbStart db reading scene cleanupStart clean settings shelf firstTick frame peakMiB maxGap].each do |key|
    raise "Missing #{key}" unless fields.fetch(key)
  end
  %w[prepareMs:reading-db cleanupMs:clean-cleanupStart afterInitMs:frame-app].each do |pair|
    key, diff = pair.split(':')
    raise "Invalid #{key}" if (fields.fetch(key) - duration(fields, diff)).abs > 0.002
  end
  raise 'Invalid display marks' unless fields.fetch('readyMs') == [fields['shelf'], fields['settings']].max &&
                                      fields['frame'] >= fields['readyMs']
  fields
end
samples.group_by { |s| s.values_at('series', 'rev', 'order', 'size') }.each do |key, rows|
  raise "Incomplete group: #{key}" unless rows.map { |r| r['i'] }.sort == (0..7).to_a
end

metrics = %w[app prepareMs shelf settings-shelf readyMs frame afterInitMs cleanupMs clean-frame maxGap peakMiB]
phases = %w[delegate-app intents-delegate bootstrap-intents finish-bootstrap stateStart-finish stateEnd-stateStart
            migration-stateEnd migrationAppeared-migration dbStart-migrationAppeared db-dbStart reading-db
            tabs-reading scene-tabs sceneSent-scene home-sceneSent recentStart-home recentEnd-recentStart
            shelf-recentEnd envStart-shelf envFetch-envStart envEnd-envFetch envAction-envEnd settings-envAction
            frame-settings dbStart-app shelf-reading shelf-app readyMs-app]
puts CSV.generate_line(%w[series revision size n cleanupAfterFrame] + metrics + phases)
samples.reject { |r| r['i'].zero? }.group_by { |s| s.values_at('series', 'rev', 'size') }.each do |key, rows|
  values = (metrics + phases).map do |expr|
    next if key.first == 'control' && phases.include?(expr)
    median(rows.map { |row| duration(row, expr) }).round(3)
  end
  puts CSV.generate_line(key + [rows.length, rows.count { |r| r['clean'] > r['frame'] }] + values)
end
