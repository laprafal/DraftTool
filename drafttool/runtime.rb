# frozen_string_literal: true

def self.version
  '0.0.20-dev'
end

def self.preview?(entity)
  entity.is_a?(Sketchup::Group) && entity.get_attribute('DraftTool', 'section_preview') == true
end

def self.smoke_test
  model = Sketchup.active_model
  plane = model.entities.active_section_plane
  return 'Najpierw zakończ edycję grupy lub komponentu.' if model.active_path
  return 'Aktywuj poziomą płaszczyznę przekroju na głównym poziomie modelu.' unless plane
  camera = model.active_view.camera
  return 'Ustaw widok z góry i rzut równoległy.' if camera.perspective? || camera.direction.z > -0.99999
  a, b, c, d = plane.get_plane.map(&:to_f)
  norm = Math.sqrt(a*a + b*b + c*c)
  return 'Przekrój musi być poziomy.' unless norm.positive? && c.abs/norm > 0.99999
  z = -d/c
  tolerance = 0.01 / 25.4
  stats = {visited: 0, faces: 0, skipped: 0, crossing: 0, truncated: false}
  segments = []
  selected = model.selection.to_a.select { |e| !preview?(e) && (e.is_a?(Sketchup::Face) || e.is_a?(Sketchup::Group) || e.is_a?(Sketchup::ComponentInstance)) }
  choices = ['Geometria luzem', 'Zaznaczone ściany', 'Brak']
  default = choices[0]
  input = UI.inputbox(['Źródło kreskowania ścian', 'Rozstaw kreskowania (mm)', 'Obrysy wyposażenia', 'Dokładność próbkowania (mm)', 'Metoda obrysów'], [default, 70.0, 'Tak', 10.0, 'Wektory – pomiń ciężkie'], [choices.join('|'), '', 'Tak|Nie', '', 'Wektory – pomiń ciężkie|Wektory natywne – test|Proxy – przelicz|Proxy – użyj ostatnich|Poprzedni algorytm'], 'DraftTool – rzut techniczny')
  return 'Anulowano.' unless input
  mode, spacing, furniture, sampling, outline_method = input
  diagnostic = Laprafal::DraftToolDiagnostics
  diagnostic.start(model, outline_method)
  audit = diagnostic.audit(model, structured: true)
  omitted = []
  if outline_method == 'Wektory – pomiń ciężkie'
    return 'Audyt niekompletny – filtrowanie przerwane, model bez zmian.' if audit[:failure]
    answer = UI.inputbox(['Limit powierzchni na obiekt (0 = bez limitu)'], [20000], 'DraftTool – filtr ciężkich komponentów')
    return 'Anulowano.' unless answer
    limit = answer.first.to_i
    return 'Limit nie może być ujemny.' if limit < 0
    omitted = audit[:objects].select { |obj| limit > 0 && obj[:faces] > limit }.sort_by { |obj| -obj[:faces] }
    diagnostic.write("FILTR | limit #{limit} pow. | pominiętych #{omitted.length} / #{audit[:objects].length}")
    omitted.each { |obj| diagnostic.write("POMINIĘTY #{obj[:name]} | #{obj[:faces]} pow. | #{obj[:edges]} kraw.") }
    if omitted.any?
      list = omitted.first(15).map { |obj| "#{obj[:name]} – #{obj[:faces]} pow." }.join("\n")
      list += "\n... oraz #{omitted.length-15} kolejnych; pełna lista w konsoli." if omitted.length > 15
      return 'Anulowano filtrowanie.' unless UI.messagebox("Pominąć #{omitted.length} ciężkich obiektów tylko w kopii do renderowania?\n\n#{list}\n\nUwaga: pomijamy całe grupy główne, także ich lekkie części. Oryginał zostanie przywrócony.", MB_YESNO) == IDYES
    end
  end
  diagnostic.write("START generowania | przekrój #{(z*25.4).round(2)} mm")
  if ['Wektory natywne – test','Wektory – pomiń ciężkie'].include?(outline_method)
    result = native_vector_test(model,z,omitted)
    diagnostic.write(result)
    return result
  end
  sampling = sampling.to_f
  return 'Dokładność próbkowania musi wynosić od 5 do 50 mm.' unless sampling.between?(5,50)
  spacing = spacing.to_f
  return 'Rozstaw kreskowania musi wynosić od 10 do 500 mm.' unless spacing.between?(10,500)
  return 'Najpierw zaznacz grupy lub powierzchnie ścian na głównym poziomie modelu.' if mode == choices[1] && selected.empty?
  wall_segments = Hash.new { |h,k| h[k] = [] }
  wall_source = lambda do |path|
    root = path.first
    if mode == choices[0] && root.is_a?(Sketchup::Face)
      :loose
    elsif mode == choices[1] && selected.include?(root)
      root.is_a?(Sketchup::Face) ? :loose : root.persistent_id
    end
  end
  started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  diagnostic.write('START obliczania przecięć')
  walk(model, model.entities, Geom::Transformation.new, [], z, tolerance, stats, segments, wall_segments, wall_source)
  diagnostic.write("KONIEC obliczania przecięć | #{stats[:visited]} elementów")
  elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
  unique = unique_segments(segments, tolerance)
  report = [
    "DraftTool #{version}",
    "Wysokość przekroju: #{(z*25.4).round(2)} mm",
    "Przeanalizowane elementy: #{stats[:visited]}",
    "Pominięte grupy i komponenty poza przekrojem: #{stats[:skipped]}",
    "Sprawdzone powierzchnie: #{stats[:faces]}",
    "Powierzchnie przecinające przekrój: #{stats[:crossing]}",
    "Unikalne odcinki przekroju: #{unique.size}",
    "Czas analizy: #{elapsed.round(3)} s",
    "Pełna analiza: #{stats[:truncated] ? 'Nie' : 'Tak'}"
  ].join("\n")
  return report + "\nOsiągnięto limit. Nie wygenerowano podglądu." if stats[:truncated]
  return report + "\nNie znaleziono odcinków przekroju." if unique.empty?
  diagnostic.write('START kreskowania')
  hatch, rejected = [], 0
  wall_segments.each_value do |cuts|
    lines, odd = hatch_segments(unique_segments(cuts, tolerance), z, spacing / 25.4, tolerance)
    hatch.concat(lines)
    rejected += odd
    return report + "\nPrzekroczono limit kreskowania. Zwiększ rozstaw." if hatch.length > 20_000
  end
  report += "\nOdcinki kreskowania: #{hatch.length}\nPominięte niejednoznaczne linie kreskowania: #{rejected}"
  report += "\nNie znaleziono przekrojów ścian dla wybranego źródła." if wall_segments.empty? && mode != 'Brak'
  diagnostic.write('KONIEC kreskowania')
  outlines = []
  if furniture == 'Tak'
    diagnostic.write('START obrysów wyposażenia')
    outlines, detail = if outline_method == 'Poprzedni algorytm'
      furniture_outlines(model, z, sampling/25.4, wall_segments.keys)
    else
      proxy_outlines(model, z, sampling/25.4, wall_segments.keys, outline_method == 'Proxy – użyj ostatnich')
    end
    report += "\n" + detail
    diagnostic.write(detail)
    diagnostic.write("KONIEC obrysów wyposażenia")
  end
  return report + "\nAnulowano podgląd." unless UI.messagebox(report + "\n\nWygenerować podgląd po prawej stronie modelu?", MB_YESNO) == IDYES
  diagnostic.write('START tworzenia geometrii podglądu')
  count = draw_preview(model, unique, z, hatch, outlines)
  diagnostic.write("KONIEC tworzenia podglądu | #{count} krawędzi")
  diagnostic.write(report)
  report + "\nUtworzono podgląd: #{count} krawędzi przekroju. Dopasuj widok do całości modelu. Cofnij, aby przywrócić poprzedni stan."
