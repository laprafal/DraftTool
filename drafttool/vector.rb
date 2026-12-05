# frozen_string_literal: true

def self.hidden_tag_ancestor?(tag)
  folder = tag.folder
  while folder
    return true unless folder.visible?
    folder = folder.folder
  end
  false
end

# Traverse only reachable definitions; a tag is a property of the drawing
# element itself, so hiding that element is safe across shared definitions.
# Do not hide descendants merely because one occurrence of their parent is off.
def self.visibility_filter(model,omitted)
  disabled = model.layers.to_a.select { |tag| !tag.visible? || hidden_tag_ancestor?(tag) }.to_h { |tag| [tag,true] }
  skip = omitted.map { |obj| obj[:entity] }.to_h { |e| [e,true] }
  hidden = {}
  counts = Hash.new(0)
  seen = {}
  visited = 0
  deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC)+25.0
  walk = lambda do |entities,path|
    entities.each do |e|
      visited += 1
      if visited % 4096 == 0 && Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
        raise 'Limit czasu analizy widoczności. Model bez zmian.'
      end
      next unless e.is_a?(Sketchup::Drawingelement)
      # Preserve section planes; their state is handled by the view.
      next if e.is_a?(Sketchup::SectionPlane)
      next if e.hidden?
      instance = e.is_a?(Sketchup::Group) || e.is_a?(Sketchup::ComponentInstance)
      off = disabled.key?(e.layer)
      off ||= skip.key?(e) || preview?(e) if path.empty?
      off ||= !model.drawing_element_visible?(path+[e]) if instance
      if off
        hidden[e] = true
        counts[[e.class.name, e.layer.name]] += 1
        next
      end
      next unless instance
      definition = e.definition
      next if seen[definition]
      seen[definition] = true
      walk.call(definition.entities,path+[e])
    end
  end
  walk.call(model.entities,[])
  diagnostic = Laprafal::DraftToolDiagnostics
  diagnostic.write("WIDOCZNOŚĆ | sprawdzono #{visited} elementów | #{seen.length} definicji | jawnie ukryjemy #{hidden.length} elementów")
  counts.each { |(type,tag),n| diagnostic.write("WIDOCZNOŚĆ | #{tag} | #{type} | #{n}") }
  hidden.keys
end

def self.save_filtered_copy(model,path,omitted)
  entities = visibility_filter(model,omitted)
  return model.save_copy(path) if entities.empty?
  diagnostic = Laprafal::DraftToolDiagnostics
  opened = model.start_operation('DraftTool – tymczasowy filtr widoczności',true)
  raise 'Nie udało się otworzyć operacji filtrowania.' unless opened
  begin
    entities.each { |e| e.hidden = true }
    raise 'Nie udało się jawnie ukryć wszystkich elementów.' unless entities.all?(&:hidden?)
    model.save_copy(path)
  ensure
    begin
      model.abort_operation
    ensure
      entities.each { |e| e.hidden = false if e.valid? && e.hidden? }
      unless entities.all? { |e| e.valid? && !e.hidden? }
        raise 'Nie udało się przywrócić widoczności wszystkich elementów. Sprawdź model.'
      end
      diagnostic.write("FILTR OK – przywrócono #{entities.length} elementów oryginału")
    end
  end
end

