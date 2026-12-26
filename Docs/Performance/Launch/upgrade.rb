# Inspect only the detached, randomly named launch fixture in the dedicated simulator.
# Never copy a device database or print book names, settings or file paths.
require 'digest'
require 'base64'

class UpgradeAudit
  COLUMNS = %w[ZGALLERYDETAILMO.ZGID ZGALLERYMO.ZGID ZGALLERYMO.ZLASTOPENDATE ZGALLERYSTATEMO.ZGID].freeze
  INDEX_SQL = <<~SQL.freeze
    SELECT upper(t.name || '.' || c.name)
    FROM sqlite_master t JOIN pragma_index_list(t.name) i JOIN pragma_index_info(i.name) c
    WHERE t.type = 'table' AND upper(t.name) IN ('ZGALLERYMO','ZGALLERYDETAILMO','ZGALLERYSTATEMO')
      AND i."unique" = 0 AND i.partial = 0
    GROUP BY t.name, i.name HAVING count(*) = 1 AND upper(c.name) IN ('ZGID','ZLASTOPENDATE')
    ORDER BY 1;
  SQL
  DATA_SQL = <<~SQL.freeze
    SELECT ZGID, ZTITLE, ZCATEGORY, ZPAGECOUNT, ZPOSTEDDATE, ZLASTOPENDATE, hex(ZTAGS)
    FROM ZGALLERYMO ORDER BY ZGID;
    SELECT ZGID, ZREADINGPROGRESS FROM ZGALLERYSTATEMO ORDER BY ZGID;
    SELECT hex(ZTAGTRANSLATOR), hex(ZSETTING) FROM ZAPPENVMO;
  SQL

  def initialize(sim, bundle, uuid, profile)
    raise 'Invalid launch case' unless /\A[0-9a-f-]{36}\z/.match?(uuid)
    @sim, @bundle, @uuid, @profile = sim, bundle, uuid, profile
    @history, @positions, @books = profile == 'large' ? [16_384, 4096, 256] : [64, 48, 16]
    @before = snapshot(-1, 1, [])
  end

  def verify(index)
    raise 'Data changed during upgrade' unless @before == snapshot(index, 3, COLUMNS)
  end

  def verify_interrupted(stage)
    columns = %w[checkpoint staged].include?(stage) ? [] : COLUMNS
    schema = stage == 'saved' ? 3 : 1
    raise 'Data changed on interruption' unless @before == snapshot(stage, schema, columns)
  end

  private

  # Independently reconstruct the v3 arrays as the original numbered file/UUID pairs.
  def page_map(library)
    entries = library.fetch('directories')
    raise 'Unexpected library size' unless entries.size == @books
    entries.transform_values do |raw|
      dense = raw['dense']
      entry = dense ? dense.fetch('summary') : raw.dig('mapped', 'entry') || raw
      item = entry.fetch('item')
      raise 'Unexpected stored URLs' unless item.fetch('remoteImageURLs').empty? && item.fetch('originalImageURLs').empty?
      if dense
        files = dense.fetch('files')
        bytes = Base64.strict_decode64(dense.fetch('identifiers'))
        raise 'Invalid packed pages' unless bytes.bytesize == files.length * 16
        ids = bytes.unpack('H32' * files.length)
        pages = files.each_with_index.map { |name, i| [i + 1, name, ids.fetch(i)] }
      else
        pages = item.fetch('pageFiles').map do |i, name|
          [Integer(i), name, item.fetch('pageIdentifiers').fetch(i).delete('-').downcase]
        end.sort
      end
      [item.fetch('gallery').fetch('gid'), item.fetch('status'), item.fetch('directoryIdentifier'), pages]
    end
  end

  def snapshot(index, expected_schema, expected_columns)
    path, status = Open3.capture2('xcrun', 'simctl', 'get_app_container', @sim, @bundle, 'data')
    raise 'No isolated data container' unless status.success? && path.strip.start_with?('/')
    root = File.join(path.strip, 'Library/Application Support', "Launch-#{@uuid}")
    db = File.join(root, 'Model.sqlite')
    library = JSON.parse(File.read(File.join(root, 'GalleryCacheLibraryIndex-v1.json')))
    schema = library.fetch('schemaVersion')
    raise 'Wrong disk schema' unless schema == expected_schema
    columns, status = Open3.capture2('sqlite3', '-batch', '-init', '/dev/null', '-readonly', db, INDEX_SQL)
    raise 'Unexpected physical indexes' unless status.success? && columns.split == expected_columns
    digest = Digest::SHA256.new
    rows = 0
    IO.popen(['sqlite3', '-batch', '-init', '/dev/null', '-readonly', db, DATA_SQL]) do |stream|
      stream.each_line do |line|
        digest.update(line)
        rows += 1
      end
    end
    raise 'Missing fixture rows' unless $?.success? && rows == @history + @positions + 1
    metadata = Digest::SHA256.file(File.join(root, 'ReadingMetadata-v1.json')).hexdigest
    puts "EH_AUDIT #{@profile} #{index} schema=#{schema} indexes=#{columns.split.length} rows=#{rows}"
    [digest.hexdigest, metadata, page_map(library)]
  end
end