rescue StandardError, ScriptError => e
  Laprafal::DraftToolDiagnostics.write("BŁĄD #{e.full_message}")
  raise
end

def self.walk(model, entities, transform, path, z, tolerance, stats, segments, wall_segments, wall_source)
  current = nil
  entities.each do |entity|
    current = entity
    if stats[:visited] >= 500_000
      stats[:truncated] = true
      break
    end
    stats[:visited] += 1
    group = entity.is_a?(Sketchup::Group)
    component = entity.is_a?(Sketchup::ComponentInstance)
    face = entity.is_a?(Sketchup::Face)
    next unless group || component || face
    next if preview?(entity) || entity.hidden?
    entity_path = path + [entity]
    next unless model.drawing_element_visible?(entity_path)
    if group || component
      child_transform = transform * entity.transformation
      bounds = entity.definition.bounds
      next unless bounds.valid?
      low, high = (0..7).map { |i| bounds.corner(i).transform(child_transform).z }.minmax
      if z < low-tolerance || z > high+tolerance
        stats[:skipped] += 1
        next
      end
      traced = path.empty? || entity.definition.entities.length >= 10_000
      desc = entity_path.map { |e| Laprafal::DraftToolDiagnostics.description(e) }.join(' > ') if traced
      Laprafal::DraftToolDiagnostics.write("PRZEKRÓJ START #{desc}") if traced
      walk(model, entity.definition.entities, child_transform, entity_path, z, tolerance, stats, segments, wall_segments, wall_source)
      Laprafal::DraftToolDiagnostics.write("PRZEKRÓJ #{stats[:truncated] ? 'LIMIT' : 'OK'} #{desc}") if traced
      break if stats[:truncated]
    else
      stats[:faces] += 1
      low, high = entity.vertices.map { |v| v.position.transform(transform).z-z }.minmax
      next if low > tolerance || high < -tolerance
      next if low.abs <= tolerance && high.abs <= tolerance
      cuts = face_segments(entity, transform, z, tolerance)
      unless cuts.empty?
        stats[:crossing] += 1
        segments.concat(cuts)
        key = wall_source.call(entity_path)
        wall_segments[key].concat(cuts) if key
      end
    end
  end