def self.native_vector_test(model,z,omitted=[],keep_copy=false,hatch=[],hatch_warning=nil)
  require 'tmpdir'
  return 'API LayOut nie jest dostępne w tej instalacji.' unless defined?(Layout::SketchUpModel)
  if model.entities.grep(Sketchup::Group).any? { |g| preview?(g) && model.drawing_element_visible?([g]) }
    return 'Ukryj poprzednią grupę podglądu DraftTool (nie usuwaj modelu), dopasuj widok do oryginału i ponów test. W przeciwnym razie silnik uwzględni stary rysunek.'
  end
  started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  lines = []
  report = []
  Dir.mktmpdir('drafttool-vector-') do |dir|
    path = File.join(dir,'source.skp')
    Laprafal::DraftToolDiagnostics.write('WEKTORY START zapisu kopii SKP')
    return 'Nie udało się zapisać kopii testowej.' unless save_filtered_copy(model,path,omitted)
    if keep_copy
      require 'fileutils'
      debug_dir = File.join(ENV['LOCALAPPDATA'] || Dir.tmpdir, 'DraftTool', 'logs')
      FileUtils.mkdir_p(debug_dir)
      debug_path = File.join(debug_dir, 'render-source.skp')
      FileUtils.cp(path,debug_path)
      Laprafal::DraftToolDiagnostics.write("KOPIA DIAGNOSTYCZNA | #{debug_path}")
    end
    Laprafal::DraftToolDiagnostics.write('WEKTORY OK zapis kopii SKP; START tworzenia viewportu')
    saved = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    viewport = Layout::SketchUpModel.new(path, Geom::Bounds2d.new(0,0,10,10))
    viewport.current_scene = 0
    viewport.perspective = false
    viewport.render_mode = Layout::SketchUpModel::VECTOR_RENDER
    viewport.display_background = false
    Laprafal::DraftToolDiagnostics.write('WEKTORY START renderowania natywnego')
    viewport.render
    Laprafal::DraftToolDiagnostics.write('WEKTORY OK renderowanie; START pobierania ścieżek')
    rendered = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    exploded = viewport.entities
    Laprafal::DraftToolDiagnostics.write('WEKTORY OK pobranie ścieżek; START odczytu odcinków')
    counts = Hash.new(0)
    types = Hash.new(0)
    # Calibrate before extraction so duplicate segments can be discarded
    # immediately, in the same model-space tolerance as the previous test.
    unit = 1000.mm.to_f
    origin = viewport.model_to_paper_point(Geom::Point3d.new(0,0,z))
    px = viewport.model_to_paper_point(Geom::Point3d.new(unit,0,z))
    py = viewport.model_to_paper_point(Geom::Point3d.new(0,unit,z))
    check = viewport.model_to_paper_point(Geom::Point3d.new(unit,unit,z-unit))
    ax,ay = px.x-origin.x,px.y-origin.y
    bx,by = py.x-origin.x,py.y-origin.y
    det = ax*by-ay*bx
    scale_x = Math.sqrt(ax*ax+ay*ay)
    scale_y = Math.sqrt(bx*bx+by*by)
    error = Math.hypot(check.x-origin.x-ax-bx,check.y-origin.y-ay-by)
    report = ["DraftTool #{version} – test wektorów natywnych",
              "Zapis kopii: #{(saved-started).round(3)} s",
              "Przygotowanie i render wektorowy: #{(rendered-saved).round(3)} s",
              "Błąd kalibracji na papierze: #{error.round(8)}"]
    report << "Kopia diagnostyczna: %LOCALAPPDATA%/DraftTool/logs/render-source.skp" if keep_copy
    if scale_x > 1e-8 && scale_y > 1e-8 && det.abs > 1e-12 &&
       (scale_x-scale_y).abs/[scale_x,scale_y].max < 0.001 &&
       (ax*bx+ay*by).abs/(scale_x*scale_y) < 0.001 &&
       error/[scale_x,scale_y].max < 0.001
      inv = lambda do |p|
        x,y = p[0]-origin.x,p[1]-origin.y
        [unit*(by*x-bx*y)/det,unit*(ax*y-ay*x)/det]
      end
      progress = {raw: 0, next_log: 100_000, duplicates: 0, collapsed: 0,
                  unique: {}, inv: inv, tolerance: 0.1.mm.to_f,
                  deadline: Process.clock_gettime(Process::CLOCK_MONOTONIC)+30.0}
      read_started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      read_native_paths(exploded, counts, types, progress)
      read_elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC)-read_started
      lines = progress[:unique].values.map do |p,q|
        [Geom::Point3d.new(p[0],p[1],z),Geom::Point3d.new(q[0],q[1],z)]
      end
      report.concat([
        "Typy obiektów: #{counts.map { |k,v| "#{k}: #{v}" }.join(', ')}",
        "Typy punktów ścieżek: #{types.inspect}",
        "Proste odcinki na papierze: #{progress[:raw]}",
        "Usunięte duplikaty: #{progress[:duplicates]}",
        "Odcinki zanikające w tolerancji 0,1 mm: #{progress[:collapsed]}",
        "Odcinki w skali modelu: #{lines.length}",
        "Odczyt i deduplikacja: #{read_elapsed.round(3)} s"
      ])
      Laprafal::DraftToolDiagnostics.write("WEKTORY OK odczyt #{progress[:raw]} | unikalne #{lines.length}")
    else
      report << 'Nie udało się potwierdzić rzutu ortogonalnego i skali. Podgląd zablokowany.'
    end
    # Release references before the temporary SKP is removed.
    exploded = viewport = nil
  end
  report << "Pominięte obiekty: #{omitted.length} (#{omitted.sum { |obj| obj[:faces] }} powierzchni wg audytu)"
  report << "Łączny czas: #{(Process.clock_gettime(Process::CLOCK_MONOTONIC)-started).round(3)} s"
  Laprafal::DraftToolDiagnostics.write(report.join("\n"))
  return 'Nie wygenerowano odcinków. Szczegóły w diagnostyce.' if lines.empty?
  return 'Limit 50 000 odcinków – podgląd zablokowany. Zmniejsz zakres lub ustaw limit powierzchni.' if lines.length > 50_000
  count = draw_preview(model,lines,z,hatch)
  result = "Rzut gotowy: #{count} krawędzi.\nKreskowanie: #{hatch.length} odcinków.\nPominięte ciężkie obiekty: #{omitted.length}.\nCzas renderowania: #{(Process.clock_gettime(Process::CLOCK_MONOTONIC)-started).round(1)} s.\nPodgląd po prawej stronie modelu."
  result += "\n#{hatch_warning}" if hatch_warning
  result
