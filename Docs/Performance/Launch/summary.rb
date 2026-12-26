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
  if fields.key?('gapStart')
    raise 'Invalid gap' unless (fields.fetch('maxGap') - duration(fields, 'gapEnd-gapStart')).abs <= 0.002
  end
  if fields['prepareStart']
    ordered = fields.values_at('db', 'prepareStart', 'prepareEnd', 'reading', 'consumeStart', 'consumeEnd', 'envStart')
    raise 'Invalid preparation order' unless ordered.none?(&:nil?) && ordered == ordered.sort
  end
  if fields['localFrame']
    ordered = fields.values_at('indexStart', 'indexDecoded', 'indexValid', 'indexReady', 'scanStart', 'scanEnd')
    raise 'Invalid library stages' unless ordered.none?(&:nil?) && ordered == ordered.sort &&
      fields['localState'] >= fields['indexReady'] && fields['localShelf'] >= fields['localState'] &&
      fields['localFrame'] >= fields['localTick'] &&
      fields['localTick'] >= [fields['localShelf'], fields['localCover']].max
    raise 'Invalid download fixture' unless fields.values_at('localCount', 'localPages') ==
      (fields['size'] == 'large' ? [256, 48] : [16, 8]) &&
      fields['localUpdates'] >= 1 && fields['indexBytes'] > 0 && fields['rescans'] >= 0
    if fields['indexWrites']
      raise 'Invalid writes' unless [0, 1].include?(fields['indexWrites'])
      if fields['indexWrites'] == 1
        timestamps = fields.values_at('scanStart', 'writeStart', 'writeEnd', 'scanEnd')
        raise 'Invalid write time' unless timestamps.none?(&:nil?) && timestamps == timestamps.sort
      end
      raise 'Invalid shelf passes' unless fields.values_at('downloadPasses', 'resumePasses', 'downloadCards',
                                                           'resumeCards').all? { |n| n && n > 0 }
    end
    modern = fields['diskSchema'] && fields['diskSchema'] != 1
    if fields['series'] == 'upgrade' || modern || fields['series'].start_with?('partial')
      upgrading = fields['series'].end_with?('upgrade') && fields['i'].zero?
      paused = fields['series'].start_with?('partial') ? fields['localCount'] / 8 : 0
      if paused > 0
        raise 'Expected restored downloads' unless fields['pausedCount'] == paused && fields['localUpdates'] >= 2 &&
          fields.fetch('secondState') >= fields['scanEnd']
      end
      raise 'Unexpected index reuse' unless [2, 3].include?(fields['diskSchema']) &&
        fields['rescans'] == (upgrading ? fields['localCount'] : paused)
      if fields['series'].end_with?('from-v2')
        raise 'Expected v2 upgrade' unless fields['diskSchema'] == 3 &&
          fields['indexWrites'] == (fields['i'].zero? ? 1 : 0)
      end
    end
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
optional = %w[prepareEnd-prepareStart reading-prepareEnd consumeEnd-consumeStart envEnd-consumeStart
              gapStart-app gapEnd-app indexStart-settings indexDecoded-indexStart indexValid-indexDecoded
              indexReady-indexValid indexReady-indexStart localState-indexReady localState-settings
              localShelf-localState localCover-localShelf localFrame-localCover localFrame-settings
              localFrame-app localFrame scanEnd-scanStart scanEnd-settings scanEnd-localFrame
              localUpdates rescans indexBytes pausedCount indexWrites writeEnd-writeStart
              secondState-scanEnd localCover-secondState downloadPasses resumePasses downloadCards resumeCards].select do |expr|
  samples.any? { |row| expr.split('-').all? { |field| row[field] } }
end
puts CSV.generate_line(%w[series revision size n cleanupAfterFrame] + metrics + phases + optional)
samples.reject { |r| r['i'].zero? }.group_by { |s| s.values_at('series', 'rev', 'size') }.each do |key, rows|
  values = (metrics + phases + optional).map do |expr|
    next if key.first == 'control' && phases.include?(expr)
    next if optional.include?(expr) && rows.any? { |row| expr.split('-').any? { |field| row[field].nil? } }
    median(rows.map { |row| duration(row, expr) }).round(3)
  end
  puts CSV.generate_line(key + [rows.length, rows.count { |r| r['clean'] > r['frame'] }] + values)
end