rescue StandardError, ScriptError => e
  unless stats[:error_logged]
    stats[:error_logged] = true
    context = path.dup
    context << current if current && current.valid?
    names = context.map do |item|
      if item.is_a?(Sketchup::Group) || item.is_a?(Sketchup::ComponentInstance)
        Laprafal::DraftToolDiagnostics.description(item)
      else
        "#{item.typename} [PID #{item.persistent_id}]"
      end
    end
    Laprafal::DraftToolDiagnostics.write("PRZEKRÓJ BŁĄD | #{names.join(' > ')} | #{e.class}: #{e.message}")
  end
  raise
end


# Intersect all face boundary loops with the horizontal plane. Classify
# each interval's midpoint in local coordinates to respect holes/concavity.
def self.face_segments(face, transform, z, tolerance)
  points = []
  face.edges.each do |edge|
    p = edge.start.position.transform(transform)
    q = edge.end.position.transform(transform)
    dp, dq = p.z-z, q.z-z
    points << Geom::Point3d.new(p.x,p.y,z) if dp.abs <= tolerance
    points << Geom::Point3d.new(q.x,q.y,z) if dq.abs <= tolerance
    if (dp < -tolerance && dq > tolerance) || (dq < -tolerance && dp > tolerance)
      t = dp/(dp-dq)
      points << Geom::Point3d.new(p.x+(q.x-p.x)*t,p.y+(q.y-p.y)*t,z)
    end
  end
  return [] if points.length < 2
  xrange = points.map(&:x).minmax
  yrange = points.map(&:y).minmax
  axis = xrange[1]-xrange[0] >= yrange[1]-yrange[0] ? :x : :y
  ordered = []
  points.sort_by { |p| p.public_send(axis) }.each do |p|
    ordered << p if ordered.empty? || ordered.last.distance(p) > tolerance
  end
  return [] if ordered.length < 2
  inverse = transform.inverse
  accepted = [Sketchup::Face::PointInside, Sketchup::Face::PointOnEdge, Sketchup::Face::PointOnVertex]
  ordered.each_cons(2).filter_map do |p,q|
    next if p.distance(q) <= tolerance
    mid = Geom::Point3d.new((p.x+q.x)/2.0,(p.y+q.y)/2.0,z).transform(inverse)
    [p,q] if accepted.include?(face.classify_point(mid))
  end
end

def self.unique_segments(segments, tolerance)
  unique = {}
  segments.each do |p,q|
    key = [p,q].map { |v| [(v.x/tolerance).round, (v.y/tolerance).round] }.sort
    unique[key] ||= [p,q] unless key[0] == key[1]
  end
  unique.values
end

# Even-odd fill on independent wall cut contours, using a 45-degree
# orthonormal basis. Half-open intervals avoid double-counting vertices.
# Open/ambiguous rows are skipped rather than extending hatch outside walls.
def self.hatch_segments(segments, z, spacing, tolerance)
  return [[], 0] if segments.empty?
  k = Math.sqrt(0.5)
  rotated = segments.map do |p,q|
    [p,q].map { |v| [(v.x.to_f + v.y.to_f)*k, (v.y.to_f - v.x.to_f)*k] }
  end
  min,max = rotated.flatten(1).map(&:last).minmax
  first = (min/spacing - 0.37).ceil
  last = (max/spacing - 0.37).floor
  raise 'Zbyt wiele linii kreskowania. Zwiększ rozstaw.' if last-first > 10_000
  lines, odd = [], 0
  (first..last).each do |i|
    v = (i+0.37)*spacing
    hits = rotated.filter_map do |(u1,v1),(u2,v2)|
      next unless (v1 <= v && v < v2) || (v2 <= v && v < v1)
      u1 + (u2-u1)*(v-v1)/(v2-v1)
    end.sort
    if hits.length.odd?
      odd += 1
      next
    end
    hits.each_slice(2) do |u1,u2|
      next if u2-u1 <= tolerance
      lines << [Geom::Point3d.new((u1-v)*k,(u1+v)*k,z), Geom::Point3d.new((u2-v)*k,(u2+v)*k,z)]
      raise 'Zbyt wiele odcinków kreskowania. Zwiększ rozstaw.' if lines.length > 20_000
    end
  end
  [lines, odd]
end