rescue StandardError, ScriptError => e
  Laprafal::DraftToolDiagnostics.write("WEKTORY BŁĄD #{e.full_message}")
  "Test wektorów nie powiódł się: #{e.class}: #{e.message}\n#{Array(e.backtrace).first(5).join("\n")}"
end

def self.accept_native_segment(p,q,progress)
  return unless p && q && p != q
  progress[:raw] += 1
  inv = progress[:inv]
  pp,qq = inv.call(p),inv.call(q)
  tolerance = progress[:tolerance]
  key = [pp,qq].map { |v| [(v[0]/tolerance).round,(v[1]/tolerance).round] }.sort
  if key[0] == key[1]
    progress[:collapsed] += 1
  elsif progress[:unique].key?(key)
    progress[:duplicates] += 1
  else
    progress[:unique][key] = [pp,qq]
  end
  if progress[:raw] >= progress[:next_log]
    Laprafal::DraftToolDiagnostics.write("WEKTORY ODCZYT | #{progress[:raw]} surowych | #{progress[:unique].length} unikalnych")
    progress[:next_log] += 100_000
  end
  if progress[:raw] > 2_000_000 || progress[:unique].length > 150_000 ||
     (progress[:raw] % 4096 == 0 && Process.clock_gettime(Process::CLOCK_MONOTONIC) > progress[:deadline])
    raise "Limit analizy wektorów: #{progress[:raw]} surowych / #{progress[:unique].length} unikalnych. Podgląd nie powstał."
  end
end

def self.read_native_paths(entity,counts,types,progress)
  counts[entity.class.name] += 1
  if entity.is_a?(Layout::Group)
    entity.entities.each { |child| read_native_paths(child,counts,types,progress) }
  elsif entity.is_a?(Layout::Path)
    points = entity.points
    kinds = entity.point_types
    kinds.each { |k| types[k] += 1 }
    return if entity.style.stroked == false
    return unless points.length == kinds.length
    first = previous = nil
    points.zip(kinds).each do |p,k|
      xy = [p.x.to_f,p.y.to_f]
      case k
      when Layout::Path::POINT_TYPE_MOVE_TO
        first = previous = xy
      when Layout::Path::POINT_TYPE_LINE_TO
        accept_native_segment(previous,xy,progress)
        previous = xy
      when Layout::Path::POINT_TYPE_CLOSE
        accept_native_segment(previous,first,progress)
        first = previous = nil
      else
        previous = nil
      end
    end
  end
end