def self.draw_preview(model, segments, z, hatch, outlines)
  source_bounds = Geom::BoundingBox.new
  old = model.entities.grep(Sketchup::Group).select { |g| preview?(g) }
  model.entities.each do |e|
    next unless e.is_a?(Sketchup::Face) || e.is_a?(Sketchup::Edge) || e.is_a?(Sketchup::Group) || e.is_a?(Sketchup::ComponentInstance)
    next if preview?(e) || e.hidden?
    source_bounds.add(e.bounds) if e.bounds.valid?
  end
  min_x = segments.flatten.map(&:x).min
  max_x = source_bounds.valid? ? source_bounds.max.x : segments.flatten.map(&:x).max
  dx = max_x-min_x+500.mm
  model.start_operation('DraftTool – podgląd przekroju', true)
  begin
    group = model.entities.add_group
    group.name = 'DraftTool – tymczasowy podgląd przekroju'
    group.set_attribute('DraftTool','section_preview',true)
    group.set_attribute('DraftTool','source_section_z_mm',z*25.4)
    group.set_attribute('DraftTool','preview_offset_x_mm',dx*25.4)
    segments.each do |p,q|
      # Preview on the retained side of the usual top-down section.
      group.entities.add_line([p.x+dx,p.y,z-1.mm],[q.x+dx,q.y,z-1.mm])
    end
    count = group.entities.grep(Sketchup::Edge).size
    unless hatch.empty?
      hatch_group = group.entities.add_group
      hatch_group.name = 'DraftTool – kreskowanie ścian'
      hatch.each do |p,q|
        hatch_group.entities.add_line([p.x+dx,p.y,z-1.mm],[q.x+dx,q.y,z-1.mm])
      end
    end
    unless outlines.empty?
      furniture_group = group.entities.add_group
      furniture_group.name = 'DraftTool – obrysy wyposażenia'
      outlines.each do |p,q|
        furniture_group.entities.add_line([p.x+dx,p.y,z-1.mm],[q.x+dx,q.y,z-1.mm])
      end
    end
    model.entities.erase_entities(old) unless old.empty?
    model.commit_operation
    count
  rescue StandardError
    model.abort_operation
    raise
  end
end


# Top-view silhouette extraction with nested instance discovery and section clipping.
# Sample visible geometry with native ray tests, then vectorize boundaries.
def self.furniture_outlines(model, z, step, wall_keys)
  started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  roots = []
  discovery = {seen: 0, hidden: 0, walls: 0, above: 0, nested: 0, partial: 0, visited: 0}
  collect_furniture(model, model.entities, Geom::Transformation.new, [], z, wall_keys, roots, discovery)
  summary = "Kandydaci: #{discovery[:seen]} | ukryte: #{discovery[:hidden]} | ściany: #{discovery[:walls]} | nad przekrojem: #{discovery[:above]}\nRozwinięte kontenery: #{discovery[:nested]} | częściowo przecięte: #{discovery[:partial]}"
  return [[], summary + "\nNie znaleziono wyposażenia poniżej przekroju."] if roots.empty?
  bounds = Geom::BoundingBox.new
  roots.each { |r| bounds.add(r[:bounds]) }
  # Start coarse and refine only cells near a label transition. A whole
  # finished level is always retained; never use a partly sampled level.
  requested_step = step
  width = bounds.width.to_f
  height = bounds.height.to_f
  step = [requested_step*4.0, width/65.0, height/65.0, Math.sqrt(width*height/1800.0)].max
  x0 = bounds.min.x.to_f - step
  y0 = bounds.min.y.to_f - step
  w = (width/step).ceil + 3
  h = (height/step).ceil + 3
  candidates = {}
  roots.each_with_index do |root,i|
    candidates[root[:path].map(&:persistent_id)] = i+1
  end
  hits = 0
  sampled = 0
  matched = 0
  levels = 0
  stop_reason = nil
  ray_limit = 9000
  deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 12.0
  down = Geom::Vector3d.new(0,0,-1)
  sample = lambda do |x,y|
    if sampled >= ray_limit || (sampled % 32 == 0 && Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline)
      throw :drafttool_sampling_budget, false
    end
    sampled += 1
    hit = model.raytest([Geom::Point3d.new(x,y,z-0.1.mm),down], true)
    next 0 unless hit
    point, path = hit
    next 0 unless point.z.to_f <= z && path && !path.empty?
    hits += 1
    key = []
    label = nil
    path.each do |e|
      break unless e.is_a?(Sketchup::Group) || e.is_a?(Sketchup::ComponentInstance)
      key << e.persistent_id
      label = candidates[key]
      break if label
    end
    matched += 1 if label
    label || 0
  end
  labels = Array.new(w*h, 0)
  complete = catch(:drafttool_sampling_budget) do
    (0...h).each do |iy|
      (0...w).each do |ix|
        labels[iy*w+ix] = sample.call(x0+(ix+0.5)*step,y0+(iy+0.5)*step)
      end
    end
    true
  end
  return [[], summary + "\nNie ukończono nawet zgrubnego próbkowania (#{sampled} promieni, #{matched} trafień w wyposażenie). Zwiększ krok próbkowania."] unless complete
  levels = 1

  while step > requested_step*1.25 && w*2 <= 650 && h*2 <= 650
    # Compare each cell with its eight neighbours. A one-cell band on
    # both sides of a boundary is then sampled at twice the resolution.
    boundary = Array.new(w*h,false)
    (0...h).each do |iy|
      (0...w).each do |ix|
        id = labels[iy*w+ix]
        ((iy-1)..(iy+1)).each do |ny|
          ((ix-1)..(ix+1)).each do |nx|
            other = nx >= 0 && ny >= 0 && nx < w && ny < h ? labels[ny*w+nx] : 0
            boundary[iy*w+ix] = true if id != other
          end
        end
      end
    end
    needed = boundary.count(true)*4
    break if needed.zero?
    if sampled+needed > ray_limit
      stop_reason = 'limit liczby promieni'
      break
    end
    fw,fh = w*2,h*2
    fine_step = step/2.0
    fine = Array.new(fw*fh,0)
    complete = catch(:drafttool_sampling_budget) do
      (0...fh).each do |iy|
        (0...fw).each do |ix|
          parent = (iy/2)*w+ix/2
          fine[iy*fw+ix] = if boundary[parent]
            sample.call(x0+(ix+0.5)*fine_step,y0+(iy+0.5)*fine_step)
          else
            labels[parent]
          end
        end
      end
      true
    end
    unless complete
      stop_reason = 'limit czasu lub liczby promieni'
      break
    end
    labels,w,h,step = fine,fw,fh,fine_step
    levels += 1
  end
  seen_labels = labels.uniq.reject(&:zero?)
  chains = grid_boundaries(labels,w,h)
  outlines = []
  chains.each do |chain|
    next if chain.length < 2
    pts = chain.map { |v| [v % (w+1), v / (w+1)] }
    pts = simplify_grid(pts, 0.85)
    pts.each_cons(2) do |p,q|
      next if p == q
      outlines << [Geom::Point3d.new(x0+p[0]*step,y0+p[1]*step,z),
                   Geom::Point3d.new(x0+q[0]*step,y0+q[1]*step,z)]
    end
  end
  elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC)-started
  [outlines, summary + "\nObiekty wyposażenia: #{roots.length}\nObiekty faktycznie trafione: #{seen_labels.length}\nPromienie: #{sampled} | trafienia: #{hits} | wyposażenie: #{matched}\nPoziomy próbkowania: #{levels}\nKrok siatki przy konturach: #{(step*25.4).round(2)} mm\nZakończenie: #{stop_reason || 'ukończono dostępne poziomy'}\nOdcinki obrysów wyposażenia: #{outlines.length}\nCzas analizy wyposażenia: #{elapsed.round(3)} s"]
rescue RuntimeError => e
  raise unless e.message.start_with?('Limit wyposażenia:')
  [[], (defined?(summary) && summary ? summary + "\n" : '') + e.message + ' (tylko przekrój i kreskowanie)']
end

# Traverse mixed-height containers; keep complete below-cut instances as
# coherent silhouettes. Never classify an object as a wall solely because
# it was selected: wall_keys contains only sources with actual cut lines.
def self.collect_furniture(model, entities, transform, path, z, wall_keys, roots, stats)
  entities.each do |e|
    stats[:visited] += 1
    raise 'Limit wyposażenia: zbyt wiele elementów podczas wykrywania' if stats[:visited] > 1_000_000
    next unless e.is_a?(Sketchup::Group) || e.is_a?(Sketchup::ComponentInstance)
    next if preview?(e)
    stats[:seen] += 1
    ep = path + [e]
    if e.hidden? || !model.drawing_element_visible?(ep)
      stats[:hidden] += 1
      next
    end
    if path.empty? && wall_keys.include?(e.persistent_id)
      stats[:walls] += 1
      next
    end
    tr = transform*e.transformation
    local = e.definition.bounds
    next unless local.valid?
    bb = Geom::BoundingBox.new
    (0..7).each { |i| bb.add(local.corner(i).transform(tr)) }
    if bb.min.z.to_f > z
      stats[:above] += 1
      next
    end
    children = e.definition.entities
    if bb.max.z.to_f <= z
      roots << {entities: children, transform: tr, path: ep, bounds: bb, direct: false}
    else
      stats[:partial] += 1
      has_children = children.any? { |c| c.is_a?(Sketchup::Group) || c.is_a?(Sketchup::ComponentInstance) }
      if has_children
        stats[:nested] += 1
        collect_furniture(model, children, tr, ep, z, wall_keys, roots, stats)
        # Direct faces of mixed containers are deliberately omitted:
        # they often represent the building shell or floor.
      else
        roots << {entities: children, transform: tr, path: ep, bounds: bb, direct: false}
      end
    end
  end
end

# One undirected edge for every visible change of root instance ID.
# Trace chains between junctions, then any remaining closed loops.
def self.grid_boundaries(labels,w,h)
  stride = w+1
  adj = Hash.new { |hash,key| hash[key] = [] }
  add = lambda do |a,b|
    adj[a] << b
    adj[b] << a
  end
  (0...h).each do |y|
    (0...w).each do |x|
      id = labels[y*w+x]
      v = y*stride+x
      if x == 0
        add.call(v,v+stride) if id != 0
      elsif id != labels[y*w+x-1]
        add.call(v,v+stride)
      end
      add.call(v+1,v+1+stride) if x == w-1 && id != 0
      if y == 0
        add.call(v,v+1) if id != 0
      elsif id != labels[(y-1)*w+x]
        add.call(v,v+1)
      end
      add.call(v+stride,v+stride+1) if y == h-1 && id != 0
    end
  end
  used = {}
  chains = []
  trace = lambda do |a,b|
    chain = [a]
    prev,cur = a,b
    loop do
      key = [prev,cur].minmax
      break if used[key]
      used[key] = true
      chain << cur
      break if cur == a || adj[cur].length != 2
      nxt = adj[cur].find { |v| v != prev }
      break unless nxt
      prev,cur = cur,nxt
    end
    chains << chain
  end
  adj.each { |a,ns| ns.each { |b| trace.call(a,b) unless used[[a,b].minmax] } if ns.length != 2 }
  adj.each { |a,ns| ns.each { |b| trace.call(a,b) unless used[[a,b].minmax] } }
  chains
end

# Douglas-Peucker simplification in sample-grid units. Closed contours
# are split into two chains so their start/end coincidence is harmless.
def self.simplify_grid(pts,epsilon)
  return pts if pts.length <= 2
  if pts.first == pts.last
    far = (1...pts.length-1).max_by { |i| (pts[i][0]-pts[0][0])**2+(pts[i][1]-pts[0][1])**2 }
    return pts unless far
    return simplify_grid(pts[0..far],epsilon)[0...-1]+simplify_grid(pts[far..-1],epsilon)
  end
  keep = {0=>true,pts.length-1=>true}
  stack = [[0,pts.length-1]]
  until stack.empty?
    lo,hi = stack.pop
    a,b = pts[lo],pts[hi]
    dx,dy = b[0]-a[0],b[1]-a[1]
    len = dx*dx+dy*dy
    far,maxdist = nil,epsilon*epsilon
    (lo+1...hi).each do |i|
      px,py = pts[i][0]-a[0],pts[i][1]-a[1]
      t = len.zero? ? 0.0 : [[(px*dx+py*dy).to_f/len,0.0].max,1.0].min
      d = (px-t*dx)**2+(py-t*dy)**2
      if d > maxdist
        far,maxdist = i,d
      end
    end
    if far
      keep[far] = true
      stack << [lo,far] << [far,hi]
    end
  end
  keep.keys.sort.map { |i| pts[i] }
end


# Experimental technical proxy. Split the work into overlapping XY regions,
# sample each region separately, and retain only complete regions. No source
# geometry is edited. Cache is session-local and reuse is explicitly requested.
def self.proxy_outlines(model,z,requested,wall_keys,reuse)
  started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  roots = []
  discovery = {seen: 0, hidden: 0, walls: 0, above: 0, nested: 0, partial: 0, visited: 0}
  collect_furniture(model,model.entities,Geom::Transformation.new,[],z,wall_keys,roots,discovery)
  return [[], 'Proxy: nie znaleziono wyposażenia.'] if roots.empty?
  # This signature checks candidates, transforms, cut height, visibility
  # and definition GUIDs, but is not a full scene/occluder fingerprint.
  key = [model, z.round(6), requested.round(6), wall_keys.sort_by(&:to_s),
    roots.map { |r| [r[:path].map(&:persistent_id), r[:path].map { |e| e.definition.guid },
                     r[:transform].to_a, r[:bounds].min.to_a, r[:bounds].max.to_a] }]
  if reuse && @proxy_cache && @proxy_cache[:key] == key
    return [@proxy_cache[:lines], @proxy_cache[:report] + "\nProxy: użyto pamięci bieżącej sesji. Po zmianie geometrii lub widoczności wybierz przelicz."]
  end

  candidates = {}
  rects = roots.each_with_index.map do |r,i|
    candidates[r[:path].map(&:persistent_id)] = i+1
    bb = r[:bounds]
    [bb.min.x.to_f,bb.min.y.to_f,bb.max.x.to_f,bb.max.y.to_f]
  end
  # Merge intersecting bounding rectangles, not the entire room. This
  # keeps distant furniture independent and preserves local occlusion.
  regions = []
  rects.each do |rect|
    merged = rect.dup
    loop do
      idx = regions.index { |r| r[0] <= merged[2]+requested && r[2] >= merged[0]-requested &&
                                 r[1] <= merged[3]+requested && r[3] >= merged[1]-requested }
      break unless idx
      r = regions.delete_at(idx)
      merged = [[r[0],merged[0]].min,[r[1],merged[1]].min,
                [r[2],merged[2]].max,[r[3],merged[3]].max]
    end
    regions << merged
  end
  # Reserve a coarse budget for every region before improving any one region.
  regions.sort_by! { |r| (r[2]-r[0])*(r[3]-r[1]) }
  rays = 0
  hits = 0
  deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC)+12.0
  down = Geom::Vector3d.new(0,0,-1)
  sample = lambda do |x,y|
    if rays >= 9000 || (rays % 16 == 0 && Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline)
      throw :proxy_budget, false
    end
    rays += 1
    hit = model.raytest([Geom::Point3d.new(x,y,z-0.1.mm),down],true)
    next [0,nil] unless hit
    point,path = hit
    next [0,nil] unless path && point.z.to_f <= z
    ids = []
    label = nil
    path.each do |e|
      break unless e.is_a?(Sketchup::Group) || e.is_a?(Sketchup::ComponentInstance)
      ids << e.persistent_id
      label = candidates[ids]
      break if label
    end
    next [0,nil] unless label
    hits += 1
    [label,point.z.to_f]
  end

  completed = []
  per_region = [[1800.0/regions.length, 160].max, 900].min
  regions.each do |r|
    width,height = r[2]-r[0],r[3]-r[1]
    step = [requested, width/70.0, height/70.0, Math.sqrt(width*height/per_region)].max
    x0,y0 = r[0]-step,r[1]-step
    w,h = (width/step).ceil+3,(height/step).ceil+3
    cells = Array.new(w*h)
    ok = catch(:proxy_budget) do
      (0...h).each do |iy|
        (0...w).each do |ix|
          cells[iy*w+ix] = sample.call(x0+(ix+0.5)*step,y0+(iy+0.5)*step)
        end
      end
      true
    end
    break unless ok
    completed << {x:x0,y:y0,w:w,h:h,step:step,cells:cells}
  end

  # Refine the external contours and large depth discontinuities. Adjacent
  # samples of the same component can belong to distinct visible surfaces.
  jump = 45.0/25.4
  different = lambda do |a,b|
    a[0] != b[0] || (a[0] != 0 && a[1] && b[1] && (a[1]-b[1]).abs >= jump)
  end
  3.times do
    changed = false
    completed.each do |g|
      w,h,step,cells = g.values_at(:w,:h,:step,:cells)
      next if step <= requested*1.25 || w*2 > 500 || h*2 > 500
      edge = Array.new(w*h,false)
      (0...h).each do |iy|
        (0...w).each do |ix|
          id = iy*w+ix
          [[ix-1,iy],[ix+1,iy],[ix,iy-1],[ix,iy+1]].each do |nx,ny|
            other = nx >= 0 && ny >= 0 && nx < w && ny < h ? cells[ny*w+nx] : [0,nil]
            edge[id] = true if different.call(cells[id],other)
          end
        end
      end
      need = edge.count(true)*4
      next if need.zero? || rays+need > 9000
      fw,fh,fs = w*2,h*2,step/2.0
      fine = Array.new(fw*fh)
      ok = catch(:proxy_budget) do
        (0...fh).each do |iy|
          (0...fw).each do |ix|
            parent = (iy/2)*w+ix/2
            fine[iy*fw+ix] = edge[parent] ? sample.call(g[:x]+(ix+0.5)*fs,g[:y]+(iy+0.5)*fs) : cells[parent]
          end
        end
        true
      end
      break unless ok
      g.update(w:fw,h:fh,step:fs,cells:fine)
      changed = true
    end
    break unless changed && rays < 9000 && Process.clock_gettime(Process::CLOCK_MONOTONIC) < deadline
  end

  outlines = []
  internal_count = 0
  completed.each do |g|
    w,h,step,cells = g.values_at(:w,:h,:step,:cells)
    # Label connected visible patches, splitting only on depth jumps.
    # This avoids drawing arbitrary horizontal elevation bands on slopes.
    labels = Array.new(w*h,0)
    next_label = 0
    cells.each_index do |i|
      next if cells[i][0] == 0 || labels[i] != 0
      next_label += 1
      labels[i] = next_label
      queue = [i]
      cursor = 0
      while cursor < queue.length
        p = queue[cursor]
        cursor += 1
        x,y = p%w,p/w
        [[x-1,y],[x+1,y],[x,y-1],[x,y+1]].each do |nx,ny|
          next if nx < 0 || ny < 0 || nx >= w || ny >= h
          q = ny*w+nx
          next if labels[q] != 0 || different.call(cells[p],cells[q])
          labels[q] = next_label
          queue << q
        end
      end
      # Tiny disconnected height patches tend to be tessellation artifacts.
      if queue.length < 3
        queue.each { |q| labels[q] = -1 }
      end
    end
    labels.each_index { |i| labels[i] = 0 if labels[i] < 0 }
    internal_count += next_label
    grid_boundaries(labels,w,h).each do |chain|
      pts = chain.map { |v| [v%(w+1),v/(w+1)] }
      simplify_grid(pts,0.65).each_cons(2) do |p,q|
        next if p == q
        outlines << [Geom::Point3d.new(g[:x]+p[0]*step,g[:y]+p[1]*step,z),
                     Geom::Point3d.new(g[:x]+q[0]*step,g[:y]+q[1]*step,z)]
      end
    end
  end
  elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC)-started
  resolution = completed.map { |g| (g[:step]*25.4).round(1) }.sort
  report = "Metoda: proxy lokalne (eksperymentalna)\nKandydaci: #{roots.length} | regiony: #{completed.length}/#{regions.length}\nPromienie: #{rays} | trafienia w wyposażenie: #{hits}\nKroki siatki regionów: #{resolution.join(', ')} mm\nWykryte obszary wysokości: #{internal_count}\nOdcinki proxy: #{outlines.length}\nCzas proxy: #{elapsed.round(3)} s"
  report += "\nNie ukończono wszystkich regionów – wynik częściowy." if completed.length < regions.length
  @proxy_cache = {key:key,lines:outlines,report:report} if completed.length == regions.length && !outlines.empty?
  [outlines,report]
rescue RuntimeError => e
  raise unless e.message.start_with?('Limit wyposażenia:')
  [[],e.message]
end


# Isolated feasibility test: use LayOut's documented exploded vector output.
# Save only a temporary SKP copy; do not alter camera, styles, or source geometry.
# Temporary visibility change only during saving; no original geometry deleted.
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

# Experimental tag inheritance for nested groups and component instances.
# Inspect hidden branches too. A shared definition may occur under several
# different parent tags; do not retag its children in that ambiguous case.
def self.inherited_tag_plan(model)
  base = model.layers[0]
  contexts = {}
  children = {}
  queue = []
  model.entities.grep(Sketchup::Group).concat(model.entities.grep(Sketchup::ComponentInstance)).each do |e|
    next if preview?(e)
    queue << [e.definition,e.layer]
  end
  cursor = 0
  deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC)+25.0
  while cursor < queue.length
    raise 'Limit analizy dziedziczenia tagów. Model bez zmian.' if cursor > 100_000 || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
    definition,tag = queue[cursor]
    cursor += 1
    tags = (contexts[definition] ||= {})
    next if tags.key?(tag)
    tags[tag] = true
    nested = (children[definition] ||= definition.entities.grep(Sketchup::Group).concat(definition.entities.grep(Sketchup::ComponentInstance)))
    nested.each do |e|
      queue << [e.definition, e.layer == base ? tag : e.layer]
    end
  end
  changes = {}
  ambiguous = 0
  contexts.each do |definition,tags|
    if tags.length != 1
      ambiguous += 1
      next
    end
    tag = tags.keys.first
    next if tag == base
    children[definition].each { |e| changes[e] = tag if e.layer == base }
  end
  diagnostic = Laprafal::DraftToolDiagnostics
  diagnostic.write("DZIEDZICZENIE | #{changes.length} nieoznakowanych grup/komponentów | #{ambiguous} definicji ze sprzecznymi tagami rodziców (pominięte)")
  changes.values.tally.each { |tag,n| diagnostic.write("DZIEDZICZENIE | #{tag.name} | #{n}") }
  changes
end

def self.save_filtered_copy(model,path,omitted)
  changes = inherited_tag_plan(model)
  entities = visibility_filter(model,omitted)
  # Explicitly hide newly tagged groups even inside already hidden parents.
  entities = (entities + changes.keys.select { |e| tag = changes[e]; !e.hidden? && (!tag.visible? || hidden_tag_ancestor?(tag)) }).uniq
  return model.save_copy(path) if entities.empty? && changes.empty?
  diagnostic = Laprafal::DraftToolDiagnostics
  original_tags = changes.keys.to_h { |e| [e,e.layer] }
  opened = model.start_operation('DraftTool – tymczasowe dziedziczenie tagów',true)
  raise 'Nie udało się otworzyć operacji filtrowania.' unless opened
  begin
    changes.each { |e,tag| e.layer = tag }
    raise 'Nie udało się przypisać odziedziczonych tagów.' unless changes.all? { |e,tag| e.layer == tag }
    entities.each { |e| e.hidden = true }
    raise 'Nie udało się jawnie ukryć wszystkich elementów.' unless entities.all?(&:hidden?)
    model.save_copy(path)
  ensure
    begin
      model.abort_operation
    ensure
      original_tags.each { |e,tag| e.layer = tag if e.valid? && e.layer != tag }
      entities.each { |e| e.hidden = false if e.valid? && e.hidden? }
      unless original_tags.all? { |e,tag| e.valid? && e.layer == tag } &&
             entities.all? { |e| e.valid? && !e.hidden? }
        raise 'Nie udało się przywrócić tagów lub widoczności. Sprawdź model.'
      end
      diagnostic.write("FILTR OK – przywrócono #{original_tags.length} tagów i #{entities.length} stanów widoczności oryginału")
    end
  end
end

def self.native_vector_test(model,z,omitted=[])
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
    # Retain exactly one diagnostic copy, independent of the temporary
    # renderer directory. Never overwrite or save the source project.
    require 'fileutils'
    debug_dir = File.join(ENV['LOCALAPPDATA'] || Dir.tmpdir, 'DraftTool', 'logs')
    FileUtils.mkdir_p(debug_dir)
    debug_path = File.join(debug_dir, 'render-source.skp')
    FileUtils.cp(path,debug_path)
    Laprafal::DraftToolDiagnostics.write("KOPIA DIAGNOSTYCZNA | #{debug_path}")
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
              "Błąd kalibracji na papierze: #{error.round(8)}",
              "Kopia diagnostyczna: %LOCALAPPDATA%/DraftTool/logs/render-source.skp"]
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
  result = report.join("\n")
  return result if lines.empty?
  return result+"\nLimit 50 000 odcinków – podgląd zablokowany." if lines.length > 50_000
  return result+"\nAnulowano podgląd." unless UI.messagebox(result+"\n\nNarysować testowy rzut po prawej? (Tylko proste odcinki ścieżek, bez kreskowania i kolorów.)",MB_YESNO) == IDYES
  count = draw_preview(model,lines,z,[],[])
  result+"\nUtworzono podgląd natywny: #{count} krawędzi."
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

# Register the independent development tool once; subsequent reloads refresh its methods.
load File.join(File.dirname(__FILE__), 'line_tool.rb')

load File.join(File.dirname(__FILE__), 'diagnostics.rb')
